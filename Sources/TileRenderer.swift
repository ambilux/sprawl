import AppKit
import IOSurface

/// Keeps the canvas fast: the visible area is drawn once into 512-point tiles on background threads,
/// and scrolling just moves those finished pictures around. Only changed or newly visible tiles are redrawn.
/// Tiles are drawn straight into graphics memory (IOSurface): a normal picture would be copied when it goes on
/// screen, which held up the main thread for about 20 ms each time new tiles arrived mid-zoom.
final class TileRenderer {
    static let tileSize: CGFloat = 512
    /// Lines never get thinner than this on screen (in points).
    static let minLineWidth: CGFloat = 0.5

    private struct Key: Hashable { var x, y: Int }
    private final class Tile {
        let layer = CALayer()
        var isStale = false
        /// When it was last on screen, counted in moves of the view.
        var seen = 0
    }
    private var moveCount = 0

    let host = CALayer()
    var dark = false { didSet { if dark != oldValue { invalidateAll() } } }
    var grid = Grid.none { didSet { if grid != oldValue { invalidateAll() } } }
    /// Objects the overlay is showing instead, because they are being dragged or edited.
    private(set) var hidden: Set<UUID> = []
    var pixelRatio: CGFloat = 2 { didSet { if pixelRatio != oldValue { invalidateAll() } } }

    /// Finished strokes that are not in the tiles yet. The overlay keeps showing them until they are,
    /// so nothing flickers when a stroke ends.
    private(set) var pending: [Node] = []
    var onPendingSettled: (([Node]) -> Void)?

    private var tiles: [Key: Tile] = [:]
    private var tileScale: CGFloat = 1          // zoom level the current tiles were drawn at
    private var camera = Camera()
    private var viewSize = CGSize.zero
    private var nodes: () -> [Node]

    /// While zooming, the tiles are only stretched: drawing everything again for every small step would flood
    /// the graphics card with new pictures. They are redrawn sharp once the zoom stops.
    private var isZooming = false
    private var zoomEnd: DispatchWorkItem?
    static let zoomPause: TimeInterval = 0.12

    private var isRendering = false
    private var dirtyDuringPass: [CGRect] = []
    private var everythingDirtyDuringPass = false
    private let queue = DispatchQueue(label: "sprawl.tiles", qos: .userInteractive)
    /// For the benchmark: when each pass started, was handed to the background, was drawn, and was put on screen.
    struct PassTiming { var tiles: Int; var start, prepared, drawn, placing, placed: CFTimeInterval }
    var onPass: ((PassTiming) -> Void)?

    init(nodes: @escaping () -> [Node]) {
        self.nodes = nodes
        host.anchorPoint = .zero
        host.masksToBounds = true
    }

    static func background(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    // MARK: Updates from the canvas

    func setCamera(_ camera: Camera, viewSize: CGSize) {
        if camera.scale != self.camera.scale { zoomed() }
        self.camera = camera
        self.viewSize = viewSize
        moveCount += 1
        for key in visibleKeys(scale: tileScale) { tiles[key]?.seen = moveCount }
        layoutTiles()
        renderIfNeeded()
    }

    private func zoomed() {
        isZooming = true
        zoomEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            self?.isZooming = false
            self?.renderIfNeeded()
        }
        zoomEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + TileRenderer.zoomPause, execute: end)
    }

    /// Mid-zoom, the stretched tiles do as long as they cover the screen and are not too blurry.
    private func stretchedTilesWillDo(at scale: CGFloat) -> Bool {
        isZooming && !tiles.isEmpty && scale / tileScale < 1.5
            && visibleKeys(scale: tileScale).allSatisfy { tiles[$0] != nil }
    }

    func documentChanged(_ edit: Edit, showUntilReady: Bool) {
        let removed = Set(edit.removed.map { ObjectIdentifier($0.node) })
        if !removed.isEmpty { pending.removeAll { removed.contains(ObjectIdentifier($0)) } }
        if showUntilReady { pending.append(contentsOf: edit.inserted.map(\.node)) }
        markStale(edit.dirtyRects)
        renderIfNeeded()
    }

    func hide(_ nodes: [Node]) {
        hidden = Set(nodes.map(\.id))
        markStale(nodes.map(\.bounds))
        renderIfNeeded()
    }

    /// `nodes`: what becomes visible again. Pass nothing if a document change redraws them anyway.
    func unhide(_ nodes: [Node] = []) {
        hidden = []
        guard !nodes.isEmpty else { return }
        markStale(nodes.map(\.bounds))
        renderIfNeeded()
    }

    private func markStale(_ canvasRects: [CGRect]) {
        let rects = canvasRects.map { $0.insetBy(dx: -1 / tileScale, dy: -1 / tileScale) }
        for (key, tile) in tiles where !tile.isStale {
            let area = canvasRect(key, scale: tileScale)
            if rects.contains(where: { $0.intersects(area) }) { tile.isStale = true }
        }
        if isRendering { dirtyDuringPass.append(contentsOf: rects) }
    }

    func invalidateAll() {
        host.backgroundColor = TileRenderer.background(dark: dark)
        tiles.values.forEach { $0.isStale = true }
        everythingDirtyDuringPass = isRendering
        renderIfNeeded()
    }

    /// Throws away everything, for switching to another board.
    func reset() {
        pending = []
        hidden = []
        tiles.values.forEach { $0.layer.removeFromSuperlayer() }
        tiles = [:]
        everythingDirtyDuringPass = isRendering
    }

    // MARK: Tile positions

    private func canvasRect(_ key: Key, scale: CGFloat) -> CGRect {
        let size = TileRenderer.tileSize / scale
        return CGRect(x: CGFloat(key.x) * size, y: CGFloat(key.y) * size, width: size, height: size)
    }

    private func visibleKeys(scale: CGFloat, margin: CGFloat = 0) -> [Key] {
        guard viewSize.width > 0, viewSize.height > 0 else { return [] }
        let size = TileRenderer.tileSize / scale
        let area = camera.toCanvas(CGRect(origin: .zero, size: viewSize).insetBy(dx: -margin, dy: -margin))
        let xs = Int((area.minX / size).rounded(.down))...Int((area.maxX / size).rounded(.down))
        let ys = Int((area.minY / size).rounded(.down))...Int((area.maxY / size).rounded(.down))
        return ys.flatMap { y in xs.map { Key(x: $0, y: y) } }
    }

    private func layoutTiles() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = CGRect(origin: .zero, size: viewSize)
        // Every tile edge sits exactly on a pixel: no blur and no seams between tiles, even mid-zoom.
        let corner = camera.toView(CGPoint.zero)
        let size = TileRenderer.tileSize * camera.scale / tileScale
        func snap(_ v: CGFloat) -> CGFloat { (v * pixelRatio).rounded() / pixelRatio }
        for (key, tile) in tiles {
            let a = CGPoint(x: snap(corner.x + CGFloat(key.x) * size), y: snap(corner.y + CGFloat(key.y) * size))
            let b = CGPoint(x: snap(corner.x + CGFloat(key.x + 1) * size), y: snap(corner.y + CGFloat(key.y + 1) * size))
            tile.layer.frame = CGRect(from: a, to: b)
        }
        CATransaction.commit()
    }

    // MARK: Drawing

    /// For the benchmark: the canvas areas of tiles on screen that are not drawn yet.
    func missingAreas() -> [CGRect] {
        visibleKeys(scale: tileScale).filter { tiles[$0] == nil }.map { canvasRect($0, scale: tileScale) }
    }

    private func renderIfNeeded() {
        guard !isRendering, viewSize.width > 0 else { return }
        let start = CACurrentMediaTime()
        let scale = camera.scale
        let visible = visibleKeys(scale: scale)
        var work: [Key]
        if scale != tileScale || tiles.isEmpty {
            if stretchedTilesWillDo(at: scale) { return }
            // New zoom level: redraw what is on screen. Zooming out, also a bit around it, for the next steps.
            work = isZooming && scale < tileScale ? visibleKeys(scale: scale, margin: max(viewSize.width, viewSize.height) / 4) : visible
        } else {
            work = visible.filter { tiles[$0]?.isStale ?? true }
            if work.isEmpty {
                // All good: prepare one tile all around for moving. (Less than what is kept, or they'd be drawn
                // again and again.)
                work = Array(visibleKeys(scale: scale, margin: TileRenderer.tileSize)
                    .filter { tiles[$0]?.isStale ?? true }.prefix(8))
            }
        }
        guard !work.isEmpty else { return }

        isRendering = true
        dirtyDuringPass = []
        everythingDirtyDuringPass = false
        let areas = work.map { canvasRect($0, scale: scale) }
        let union = areas.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1 / scale, dy: -1 / scale)
        let hidden = hidden
        let candidates = nodes().filter { $0.bounds.intersects(union) && (hidden.isEmpty || !hidden.contains($0.id)) }
        let settled = pending
        let (dark, ratio, grid) = (dark, pixelRatio, grid)

        let prepared = CACurrentMediaTime()
        queue.async {
            var images = [IOSurface?](repeating: nil, count: work.count)
            images.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let out = buffer
                // Without paper: the paper is only ever the host's background color. A tile with its own paper
                // can come out one shade off on some displays, which shows as a darker square around drawings.
                DispatchQueue.concurrentPerform(iterations: work.count) { i in
                    out[i] = TileRenderer.surface(of: areas[i], nodes: candidates, scale: scale, ratio: ratio, dark: dark, grid: grid)
                }
            }
            let finished = images, drawn = CACurrentMediaTime()
            DispatchQueue.main.async {
                let placing = CACurrentMediaTime()
                self.finishPass(work, finished, scale: scale, settled: settled)
                self.onPass?(PassTiming(tiles: work.count, start: start, prepared: prepared, drawn: drawn,
                                        placing: placing, placed: CACurrentMediaTime()))
            }
        }
    }

    private func finishPass(_ keys: [Key], _ images: [IOSurface?], scale: CGFloat, settled: [Node]) {
        isRendering = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if scale != tileScale {
            tiles.values.forEach { $0.layer.removeFromSuperlayer() }
            tiles = [:]
            tileScale = scale
        }
        for (key, image) in zip(keys, images) {
            let tile = tiles[key] ?? Tile()
            if tiles[key] == nil {
                host.addSublayer(tile.layer)
                tiles[key] = tile
            }
            tile.layer.contents = image     // nil for empty tiles: the paper shows through
            let area = canvasRect(key, scale: scale)
            tile.isStale = everythingDirtyDuringPass || dirtyDuringPass.contains { $0.intersects(area) }
        }
        dropDistantTiles()
        layoutTiles()
        CATransaction.commit()

        if !settled.isEmpty {
            let done = Set(settled.map { ObjectIdentifier($0) })
            pending.removeAll { done.contains(ObjectIdentifier($0)) }
            onPendingSettled?(settled)
        }
        renderIfNeeded()
    }

    /// Tiles near the screen stay, and so do the ones seen most recently, about one more screen's worth:
    /// moving back and forth finds them still drawn.
    private func dropDistantTiles() {
        let near = Set(visibleKeys(scale: tileScale, margin: TileRenderer.tileSize * 1.5))
        let far = tiles.filter { !near.contains($0.key) }.sorted { $0.value.seen > $1.value.seen }
        for (key, tile) in far.dropFirst(visibleKeys(scale: tileScale).count) {
            tile.layer.removeFromSuperlayer()
            tiles[key] = nil
        }
    }

    /// Draws an area without paper, split into 16 parts that are drawn at the same time.
    static func pieces(of area: CGRect, nodes: [Node], scale: CGFloat, ratio: CGFloat, dark: Bool) -> [(image: CGImage, area: CGRect)] {
        // Whole pixels per part, so there are no seams.
        let w = (area.width * scale * ratio / 4).rounded(.up) / (scale * ratio)
        let h = (area.height * scale * ratio / 4).rounded(.up) / (scale * ratio)
        let areas = (0..<16).map { CGRect(x: area.minX + CGFloat($0 % 4) * w, y: area.minY + CGFloat($0 / 4) * h, width: w, height: h) }
        var images = [CGImage?](repeating: nil, count: areas.count)
        images.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: areas.count) { i in
                out[i] = image(of: areas[i], nodes: nodes, scale: scale, ratio: ratio, dark: dark, transparent: true)
            }
        }
        return zip(images, areas).compactMap { image, area in image.map { ($0, area) } }
    }

    /// Draws one area of the canvas. Returns nil if there is nothing in it, unless `page` is given:
    /// then everything outside of it is covered.
    static func image(of area: CGRect, nodes: [Node], scale: CGFloat, ratio: CGFloat, dark: Bool,
                      grid: Grid = .none, transparent: Bool = false, page: CGRect? = nil) -> CGImage? {
        let visible = nodes.filter { $0.bounds.intersects(reach(of: area, scale: scale)) }
        guard !visible.isEmpty || grid != .none || page != nil else { return nil }
        let pixels = Int((area.width * scale * ratio).rounded()), rows = Int((area.height * scale * ratio).rounded())
        guard let ctx = CGContext(data: nil, width: pixels, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo)
        else { return nil }
        if !transparent {
            ctx.setFillColor(background(dark: dark))
            ctx.fill(CGRect(x: 0, y: 0, width: pixels, height: rows))
        }
        paint(area, visible, in: ctx, rows: rows, scale: scale, ratio: ratio, dark: dark, grid: grid)
        if let page { Page.coverOutside(of: page, in: area, ctx: ctx, dark: dark) }
        return ctx.makeImage()
    }

    /// Like `image`, without paper, but straight into graphics memory, which goes on screen without being copied.
    static func surface(of area: CGRect, nodes: [Node], scale: CGFloat, ratio: CGFloat, dark: Bool, grid: Grid) -> IOSurface? {
        let visible = nodes.filter { $0.bounds.intersects(reach(of: area, scale: scale)) }
        guard !visible.isEmpty || grid != .none else { return nil }
        let pixels = Int((area.width * scale * ratio).rounded()), rows = Int((area.height * scale * ratio).rounded())
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard pixels > 0, rows > 0,
              let surface = IOSurface(properties: [.width: pixels, .height: rows, .bytesPerElement: 4,
                                                   .pixelFormat: 0x42475241 /* BGRA, the same layout as `bitmapInfo` */])
        else { return nil }
        // Same colors as a picture: without this the screen would take the pixels as its own color space.
        if let colors = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colors) }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let ctx = CGContext(data: surface.baseAddress, width: pixels, height: rows, bitsPerComponent: 8,
                                  bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: bitmapInfo)
        else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: pixels, height: rows))
        paint(area, visible, in: ctx, rows: rows, scale: scale, ratio: ratio, dark: dark, grid: grid)
        return surface
    }

    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Lines are at least `minLineWidth` wide, so they may reach a little past their bounds.
    private static func reach(of area: CGRect, scale: CGFloat) -> CGRect {
        area.insetBy(dx: -minLineWidth / scale, dy: -minLineWidth / scale)
    }

    private static func paint(_ area: CGRect, _ visible: [Node], in ctx: CGContext, rows: Int, scale: CGFloat, ratio: CGFloat,
                              dark: Bool, grid: Grid) {
        ctx.translateBy(x: 0, y: CGFloat(rows))
        ctx.scaleBy(x: scale * ratio, y: -scale * ratio)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        grid.draw(area, in: ctx, scale: scale, dark: dark)
        for node in visible { node.draw(in: ctx, dark: dark, minWidth: minLineWidth / scale, pixels: scale * ratio) }
    }
}

/// The optional pattern on the paper. It never gets too dense or too wide: zooming switches its spacing.
enum Grid: String, CaseIterable {
    case none, dots, lines

    func draw(_ area: CGRect, in ctx: CGContext, scale: CGFloat, dark: Bool) {
        guard self != .none else { return }
        let spacing = 24 * pow(2, (-log2(scale)).rounded())
        let v = dark ? 1.0 : 0.0
        let reach = 2 / scale
        let xs = Int(((area.minX - reach) / spacing).rounded(.up))...Int(((area.maxX + reach) / spacing).rounded(.up))
        let ys = Int(((area.minY - reach) / spacing).rounded(.up))...Int(((area.maxY + reach) / spacing).rounded(.up))
        if self == .dots {
            ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 0.22))
            let r = 1 / scale
            for y in ys { for x in xs {
                ctx.addEllipse(in: CGRect(x: CGFloat(x) * spacing - r, y: CGFloat(y) * spacing - r, width: 2 * r, height: 2 * r))
            } }
            ctx.fillPath()
        } else {
            ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 0.09))
            let w = 1 / scale
            for x in xs { ctx.fill(CGRect(x: CGFloat(x) * spacing - w / 2, y: area.minY, width: w, height: area.height)) }
            for y in ys { ctx.fill(CGRect(x: area.minX, y: CGFloat(y) * spacing - w / 2, width: area.width, height: w)) }
        }
    }
}
