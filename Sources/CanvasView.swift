import AppKit
import Combine

/// The canvas, infinite unless it has a page: handles the trackpad, the keyboard and the current stroke.
final class CanvasView: NSView, NSMenuItemValidation {
    let state: AppState
    private(set) var document = Document()
    let overlay = OverlayView()
    private(set) lazy var tiles = TileRenderer(nodes: { [weak self] in self?.document.nodes ?? [] })
    private var observers: Set<AnyCancellable> = []

    var onDocumentChange: (() -> Void)?
    var onCameraChange: (() -> Void)?

    private(set) var camera = Camera() {
        didSet {
            if !isFollowing { moves = [] }     // set directly: whatever the trackpad was still about to do is outdated
            if camera != oldValue { cameraDidChange() }
        }
    }

    /// Trackpad moves waiting to be shown, each with the time the trackpad made it. The events come unevenly, often two
    /// within one frame of the screen and then none: showing the latest one made the view stand still for a frame and
    /// then jump. So each frame shows where the moves had got to `moveDelay` earlier, read between the two events around it.
    private var moves: [(time: TimeInterval, camera: Camera)] = []
    /// A little more than one trackpad event (8 ms), so there is nearly always an event after the moment shown.
    static var moveDelay: TimeInterval = 0.010
    private var isFollowing = false
    private lazy var frameLink: CADisplayLink = {
        let link = displayLink(target: self, selector: #selector(nextFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        return link
    }()

    enum Drag {
        case pan(last: NSPoint)
        case draw
        case erase(last: CGPoint)
        case shape(start: CGPoint)
        case marquee(start: CGPoint, before: Set<UUID>)
        /// Moving the selection. `clicked` gets selected alone if the mouse never moves.
        case move(start: CGPoint, clicked: UUID?, wasSelected: Bool)
        case resize(corner: Int, grabOffset: CGPoint)
        case side(Int, grabOffset: CGPoint)
        /// `offset`: the angle between where the mouse grabbed and the box's own rotation.
        case rotate(offset: CGFloat)
        case lineEnd(isStart: Bool)
        case area(start: CGPoint)
    }
    var drag: Drag?
    var transform: TransformSession?
    var editor: TextEditor?

    /// The edges of the board, if it has any.
    private(set) var page: Page? { didSet { overlay.page = page?.rect; updateDesk() } }
    /// Covers everything around the page. A shape the screen draws by itself: painted by hand, the whole cover had to
    /// be drawn again for every frame of a move, and the first move waited 20 to 36 ms for it.
    private let desk: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillRule = .evenOdd
        layer.anchorPoint = .zero
        layer.actions = ["path": NSNull(), "fillColor": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.isHidden = true
        return layer
    }()
    /// Replaced in tests, so they leave the real clipboard alone.
    var pasteboard = NSPasteboard.general

    /// The selected objects, always in step with the document.
    private(set) var selectedNodes: [Node] = []
    var selection: Set<UUID> = [] {
        didSet {
            guard selection != oldValue else { return }
            document.stopMerging()
            selectionDidChange()
        }
    }
    private var spaceHeld = false
    /// Shift + drag with the pen is selecting for the moment.
    private var selectsForPen = false
    private var rawPoints: [CGPoint] = []       // canvas coordinates
    private var steadyPoint = CGPoint.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(state: AppState) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(tiles.host)
        layer?.addSublayer(desk)
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        overlay.pendingNodes = { [weak self] in self?.tiles.pending ?? [] }
        tiles.onPendingSettled = { [weak self] nodes in self?.overlay.refresh(nodes.map(\.bounds)) }
        attachDocument()
        state.$tool.dropFirst().sink { [weak self] tool in
            guard let self else { return }
            if tool != .text { commitText() }
            if tool != .area { overlay.area = nil }
            if tool != .select, tool != .eyedropper { selection = [] }   // the eyedropper may color the selection
            DispatchQueue.main.async { self.updateCursor() }
        }.store(in: &observers)
        state.$grid.sink { [weak self] in self?.tiles.grid = $0 }.store(in: &observers)
        state.$paper.sink { [weak self] paper in
            DispatchQueue.main.async { self?.window?.appearance = paper.appearance }
        }.store(in: &observers)
        state.restyleSelection = { [weak self] in self?.restyle($0) }
        registerForDrops()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Document

    func show(_ document: Document, camera: Camera, page: Page? = nil) {
        commitText()
        finishDrag()
        selection = []
        self.document = document
        self.page = page
        overlay.area = nil
        tiles.reset()
        attachDocument()
        self.camera = camera
        cameraDidChange()
        overlay.needsDisplay = true
    }

    private func attachDocument() {
        document.onChange = { [weak self] edit in
            guard let self else { return }
            // Keep showing new or moved objects on top until the tiles have them.
            var showUntilReady = editor != nil
            switch drag {
            case .draw, .shape, .move, .resize, .side, .rotate, .lineEnd: showUntilReady = true
            default: break
            }
            tiles.documentChanged(edit, showUntilReady: showUntilReady)
            overlay.refresh(edit.dirtyRects)
            updateUndoState()
            selectionDidChange()
            onDocumentChange?()
        }
        updateUndoState()
    }

    /// Call after the selection or the selected objects changed.
    func selectionDidChange() {
        if selection.isEmpty {
            // The handles may still show objects that were just deleted.
            if selectedNodes.isEmpty, overlay.handles == nil, state.selection == nil { return }
            selectedNodes = []
        } else {
            selectedNodes = document.nodes.filter { selection.contains($0.id) }
            if selectedNodes.count != selection.count { selection = Set(selectedNodes.map(\.id)); return }
        }
        updateSelectionInfo()
        updateSelectionOverlay()
    }

    private func updateUndoState() {
        state.canUndo = document.canUndo
        state.canRedo = document.canRedo
    }

    // MARK: Layout and appearance

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        overlay.frame = bounds
        tiles.setCamera(camera, viewSize: bounds.size)
        updateDesk()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAppearance()
        window?.appearance = state.paper.appearance
        NotificationCenter.default.addObserver(self, selector: #selector(releaseKeys), name: NSWindow.didResignKeyNotification, object: window)
        if window != nil { _ = frameLink }      // made now, it would hold up the first move by about 25 ms
    }

    private func updateAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        tiles.pixelRatio = window?.backingScaleFactor ?? 2
        tiles.dark = dark
        tiles.host.backgroundColor = TileRenderer.background(dark: dark)
        overlay.dark = dark
        overlay.needsDisplay = true
        updateDesk()
    }

    private func updateDesk() {
        desk.isHidden = page == nil
        guard let page else { return }
        desk.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(camera.toView(page.rect))
        desk.path = path
        desk.fillColor = Page.deskColor(dark: overlay.dark)
    }

    // MARK: Moving around

    private func cameraDidChange() {
        tiles.setCamera(camera, viewSize: bounds.size)
        updateDesk()
        overlay.camera = camera
        editor?.layout(camera: camera)
        if state.zoom.scale != camera.scale { state.zoom.scale = camera.scale }
        if selection.isEmpty == false { updateSelectionInfo() }
        onCameraChange?()
    }

    override func scrollWheel(with event: NSEvent) {
        if let drag, case .pan = drag {} else if drag != nil { return }   // don't move the paper mid-stroke
        if event.modifierFlags.contains(.command) {
            let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            let anchor = convert(event.locationInWindow, from: nil)
            move(event) { $0.zoom(to: $0.scale * exp(amount), around: anchor) }
            return
        }
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        pan(by: CGPoint(x: event.scrollingDeltaX * factor, y: event.scrollingDeltaY * factor), event)
    }

    private func pan(by delta: CGPoint, _ event: NSEvent) {
        move(event) { $0.origin = $0.origin - delta * (1 / $0.scale) }
    }

    override func magnify(with event: NSEvent) {
        guard drag == nil else { return }
        let anchor = convert(event.locationInWindow, from: nil)
        move(event) { $0.zoom(to: $0.scale * (1 + event.magnification), around: anchor) }
    }

    /// Trackpad, mouse wheel and space + drag: shown in step with the screen, if the window is on one.
    private func move(_ event: NSEvent, _ change: (inout Camera) -> Void) {
        var next = moves.last?.camera ?? camera
        change(&next)
        guard window?.occlusionState.contains(.visible) == true else { camera = next; return }
        // Events made up in code may carry no time.
        let now = CACurrentMediaTime()
        var time = abs(event.timestamp - now) < 0.25 ? min(event.timestamp, now) : now
        if let last = moves.last {
            time = max(time, last.time)
        } else {
            moves = [(time - CanvasView.moveDelay, camera)]     // from where the view is, spread over about one event
        }
        moves.append((time, next))
        quietFrames = 0
        frameLink.isPaused = false
    }

    private var quietFrames = 0
    /// For the benchmark: every frame of the screen while the view moves.
    var onFrame: ((CADisplayLink) -> Void)?

    @objc private func nextFrame(_ link: CADisplayLink) {
        defer { onFrame?(link) }
        guard !moves.isEmpty else {
            // Keeps going a little between two moves, so the screen stays at its full speed; then rests.
            quietFrames += 1
            if quietFrames > 30 { frameLink.isPaused = true }
            return
        }
        quietFrames = 0
        isFollowing = true
        camera = CanvasView.follow(&moves, at: link.timestamp - CanvasView.moveDelay)
        isFollowing = false
    }

    /// Where the moves had got to at `moment`, between the two around it. Forgets moves that are no longer needed,
    /// all of them once the last one is reached.
    static func follow(_ moves: inout [(time: TimeInterval, camera: Camera)], at moment: TimeInterval) -> Camera {
        while moves.count > 1, moves[1].time <= moment { moves.removeFirst() }
        guard moves.count > 1 else { return moves.removeFirst().camera }
        let a = moves[0], b = moves[1]
        let f = max(0, min(1, (moment - a.time) / max(b.time - a.time, 1e-6)))
        return Camera(origin: a.camera.origin + (b.camera.origin - a.camera.origin) * f,
                      scale: a.camera.scale + (b.camera.scale - a.camera.scale) * f)
    }

    /// Shows the waiting trackpad moves right away.
    func settleMovement() {
        if let last = moves.last { camera = last.camera }
    }

    var viewCenter: CGPoint { bounds.center }

    @objc func zoomIn(_ sender: Any?) { camera.zoom(to: camera.scale * 1.25, around: viewCenter) }
    @objc func zoomOut(_ sender: Any?) { camera.zoom(to: camera.scale / 1.25, around: viewCenter) }

    /// Back to 100 %. If that would show only empty paper, also goes back to the drawing.
    @objc func resetView(_ sender: Any?) {
        var target = camera
        target.zoom(to: 1, around: viewCenter)
        let visible = target.toCanvas(bounds)
        let isLost = page.map { !$0.rect.intersects(visible) } ?? !document.nodes.contains { $0.bounds.intersects(visible) }
        if isLost {
            let goal = page?.rect.center ?? document.nodes.last?.bounds.center ?? viewCenter
            target.origin = goal - viewCenter
        }
        camera = target
    }

    @objc func showEverything(_ sender: Any?) {
        if let page {
            // The whole page, between the title bar and the toolbars.
            let room = CGRect(x: 40, y: 56, width: max(bounds.width - 80, 100), height: max(bounds.height - 56 - 150, 100))
            let scale = min(room.width / page.width, room.height / page.height, 1)
            camera = Camera(origin: page.rect.center - room.center * (1 / scale), scale: scale)
            return
        }
        guard let content = document.contentBounds else { camera = Camera(); return }
        let margin: CGFloat = 80
        let room = CGSize(width: max(bounds.width - 2 * margin, 100), height: max(bounds.height - 2 * margin, 100))
        // Never zoom in past 100 %, a single dot shouldn't fill the screen.
        let wanted = min(room.width / max(content.width, 1e-6), room.height / max(content.height, 1e-6), 1)
        let scale = min(max(wanted, Camera.minScale), Camera.maxScale)
        camera = Camera(origin: content.center - viewCenter * (1 / scale), scale: scale)
    }

    // MARK: Drawing and erasing

    func canvasPoint(_ event: NSEvent) -> CGPoint {
        camera.toCanvas(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard drag == nil else { return }
        settleMovement()        // so the click lands where it is seen
        if isInTitleBar(convert(event.locationInWindow, from: nil)) {
            if event.clickCount == 2 { titleBarDoubleClicked() } else { window?.performDrag(with: event) }
            return
        }
        window?.makeFirstResponder(self)
        if spaceHeld {
            drag = .pan(last: event.locationInWindow)
            NSCursor.closedHand.set()
            return
        }
        let p = canvasPoint(event)
        if editor != nil {
            commitText()
            state.tool = .select    // the click that ends typing does nothing else
            return
        }
        if [.text, .note, .fill].contains(state.tool), !isOnPage(p) {
            state.show(message: "That is outside the page.")
            return
        }
        switch state.tool {
        case .draw where event.modifierFlags.contains(.shift):
            // Shift + drag with the pen selects, as with the selection tool, which stays on to move what was caught.
            state.tool = .select
            selectsForPen = true
            selectMouseDown(event, at: p)
        case .draw:
            drag = .draw
            rawPoints = [p]
            steadyPoint = p
            updateLiveStroke()
        case .eraser:
            drag = .erase(last: p)
            document.beginGroup()
            erase(from: p, to: p)
        case .shape:
            drag = .shape(start: p)
        case .text:
            startText(at: p)
        case .note:
            startNote(at: p)
        case .fill:
            fill(at: p)
        case .eyedropper:
            pickColor(at: p)
        case .select:
            selectMouseDown(event, at: p)
        case .area:
            overlay.area = nil
            drag = .area(start: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = canvasPoint(event)
        switch drag {
        case .pan(let last):
            let now = event.locationInWindow
            pan(by: CGPoint(x: now.x - last.x, y: last.y - now.y), event)
            drag = .pan(last: now)
        case .draw:
            guard p.distance(to: rawPoints.last!) * camera.scale > 0.3 else { return }
            // Follow the finger with a tiny lag, which already removes most of the shaking.
            steadyPoint = state.smoothsLines ? steadyPoint + (p - steadyPoint) * 0.55 : p
            rawPoints.append(steadyPoint)
            updateLiveStroke()
        case .erase(let last):
            erase(from: last, to: p)
            drag = .erase(last: p)
        case .shape(let start):
            guard start.distance(to: p) * camera.scale > 2 else { overlay.liveNodes = []; return }
            overlay.liveNodes = [Node(makeShape(from: start, to: p, constrained: event.modifierFlags.contains(.shift)))]
        case .area(let start):
            let rect = CGRect(from: start, to: p).intersection(page?.rect ?? .infinite)
            overlay.area = min(rect.width, rect.height) * camera.scale > 2 ? rect : nil
        case nil:
            break
        default:
            selectMouseDragged(event, at: p)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case .draw = drag, rawPoints.count > 1 { rawPoints.append(canvasPoint(event)) }
        if case .move(let start, let clicked, let wasSelected) = drag, transform == nil {
            if wasSelected, let id = clicked, let node = document.nodes.first(where: { $0.id == id }),
               case .text = node.item.content {
                finishDrag()
                editText(node, at: start)
                updateCursor()
                return
            }
            selection = clicked.map { [$0] } ?? []
        }
        finishDrag()
        if selectsForPen {
            selectsForPen = false
            if selection.isEmpty { state.tool = .draw }     // caught nothing: keep drawing
        }
        updateCursor()
    }

    func finishDrag() {
        switch drag {
        case .draw:
            // The line stays exactly as it was drawn: smoothing happens while drawing, never afterwards.
            // Only points that change nothing visible are left out.
            let points = Geometry.simplify(rawPoints, tolerance: 0.06 / camera.scale, block: 8)
            overlay.liveNodes = []
            appendIfOnPage(Node(Item(.stroke(makeStroke(points)))))
            rawPoints = []
        case .erase:
            document.endGroup()
            updateUndoState()
        case .shape:
            if let node = overlay.liveNodes.first {
                overlay.liveNodes = []
                appendIfOnPage(node)
            }
        case .move, .resize, .side, .rotate, .lineEnd:
            finishTransform()
        case .marquee:
            overlay.marquee = nil
        case .pan, .area, nil:
            break
        }
        drag = nil
        updateSelectionOverlay()
    }

    func isOnPage(_ p: CGPoint) -> Bool { page?.rect.contains(p) ?? true }

    /// Nobody could see something that is completely outside the page.
    private func appendIfOnPage(_ node: Node) {
        if let page, !node.bounds.intersects(page.rect) { return }
        document.append([node])
    }

    private func makeShape(from a: CGPoint, to b: CGPoint, constrained: Bool) -> Item {
        let style = state.style, width = style.shapeWidth / camera.scale
        if style.shape == .line || style.shape == .arrow {
            let end = constrained ? Geometry.snapped(b, from: a) : b
            return Item(.line(Line(start: a, end: end, width: width, color: style.border ?? .ink, isArrow: style.shape == .arrow)))
        }
        var rect = CGRect(from: a, to: b)
        if constrained {
            let side = max(rect.width, rect.height)
            rect = CGRect(from: a, to: CGPoint(x: a.x + (b.x < a.x ? -side : side), y: a.y + (b.y < a.y ? -side : side)))
        }
        // Without border and fill the shape would be invisible.
        let border = style.border == nil && style.fill == nil ? .ink : style.border
        return Item(.shape(Shape(kind: Shape.Kind(rawValue: style.shape.rawValue)!, frame: Frame(rect), width: width,
                                 border: border, fill: style.fill)))
    }

    private func makeStroke(_ points: [CGPoint]) -> Stroke {
        Stroke(kind: state.penKind, points: points, width: state.penWidth / camera.scale, color: state.penColor)
    }

    private func updateLiveStroke() {
        overlay.liveNodes = [Node(Item(.stroke(makeStroke(rawPoints))))]
    }

    private func erase(from a: CGPoint, to b: CGPoint) {
        document.erase(from: a, to: b, radius: state.style.eraserRadius / camera.scale, wholeObjects: state.erasesWholeStrokes)
    }

    // MARK: Keyboard and menus

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }
        if key == " " {
            if !spaceHeld { spaceHeld = true; updateCursor() }
            return
        }
        switch event.keyCode {
        case 51, 117: delete(nil); return                       // both delete keys
        case 53:                                                // escape
            if state.tool == .eyedropper { state.finishEyedropper(with: nil) } else { selection = []; overlay.area = nil }
            return
        case 123...126:                                         // arrow keys
            let step = (event.modifierFlags.contains(.shift) ? 10 : 1) / camera.scale
            let directions: [UInt16: CGPoint] = [123: CGPoint(x: -1, y: 0), 124: CGPoint(x: 1, y: 0),
                                                 125: CGPoint(x: 0, y: 1), 126: CGPoint(x: 0, y: -1)]
            nudge(by: directions[event.keyCode]! * step)
            return
        default: break
        }
        guard !event.isARepeat, drag == nil else { return }
        if !state.pick(key: key) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { releaseKeys() } else { super.keyUp(with: event) }
    }

    @objc private func releaseKeys() {
        spaceHeld = false
        updateCursor()
    }

    @objc func undo(_ sender: Any?) {
        if let editor { editor.undoManager?.undo() } else if drag == nil { document.undo() }
    }
    @objc func redo(_ sender: Any?) {
        if let editor { editor.undoManager?.redo() } else if drag == nil { document.redo() }
    }
    @objc func toggleSmoothing(_ sender: Any?) { state.smoothsLines.toggle() }
    // The tags of these menu items are positions in the lists.
    @objc func pickTool(_ sender: NSMenuItem) { state.tool = Tool.allCases[sender.tag] }
    @objc func pickPaper(_ sender: NSMenuItem) { state.paper = Paper.allCases[sender.tag] }
    @objc func pickGrid(_ sender: NSMenuItem) { state.grid = Grid.allCases[sender.tag] }
    @objc func selectArea(_ sender: Any?) { state.tool = .area }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return editor?.undoManager?.canUndo ?? document.canUndo
        case #selector(redo(_:)): return editor?.undoManager?.canRedo ?? document.canRedo
        case #selector(copy(_:)): return !selection.isEmpty || overlay.area != nil
        case #selector(cut(_:)), #selector(delete(_:)), #selector(duplicate(_:)),
             #selector(bringToFront(_:)), #selector(sendToBack(_:)): return !selection.isEmpty
        case #selector(paste(_:)): return canPaste
        case #selector(selectAll(_:)): return !document.nodes.isEmpty
        case #selector(toggleSmoothing(_:)):
            item.state = state.smoothsLines ? .on : .off
            return true
        case #selector(pickTool(_:)): item.state = state.tool == Tool.allCases[item.tag] ? .on : .off; return true
        case #selector(pickPaper(_:)): item.state = state.paper == Paper.allCases[item.tag] ? .on : .off; return true
        case #selector(pickGrid(_:)): item.state = state.grid == Grid.allCases[item.tag] ? .on : .off; return true
        case #selector(saveAs(_:)):
            item.title = overlay.area != nil ? "Save Area As PNG or PDF…" : !selection.isEmpty ? "Save Selection As PNG or PDF…" : "Save As PNG or PDF…"
            return canExport
        case #selector(copyAsImage(_:)):
            item.title = overlay.area != nil ? "Copy Area as Image" : !selection.isEmpty ? "Copy Selection as Image" : "Copy as Image"
            return canExport
        default: return true
        }
    }

    // MARK: Title bar

    /// The strip under the invisible title bar works like a title bar: it moves the window and never draws.
    func isInTitleBar(_ point: CGPoint) -> Bool {
        guard let window else { return false }
        let titleBar = window.frame.height - window.contentLayoutRect.height     // 0 in full screen
        return point.y < titleBar
    }

    /// Does what a double-click on a title bar does, as set in System Settings > Desktop & Dock.
    private func titleBarDoubleClicked() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": window?.performMiniaturize(nil)
        default: window?.performZoom(nil)
        }
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { updateCursor() }
    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    func updateCursor() {
        guard let window, window.isKeyWindow else { return }
        // Over the toolbar the normal arrow belongs to the buttons.
        let point = window.mouseLocationOutsideOfEventStream
        guard let hit = window.contentView?.superview?.hitTest(point), hit === self else {
            if bounds.contains(convert(point, from: nil)) { NSCursor.arrow.set() }
            return
        }
        if case .pan = drag { NSCursor.closedHand.set(); return }
        if spaceHeld { NSCursor.openHand.set(); return }
        if drag == nil, isInTitleBar(convert(point, from: nil)) { NSCursor.arrow.set(); return }
        switch state.tool {
        case .draw, .shape, .note, .fill, .area: NSCursor.crosshair.set()
        case .eyedropper: eyedropperCursor(at: camera.toCanvas(convert(point, from: nil))).set()
        case .text: NSCursor.iBeam.set()
        case .select: selectCursor(at: camera.toCanvas(convert(point, from: nil))).set()
        case .eraser: CanvasView.eraserCursor(radius: state.style.eraserRadius).set()
        }
    }

    private static func eraserCursor(radius: CGFloat) -> NSCursor {
        let side = radius * 2 + 4
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            NSColor.white.withAlphaComponent(0.5).setFill()
            circle.fill()
            NSColor.white.setStroke(); circle.lineWidth = 3; circle.stroke()
            NSColor.black.setStroke(); circle.lineWidth = 1; circle.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }
}

/// Transparent layer on top of the tiles for whatever is changing right now, plus the selection handles.
final class OverlayView: NSView {
    struct Handles: Equatable {
        var frame: Frame
        var lineEnds: [CGPoint]?        // a single line has handles at its ends instead of a box
        var canRotate = true
        /// Handles in the middle of the sides, which stretch in one direction. Not for text, which keeps its shape.
        var canStretch = true
    }

    static let handlePadding: CGFloat = 5       // all in screen points
    static let rotateDistance: CGFloat = 26

    var dark = false
    var camera = Camera() {
        didSet { if hasContent, camera != oldValue { needsDisplay = true } }
    }
    var pendingNodes: () -> [Node] = { [] }
    var liveNodes: [Node] = [] {
        didSet { refresh((oldValue + liveNodes).map(\.bounds)) }
    }
    /// Stands in for the live nodes while dragging a very large selection.
    var snapshot: (pieces: [(image: CGImage, area: CGRect)], change: FrameChange)? { didSet { needsDisplay = true } }
    var handles: Handles? { didSet { if handles != oldValue { needsDisplay = true } } }
    var marquee: CGRect? { didSet { if marquee != oldValue { needsDisplay = true } } }
    /// What sticks out of the page is not shown (the canvas covers what lies around it).
    var page: CGRect? { didSet { if page != oldValue { needsDisplay = true } } }
    /// The area chosen for copying or saving.
    var area: CGRect? { didSet { if area != oldValue { needsDisplay = true } } }

    private var hasContent: Bool {
        !liveNodes.isEmpty || handles != nil || marquee != nil || snapshot != nil || area != nil || !pendingNodes().isEmpty
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the canvas

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh(_ canvasRects: [CGRect]) {
        if canvasRects.count > 20 { needsDisplay = true; return }
        for rect in canvasRects where !rect.isNull {
            setNeedsDisplay(camera.toView(rect).insetBy(dx: -2, dy: -2).intersection(bounds))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hasContent, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let area = camera.toCanvas(dirtyRect)
        ctx.saveGState()
        if let page { ctx.clip(to: camera.toView(page)) }
        ctx.scaleBy(x: camera.scale, y: camera.scale)
        ctx.translateBy(x: -camera.origin.x, y: -camera.origin.y)
        for node in pendingNodes() + liveNodes where node.bounds.intersects(area) {
            node.draw(in: ctx, dark: dark, minWidth: TileRenderer.minLineWidth / camera.scale,
                      pixels: camera.scale * (window?.backingScaleFactor ?? 2))
        }
        if let snapshot {
            let o = snapshot.change.map(.zero)
            let x = snapshot.change.map(CGPoint(x: 1, y: 0)) - o, y = snapshot.change.map(CGPoint(x: 0, y: 1)) - o
            ctx.concatenate(CGAffineTransform(a: x.x, b: x.y, c: y.x, d: y.y, tx: o.x, ty: o.y))
            for piece in snapshot.pieces {
                ctx.saveGState()
                ctx.translateBy(x: piece.area.minX, y: piece.area.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(piece.image, in: CGRect(origin: .zero, size: piece.area.size))
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()

        let accent = NSColor.controlAccentColor
        if let chosen = self.area {
            let rect = camera.toView(chosen)
            ctx.saveGState()
            ctx.addRect(bounds)
            ctx.addRect(rect)
            ctx.clip(using: .evenOdd)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.18))
            ctx.fill(bounds)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(rect)
            ctx.restoreGState()
        }
        if let marquee {
            let rect = camera.toView(marquee)
            ctx.setFillColor(accent.withAlphaComponent(0.1).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
        }
        if let handles {
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.5)
            func knob(_ p: CGPoint) {
                let circle = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                ctx.setFillColor(.white)
                ctx.fillEllipse(in: circle)
                ctx.strokeEllipse(in: circle)
            }
            if let ends = handles.lineEnds {
                ends.map(camera.toView).forEach(knob)
            } else {
                let corners = OverlayView.handleCorners(handles.frame, camera: camera)
                ctx.addLines(between: corners)
                ctx.closePath()
                ctx.strokePath()
                if handles.canRotate {
                    let top = (corners[0] + corners[1]) * 0.5, knobPoint = OverlayView.rotateHandle(handles.frame, camera: camera)
                    ctx.strokeLineSegments(between: [top, knobPoint])
                    knob(knobPoint)
                }
                corners.forEach(knob)
                if handles.canStretch, corners[0].distance(to: corners[2]) > 60 {
                    for i in 0..<4 {
                        let middle = (corners[i] + corners[(i + 1) % 4]) * 0.5
                        let pill = CGRect(x: middle.x - 4, y: middle.y - 4, width: 8, height: 8)
                        ctx.setFillColor(.white)
                        ctx.fillEllipse(in: pill)
                        ctx.strokeEllipse(in: pill)
                    }
                }
            }
        }
    }

    /// Corner handles in view coordinates, a little outside the box.
    static func handleCorners(_ frame: Frame, camera: Camera) -> [CGPoint] {
        var padded = frame
        padded.size.width += 2 * handlePadding / camera.scale
        padded.size.height += 2 * handlePadding / camera.scale
        return padded.corners.map(camera.toView)
    }

    /// The middle of each side, in view coordinates: top, right, bottom, left.
    static func sideHandles(_ frame: Frame, camera: Camera) -> [CGPoint] {
        let c = handleCorners(frame, camera: camera)
        return (0..<4).map { (c[$0] + c[($0 + 1) % 4]) * 0.5 }
    }

    static func rotateHandle(_ frame: Frame, camera: Camera) -> CGPoint {
        let c = handleCorners(frame, camera: camera)
        return (c[0] + c[1]) * 0.5 + CGPoint(x: 0, y: -rotateDistance).rotated(by: frame.rotation)
    }
}
