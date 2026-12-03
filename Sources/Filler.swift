import CoreGraphics
import Foundation

/// The paint bucket. It draws the lines around a click into an invisible black and white picture,
/// floods the spot from there and turns the result back into an outline.
enum Filler {
    enum Result {
        /// Give an existing object a new color (or fill).
        case recolor(Node, Item.StyleChange)
        /// Add a new area at this place in the stack.
        case add(Area, index: Int)
        case open
    }

    /// Gaps up to about twice this many screen points are bridged.
    private static let bridges: [CGFloat] = [0, 2, 4.5]
    private static let maxPixels: CGFloat = 16_000_000

    /// `view`: the visible part of the canvas, `scale`: the zoom.
    static func fill(at p: CGPoint, color: InkColor, nodes: [Node], view: CGRect, scale: CGFloat) -> Result {
        // Whatever covers everything below it at this spot.
        let base = nodes.lastIndex { covers($0, p) }

        // Clicking right on a line colors the line.
        for node in nodes[(base ?? 0)...].reversed() {
            switch node.item.content {
            case .stroke(let s) where s.kind != .highlighter && node.isHit(by: p, tolerance: 0): return .recolor(node, .color(color))
            case .line where node.isHit(by: p, tolerance: 0): return .recolor(node, .color(color))
            case .shape(let s) where s.border != nil && Geometry.touches(node.outline, p, p, radius: s.width / 2): return .recolor(node, .color(color))
            default: break
            }
        }

        let area = view.insetBy(dx: -view.width * 0.25, dy: -view.height * 0.25)
        let perUnit = min(2 * scale, sqrt(maxPixels / (area.width * area.height)))
        let walls = nodes.enumerated().filter { $0.offset >= base ?? 0 && $0.element.bounds.intersects(area) }
            .compactMap { Wall($0.element, isBase: $0.offset == base) }
        let insideShapes = nodes.enumerated().reversed().filter { index, node in
            guard index > base ?? -1, case .shape = node.item.content else { return false }
            return node.path.contains(p)
        }

        if let region = Raster(area: area, perUnit: perUnit, walls: walls).region(at: p, bridges: bridges.map { $0 / scale }) {
            // A whole shape? Then it simply gets a fill color, unless that would cover something drawn before it.
            for (index, node) in insideShapes where region.matches(node) {
                let hidesSomething = nodes[((base ?? -1) + 1)..<index].contains { $0.bounds.intersects(node.path.boundingBoxOfPath) }
                if !hidesSomething { return .recolor(node, .fill(color)) }
            }
            if let base, region.matches(nodes[base]) { return recolorBase(nodes[base], color) }
            // Everything on a picture around what is drawn there: no outline holds the paint.
            if let base, case .picture = nodes[base].item.content, region.spans(nodes[base]) { return .open }
            return .add(Area(loops: region.loops, color: color, grain: 1 / perUnit), index: base.map { $0 + 1 } ?? 0)
        }
        // Not closed as far as we can see: perhaps the object itself is larger than the window.
        if let shape = insideShapes.first?.element { return .recolor(shape, .fill(color)) }
        if let base { return recolorBase(nodes[base], color) }
        return .open
    }

    private static func recolorBase(_ node: Node, _ color: InkColor) -> Result {
        switch node.item.content {
        case .picture: .open
        case .shape: .recolor(node, .fill(color))
        default: .recolor(node, .color(color))
        }
    }

    private static func covers(_ node: Node, _ p: CGPoint) -> Bool {
        guard node.bounds.contains(p) else { return false }
        switch node.item.content {
        case .picture(let picture): return picture.frame.contains(p)
        case .text(let text): return text.note != nil && text.frame.contains(p)
        case .shape(let shape): return shape.fill != nil && node.path.contains(p)
        case .area: return node.path.contains(p, using: .evenOdd)
        case .stroke, .line: return false
        }
    }

    /// Something paint can't cross.
    struct Wall {
        let path: CGPath
        let width: CGFloat
        /// New areas go on top of this one, so they must not reach under its line.
        let isBase: Bool

        init?(_ node: Node, isBase: Bool) {
            self.isBase = isBase
            switch node.item.content {
            case .stroke(let stroke) where stroke.kind != .highlighter: path = node.path; width = stroke.width
            case .line(let line): path = node.path; width = line.width
            case .shape(let shape): path = node.path; width = shape.border == nil ? 0 : shape.width
            case .area, .picture:
                guard isBase else { return nil }
                path = node.path; width = 0
            case .text(let text):
                guard isBase, text.note != nil else { return nil }
                path = Geometry.straightPath(through: node.outline); width = 0
            default: return nil
            }
        }
    }

    struct Region {
        let loops: [[CGPoint]]
        let box: CGRect
        let size: CGFloat           // in square canvas units
        let pixel: CGFloat

        private func box(of node: Node) -> CGRect {
            let box = node.path.boundingBoxOfPath
            return box.isEmpty ? node.frame.bounds : box
        }

        private func border(of node: Node) -> CGFloat {
            if case .shape(let shape) = node.item.content, shape.border != nil { return shape.width }
            return 0
        }

        /// Does it reach all four sides of the object?
        func spans(_ node: Node) -> Bool {
            let goal = box(of: node)
            let slack = max(6 * pixel, max(goal.width, goal.height) * 0.02) + border(of: node)
            return abs(goal.minX - box.minX) < slack && abs(goal.maxX - box.maxX) < slack
                && abs(goal.minY - box.minY) < slack && abs(goal.maxY - box.maxY) < slack
        }

        /// Is this the whole inside of the object?
        func matches(_ node: Node) -> Bool {
            guard spans(node) else { return false }
            let goal = box(of: node), width = border(of: node)
            if case .area(let area) = node.item.content {
                let whole = abs(area.loops.reduce(0) { $0 + Filler.signedSize($1) })
                return size > whole * 0.85
            }
            let whole = abs(Filler.signedSize(node.outline))
            // The line itself takes up room in small shapes.
            let inner = whole * max(0, 1 - width / max(goal.width, 1e-9)) * max(0, 1 - width / max(goal.height, 1e-9))
            return size > inner * 0.85
        }
    }

    static func signedSize(_ loop: [CGPoint]) -> CGFloat {
        guard let o = loop.first else { return 0 }
        var sum: CGFloat = 0
        for i in loop.indices {
            let a = loop[i] - o, b = loop[(i + 1) % loop.count] - o
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    // MARK: The black and white picture

    private struct Raster {
        let area: CGRect
        let perUnit: CGFloat
        let walls: [Wall]
        let w: Int, h: Int

        init(area: CGRect, perUnit: CGFloat, walls: [Wall]) {
            self.area = area; self.perUnit = perUnit; self.walls = walls
            w = max(Int(area.width * perUnit), 8); h = max(Int(area.height * perUnit), 8)
        }

        /// One byte per pixel, 1 where there is a wall.
        private func mask(_ width: (Wall) -> CGFloat) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: w * h)
            pixels.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: perUnit, y: -perUnit)
                ctx.translateBy(x: -area.minX, y: -area.minY)
                ctx.setStrokeColor(gray: 1, alpha: 1)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                for wall in walls {
                    ctx.setLineWidth(max(width(wall), 1.2 / perUnit))
                    ctx.addPath(wall.path)
                    ctx.strokePath()
                }
            }
            for i in pixels.indices { pixels[i] = pixels[i] > 90 ? 1 : 0 }
            return pixels
        }

        func region(at p: CGPoint, bridges: [CGFloat]) -> Region? {
            let sx = Int((p.x - area.minX) * perUnit), sy = Int((p.y - area.minY) * perUnit)
            guard !walls.isEmpty, sx > 0, sy > 0, sx < w - 1, sy < h - 1 else { return nil }
            let full = mask { $0.width }
            for bridge in bridges {
                // Thicker lines close small gaps. Only tried if the exact lines leave the area open.
                var pixels = bridge == 0 ? full : mask { $0.width + 2 * bridge }
                guard flood(&pixels, from: sy * w + sx) else { continue }
                grow(&pixels, full: full, bridge: Int((bridge * perUnit * 2).rounded(.up)))
                return trace(pixels)
            }
            return nil
        }

        /// Marks everything reachable with 2. Returns false if the paint runs out of the picture.
        private func flood(_ pixels: inout [UInt8], from seed: Int) -> Bool {
            guard pixels[seed] == 0 else { return false }
            let (w, h) = (w, h)
            return pixels.withUnsafeMutableBufferPointer { px in
                var stack = [seed]
                while let start = stack.popLast() {
                    if px[start] != 0 { continue }
                    let y = start / w
                    if y == 0 || y == h - 1 { return false }
                    var left = start, right = start
                    while px[left - 1] == 0 { left -= 1; if left % w == 0 { return false } }
                    while px[right + 1] == 0 { right += 1; if right % w == w - 1 { return false } }
                    for i in left...right { px[i] = 2 }
                    for row in [-w, w] {
                        var inRun = false
                        for i in left...right {
                            let free = px[i + row] == 0
                            if free, !inRun { stack.append(i + row) }
                            inRun = free
                        }
                    }
                }
                return true
            }
        }

        /// First back into the corners that bridging cut off, then under the lines up to their middle,
        /// so no paper shows between paint and line.
        private func grow(_ pixels: inout [UInt8], full: [UInt8], bridge: Int) {
            let core = mask { $0.isBase ? $0.width : $0.width * 0.3 }
            let widest = walls.map(\.width).max() ?? 0
            let (w, h) = (w, h)
            func spread(_ frontier: [Int], steps: Int, _ allowed: (Int) -> Bool) {
                var frontier = frontier
                for _ in 0..<steps {
                    var next: [Int] = []
                    for i in frontier {
                        for n in [i - 1, i + 1, i - w, i + w] where pixels[n] != 2 && allowed(n) {
                            let x = n % w, y = n / w
                            guard x > 1, y > 1, x < w - 2, y < h - 2 else { continue }
                            pixels[n] = 2
                            next.append(n)
                        }
                    }
                    if next.isEmpty { return }
                    frontier = next
                }
            }
            func edge() -> [Int] {
                var out: [Int] = []
                for i in w..<(w * h - w) where pixels[i] == 2 {
                    if pixels[i - 1] != 2 || pixels[i + 1] != 2 || pixels[i - w] != 2 || pixels[i + w] != 2 { out.append(i) }
                }
                return out
            }
            if bridge > 0 { spread(edge(), steps: bridge) { full[$0] == 0 } }
            spread(edge(), steps: min(Int(widest * perUnit / 2) + 1, 400)) { full[$0] == 1 && core[$0] == 0 }
        }

        /// Walks around the painted pixels and returns smooth outlines.
        private func trace(_ pixels: [UInt8]) -> Region? {
            // Every border between a painted and an unpainted pixel, keyed by where it starts.
            var edges: [Int: [Int]] = [:]
            var count = 0
            let vw = w + 1
            for y in 1..<h - 1 {
                for x in 1..<w - 1 where pixels[y * w + x] == 2 {
                    let i = y * w + x, v = y * vw + x
                    count += 1
                    if pixels[i - w] != 2 { edges[v, default: []].append(v + 1) }
                    if pixels[i + 1] != 2 { edges[v + 1, default: []].append(v + 1 + vw) }
                    if pixels[i + w] != 2 { edges[v + 1 + vw, default: []].append(v + vw) }
                    if pixels[i - 1] != 2 { edges[v + vw, default: []].append(v) }
                }
            }
            var loops: [[CGPoint]] = []
            func point(_ v: Int) -> CGPoint { CGPoint(x: CGFloat(v % vw), y: CGFloat(v / vw)) }
            for start in edges.keys.sorted() {
                while edges[start]?.isEmpty == false {
                    var raw: [CGPoint] = [], at = start
                    while let next = edges[at]?.popLast() {
                        raw.append((point(at) + point(next)) * 0.5)     // edge middles have far smaller steps than corners
                        at = next
                        if at == start { break }
                    }
                    guard raw.count > 8, abs(Filler.signedSize(raw)) > 6 else { continue }
                    var smooth = Geometry.simplify(raw + [raw[0]], tolerance: 0.6, block: 48)
                    smooth.removeLast()
                    guard smooth.count > 2 else { continue }
                    loops.append(smooth.map { area.origin + $0 * (1 / perUnit) })
                }
            }
            guard !loops.isEmpty else { return nil }
            let all = loops.joined(), xs = all.map(\.x), ys = all.map(\.y)
            return Region(loops: loops, box: CGRect(from: CGPoint(x: xs.min()!, y: ys.min()!), to: CGPoint(x: xs.max()!, y: ys.max()!)),
                          size: CGFloat(count) / (perUnit * perUnit), pixel: 1 / perUnit)
        }
    }
}
