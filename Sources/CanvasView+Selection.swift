import AppKit

/// Moving, resizing or rotating the selection. The document only changes once, at the end.
struct TransformSession {
    let items: [Item]
    let frame: Frame
    let isDuplicate: Bool
    var change: FrameChange
    var line: Item?         // dragging one end of a line
    var anchorCorner: Int?  // opposite corner kept in place while resizing

    var results: [Item] {
        if let line { return [line] }
        return items.map { item in
            var moved = item.following(change)
            if items.count == 1, let corner = anchorCorner, case .text(var text) = moved.content {
                // System font letters get proportionally wider at small sizes; keep the anchor corner pinned.
                let anchor = change.from.corners[corner], sign = Frame.cornerSigns[corner]
                let offset = CGPoint(x: sign.x * text.frame.size.width / 2, y: sign.y * text.frame.size.height / 2)
                text.frame.center = anchor - offset.rotated(by: text.frame.rotation)
                moved.content = .text(text)
            }
            return moved
        }
    }
}

/// Copied objects, together with the pictures they need.
private struct Clip: Codable {
    var items: [Item]
    var images: [Data]

    init(_ items: [Item]) {
        self.items = items
        images = BoardFile(items: items).imageNames.compactMap { ImageLibrary.shared[$0]?.data }
    }
}

extension CanvasView {
    private static let itemsType = NSPasteboard.PasteboardType("app.sprawl.items")
    /// Above this many objects, dragging shows a picture of them instead of redrawing each one.
    private static let liveLimit = 400

    // MARK: Selection box

    private var currentFrame: Frame? {
        if let transform {
            if transform.items.count == 1, transform.line == nil,
               case .text = transform.items[0].content, let node = overlay.liveNodes.first {
                return node.frame
            }
            return transform.change.to
        }
        if selectedNodes.count == 1 { return selectedNodes[0].frame }
        guard !selectedNodes.isEmpty else { return nil }
        return Frame(selectedNodes.reduce(CGRect.null) { $0.union($1.bounds) })
    }

    private var canStretch: Bool {
        !selectedNodes.contains { if case .text = $0.item.content { true } else { false } }
    }

    func updateSelectionOverlay() {
        guard let frame = currentFrame, editor == nil else { overlay.handles = nil; return }
        var handles = OverlayView.Handles(frame: frame)
        let single = transform?.line ?? (selectedNodes.count == 1 ? (transform?.results.first ?? selectedNodes[0].item) : nil)
        if let single, case .line(let line) = single.content { handles.lineEnds = [line.start, line.end] }
        handles.canStretch = canStretch
        overlay.handles = handles
    }

    func updateSelectionInfo() {
        guard !selectedNodes.isEmpty else { if state.selection != nil { state.selection = nil }; return }
        var info = SelectionInfo(count: selectedNodes.count)
        for node in selectedNodes {
            switch node.item.content {
            case .stroke(let s): info.color = info.color ?? s.color; info.width = info.width ?? s.width * camera.scale
            case .line(let l): info.color = info.color ?? l.color; info.width = info.width ?? l.width * camera.scale
            case .shape(let s):
                info.hasShapes = true
                info.color = info.color ?? s.border
                info.fill = info.fill ?? s.fill
                info.width = info.width ?? s.width * camera.scale
            case .picture: break
            case .area(let a): info.color = info.color ?? a.color
            case .text(let t): info.color = info.color ?? t.note ?? t.color; info.fontSize = info.fontSize ?? t.fontSize * camera.scale
            }
        }
        info.onlyNotes = selectedNodes.allSatisfy { if case .text(let t) = $0.item.content { t.note != nil } else { false } }
        info.hasColor = selectedNodes.contains { if case .picture = $0.item.content { false } else { true } }
        if state.selection != info { state.selection = info }
    }

    private enum Handle { case corner(Int), side(Int), rotate, lineEnd(isStart: Bool) }

    private func handle(at p: CGPoint) -> Handle? {
        guard let handles = overlay.handles else { return nil }
        let v = camera.toView(p), reach: CGFloat = 10
        if let ends = handles.lineEnds {
            if camera.toView(ends[1]).distance(to: v) < reach { return .lineEnd(isStart: false) }
            if camera.toView(ends[0]).distance(to: v) < reach { return .lineEnd(isStart: true) }
            return nil
        }
        if OverlayView.rotateHandle(handles.frame, camera: camera).distance(to: v) < reach { return .rotate }
        let corners = OverlayView.handleCorners(handles.frame, camera: camera)
        // Bottom right wins on tiny objects, where all handles are close together.
        if let i = [2, 1, 3, 0].first(where: { corners[$0].distance(to: v) < reach }) { return .corner(i) }
        if handles.canStretch, corners[0].distance(to: corners[2]) > 60,
           let i = OverlayView.sideHandles(handles.frame, camera: camera).firstIndex(where: { $0.distance(to: v) < reach }) { return .side(i) }
        // Just outside a corner, as in photo editors: turning.
        if handles.canRotate, !handles.frame.contains(p, margin: OverlayView.handlePadding / camera.scale),
           corners.contains(where: { $0.distance(to: v) < 30 }) { return .rotate }
        return nil
    }

    /// A curved arrow with a head at each end.
    static let rotateCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { _ in
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 12, y: 6), radius: 10, startAngle: 25, endAngle: 155)
            let left = NSPoint(x: 12 - 10 * cos(CGFloat.pi * 25 / 180), y: 6 + 10 * sin(CGFloat.pi * 25 / 180))
            let right = NSPoint(x: 12 + 10 * cos(CGFloat.pi * 25 / 180), y: 6 + 10 * sin(CGFloat.pi * 25 / 180))
            for (tip, side) in [(right, CGFloat(1)), (left, CGFloat(-1))] {
                arc.move(to: NSPoint(x: tip.x - 4 * side, y: tip.y - 1))
                arc.line(to: tip)
                arc.line(to: NSPoint(x: tip.x + 1 * side, y: tip.y + 5))
            }
            arc.lineCapStyle = .round
            arc.lineJoinStyle = .round
            NSColor.white.setStroke(); arc.lineWidth = 4; arc.stroke()
            NSColor.black.setStroke(); arc.lineWidth = 1.6; arc.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()

    private func node(at p: CGPoint) -> Node? {
        document.nodes.last { $0.isHit(by: p, tolerance: 5 / camera.scale) }
    }

    func selectCursor(at p: CGPoint) -> NSCursor {
        switch handle(at: p) {
        case .corner(let i): return .frameResize(position: [.topLeft, .topRight, .bottomRight, .bottomLeft][i], directions: .all)
        case .side(let i): return .frameResize(position: [.top, .right, .bottom, .left][i], directions: .all)
        case .rotate: return CanvasView.rotateCursor
        case .lineEnd: return .crosshair
        case nil: return .arrow
        }
    }

    // MARK: Mouse

    func selectMouseDown(_ event: NSEvent, at p: CGPoint) {
        let hit = node(at: p)
        if event.clickCount == 2, let hit, case .text = hit.item.content {
            editText(hit, at: p)
            return
        }
        switch handle(at: p) {
        case .corner(let i):
            drag = .resize(corner: i, grabOffset: currentFrame!.corners[i] - p)
            return
        case .side(let i):
            drag = .side(i, grabOffset: currentFrame!.sideMiddle(i) - p)
            return
        case .rotate:
            let frame = currentFrame!, d = p - frame.center
            drag = .rotate(offset: frame.rotation - atan2(d.y, d.x))
            return
        case .lineEnd(let isStart): drag = .lineEnd(isStart: isStart); return
        case nil: break
        }
        let shift = event.modifierFlags.contains(.shift)
        if let hit, shift {
            selection.formSymmetricDifference([hit.id])
            return
        }
        if let hit, !selection.contains(hit.id), !(selection.count > 0 && currentFrame!.contains(p)) {
            selection = [hit.id]
            drag = .move(start: p, clicked: hit.id, wasSelected: false)
        } else if !selection.isEmpty, hit.map({ selection.contains($0.id) }) ?? false || currentFrame!.contains(p) {
            let wasSelected = selection.count == 1 && hit.map { selection.contains($0.id) } == true
            drag = .move(start: p, clicked: hit?.id, wasSelected: wasSelected)
        } else {
            drag = .marquee(start: p, before: shift ? selection : [])
            if !shift { selection = [] }
        }
    }

    func selectMouseDragged(_ event: NSEvent, at p: CGPoint) {
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .marquee(let start, let before):
            let rect = CGRect(from: start, to: p)
            overlay.marquee = rect
            selection = before.union(document.nodes.filter { $0.touches(rect) }.map(\.id))
        case .move(let start, _, _):
            if transform == nil {
                guard start.distance(to: p) * camera.scale > 3 else { return }
                beginTransform(duplicate: event.modifierFlags.contains(.option))
            }
            var d = p - start
            if shift { if abs(d.x) > abs(d.y) { d.y = 0 } else { d.x = 0 } }    // straight moves
            guard let frame = transform?.frame else { return }
            transform?.change.to.center = frame.center + d
            showTransform()
        case .resize(let corner, let offset):
            beginTransform()
            guard let frame = transform?.frame else { return }
            transform?.anchorCorner = (corner + 2) % 4
            let keepRatio = canStretch ? (keepsRatio != shift) : true
            transform?.change.to = frame.resized(corner: corner, to: p + offset, keepRatio: keepRatio,
                                                            minSize: 6 / camera.scale)
            showTransform()
        case .side(let side, let offset):
            beginTransform()
            guard let frame = transform?.frame else { return }
            transform?.change.to = frame.resized(side: side, to: p + offset, minSize: 6 / camera.scale)
            showTransform()
        case .rotate(let offset):
            beginTransform()
            guard let frame = transform?.frame else { return }
            let d = p - frame.center
            var angle = atan2(d.y, d.x) + offset
            let step = CGFloat.pi / 12
            let nearest = (angle / (.pi / 2)).rounded() * (.pi / 2)
            if shift { angle = (angle / step).rounded() * step } else if abs(angle - nearest) < 0.04 { angle = nearest }
            transform?.change.to.rotation = angle
            showTransform()
        case .lineEnd(let isStart):
            beginTransform()
            guard let item = transform?.items.first, case .line(var line) = item.content else { return }
            if isStart { line.start = shift ? Geometry.snapped(p, from: line.end) : p }
            else { line.end = shift ? Geometry.snapped(p, from: line.start) : p }
            transform?.line = Item(id: item.id, .line(line))
            showTransform()
        default:
            break
        }
    }

    /// A single shape stretches freely and Shift keeps its ratio. Everything else is the other way round.
    private var keepsRatio: Bool {
        if selectedNodes.count == 1, case .shape = selectedNodes[0].item.content { return false }
        return true
    }

    // MARK: Transforming

    private func beginTransform(duplicate: Bool = false) {
        guard transform == nil, let frame = currentFrame else { return }
        let items = selectedNodes.map { duplicate ? Item($0.item.content) : $0.item }
        transform = TransformSession(items: items, frame: frame, isDuplicate: duplicate, change: FrameChange(from: frame, to: frame))
        if selectedNodes.count > CanvasView.liveLimit {
            let pieces = TileRenderer.pieces(of: camera.toCanvas(bounds), nodes: selectedNodes, scale: camera.scale,
                                             ratio: window?.backingScaleFactor ?? 2, dark: overlay.dark)
            overlay.snapshot = (pieces, transform!.change)
        }
        if !duplicate { tiles.hide(selectedNodes) }
    }

    private func showTransform() {
        guard let transform else { return }
        if transform.items.count > CanvasView.liveLimit {
            overlay.snapshot?.change = transform.change
        } else {
            overlay.liveNodes = transform.results.map(Node.init)
        }
        updateSelectionOverlay()
    }

    func finishTransform() {
        guard let session = transform else { return }
        transform = nil
        overlay.liveNodes = []
        overlay.snapshot = nil
        let results = session.results
        if session.isDuplicate {
            document.append(results.map(Node.init))
            selection = Set(results.map(\.id))
        } else {
            tiles.unhide()      // the document change below redraws the old and new places
            let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
            document.update(selection) { byID[$0.id] }
        }
    }

    func nudge(by d: CGPoint) {
        guard drag == nil, let frame = currentFrame else { return }
        var moved = frame
        moved.center = moved.center + d
        let change = FrameChange(from: frame, to: moved)
        document.update(selection, merging: "nudge") { $0.following(change) }
    }

    func restyle(_ change: Item.StyleChange) {
        if let editor {
            editor.restyle(change, camera: camera)
            if state.selection != nil {
                state.selection?.color = editor.box.note ?? editor.box.color
                state.selection?.fontSize = editor.box.fontSize * camera.scale
            }
            return
        }
        guard state.tool == .select, drag == nil else { return }
        var scaled = change
        let key: String
        switch change {
        case .width(let w): scaled = .width(w / camera.scale); key = "width"
        case .fontSize(let s): scaled = .fontSize(s / camera.scale); key = "fontSize"
        case .color: key = "color"
        case .fill: key = "fill"
        }
        document.update(selection, merging: key) { $0.restyled(scaled) }
    }

    // MARK: Commands

    @objc func delete(_ sender: Any?) {
        guard drag == nil else { return }
        document.delete(selection)
    }

    @objc func duplicate(_ sender: Any?) {
        add(selectedNodes.map(\.item), offset: CGPoint(x: 20, y: 20) * (1 / camera.scale))
    }

    @objc func bringToFront(_ sender: Any?) { document.reorder(selection, toFront: true) }
    @objc func sendToBack(_ sender: Any?) { document.reorder(selection, toFront: false) }

    override func selectAll(_ sender: Any?) {
        guard drag == nil else { return }
        state.tool = .select
        selection = Set(document.nodes.map(\.id))
    }

    @objc func copy(_ sender: Any?) {
        if overlay.area != nil { copyAsImage(sender); return }
        guard !selectedNodes.isEmpty, let data = try? JSONEncoder().encode(Clip(selectedNodes.map(\.item))) else { return }
        let board = pasteboard
        board.clearContents()
        board.setData(data, forType: CanvasView.itemsType)
    }

    @objc func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    var canPaste: Bool {
        pasteboard.availableType(from: [CanvasView.itemsType, .string, .fileURL] + CanvasView.imageTypes) != nil
    }

    @objc func paste(_ sender: Any?) {
        guard drag == nil else { return }
        let board = pasteboard
        var middle = camera.toCanvas(viewCenter)
        if let page, !isOnPage(middle) { middle = page.rect.center }
        if let data = board.data(forType: CanvasView.itemsType), let clip = try? JSONDecoder().decode(Clip.self, from: data) {
            clip.images.forEach { ImageLibrary.shared.add($0) }
            let items = clip.items
            let box = items.reduce(CGRect.null) { $0.union(Node($1).bounds) }
            // Next to the original if that is in view, otherwise where the user is looking.
            let isVisible = camera.toCanvas(bounds).intersects(box)
            add(items, offset: isVisible ? CGPoint(x: 20, y: 20) * (1 / camera.scale) : middle - box.center)
            return
        }
        let images = CanvasView.images(on: board)
        if !images.isEmpty {
            addImages(images, at: middle)
        } else if let text = board.string(forType: .string), !text.isEmpty {
            let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
            let box = TextBox(text: clean, fontSize: state.style.fontSize / camera.scale, color: state.style.textColor, topLeft: .zero)
            add([Item(.text(box))], offset: middle - box.frame.center)
        }
    }

    /// Adds copies of the items with new identities and selects them.
    private func add(_ items: [Item], offset: CGPoint) {
        guard drag == nil, !items.isEmpty else { return }
        let from = Frame(CGRect(x: 0, y: 0, width: 1, height: 1))
        var to = from
        to.center = to.center + offset
        let copies = items.map { Item($0.following(FrameChange(from: from, to: to)).content) }
        document.append(copies.map(Node.init))
        state.tool = .select
        selection = Set(copies.map(\.id))
    }
}
