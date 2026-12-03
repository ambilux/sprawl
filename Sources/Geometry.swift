import CoreGraphics
import Foundation

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    func rotated(by angle: CGFloat) -> CGPoint {
        angle == 0 ? self : CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
    }
    var length: CGFloat { hypot(x, y) }
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

extension CGRect {
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// A box that can be rotated around its center.
struct Frame: Codable, Equatable {
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat = 0

    init(_ rect: CGRect) { center = rect.center; size = rect.size }

    /// Position relative to the center, with the rotation undone.
    func toLocal(_ p: CGPoint) -> CGPoint { (p - center).rotated(by: -rotation) }
    func toCanvas(_ p: CGPoint) -> CGPoint { center + p.rotated(by: rotation) }

    /// Top left, top right, bottom right, bottom left.
    var corners: [CGPoint] {
        Frame.cornerSigns.map { toCanvas(CGPoint(x: $0.x * size.width / 2, y: $0.y * size.height / 2)) }
    }
    static let cornerSigns = [CGPoint(x: -1, y: -1), CGPoint(x: 1, y: -1), CGPoint(x: 1, y: 1), CGPoint(x: -1, y: 1)]

    var bounds: CGRect {
        let c = corners, xs = c.map(\.x), ys = c.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    func contains(_ p: CGPoint, margin: CGFloat = 0) -> Bool {
        let q = toLocal(p)
        return abs(q.x) <= size.width / 2 + margin && abs(q.y) <= size.height / 2 + margin
    }

    /// Top, right, bottom, left.
    static let sideSigns = [CGPoint(x: 0, y: -1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0)]

    func sideMiddle(_ side: Int) -> CGPoint {
        let s = Frame.sideSigns[side]
        return toCanvas(CGPoint(x: s.x * size.width / 2, y: s.y * size.height / 2))
    }

    /// The box after dragging one side to `p`: it only gets longer or shorter in that direction.
    func resized(side: Int, to p: CGPoint, minSize: CGFloat) -> Frame {
        let s = Frame.sideSigns[side]
        let anchor = sideMiddle((side + 2) % 4)
        let v = (p - anchor).rotated(by: -rotation)
        var result = self
        if s.x != 0 { result.size.width = max(v.x * s.x, minSize) } else { result.size.height = max(v.y * s.y, minSize) }
        result.center = anchor + CGPoint(x: s.x * result.size.width / 2, y: s.y * result.size.height / 2).rotated(by: rotation)
        return result
    }

    /// The box after dragging one corner to `p`; the opposite corner stays put.
    func resized(corner: Int, to p: CGPoint, keepRatio: Bool, minSize: CGFloat) -> Frame {
        let sign = Frame.cornerSigns[corner]
        let anchor = corners[(corner + 2) % 4]
        let v = (p - anchor).rotated(by: -rotation)
        var w = v.x * sign.x, h = v.y * sign.y
        if keepRatio {
            let length2 = size.width * size.width + size.height * size.height
            guard length2 > 0 else { return self }
            let smallest = minSize / max(size.width, size.height)
            let factor = max((w * size.width + h * size.height) / length2, smallest)
            w = size.width * factor; h = size.height * factor
        } else {
            w = max(w, minSize); h = max(h, minSize)
        }
        var result = self
        result.size = CGSize(width: w, height: h)
        result.center = anchor + CGPoint(x: sign.x * w / 2, y: sign.y * h / 2).rotated(by: rotation)
        return result
    }
}

/// How a selection box changed. Everything inside follows along.
struct FrameChange {
    var from: Frame
    var to: Frame

    private var scale: (x: CGFloat, y: CGFloat) {
        let x = from.size.width > 1e-9 ? to.size.width / from.size.width : nil
        let y = from.size.height > 1e-9 ? to.size.height / from.size.height : nil
        return (x ?? y ?? 1, y ?? x ?? 1)
    }
    var averageScale: CGFloat { sqrt(abs(scale.x * scale.y)) }

    func map(_ p: CGPoint) -> CGPoint {
        let q = from.toLocal(p)
        return to.toCanvas(CGPoint(x: q.x * scale.x, y: q.y * scale.y))
    }

    func map(_ f: Frame) -> Frame {
        var result = f
        result.center = map(f.center)
        result.size = CGSize(width: f.size.width * scale.x, height: f.size.height * scale.y)
        result.rotation += to.rotation - from.rotation
        return result
    }
}

enum Geometry {
    // MARK: Shapes

    static func path(of shape: Shape) -> CGPath {
        let size = shape.frame.size
        let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        var place = CGAffineTransform(translationX: shape.frame.center.x, y: shape.frame.center.y).rotated(by: shape.frame.rotation)
        func polygon(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points, transform: place)
            path.closeSubpath()
            return path
        }
        switch shape.kind {
        case .rectangle: return CGPath(rect: rect, transform: &place)
        case .roundedRectangle:
            let radius = min(size.width, size.height) * 0.2
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &place)
        case .ellipse: return CGPath(ellipseIn: rect, transform: &place)
        case .triangle:
            return polygon([CGPoint(x: 0, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)])
        case .star:
            // Stretch the star so its tips touch the box.
            let raw: [CGPoint] = (0..<10).map { i in
                let angle = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5, radius: CGFloat = i % 2 == 0 ? 1 : 0.42
                return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            }
            let side = sin(2 * CGFloat.pi / 5), bottom = cos(CGFloat.pi / 5)
            return polygon(raw.map {
                CGPoint(x: $0.x / side * size.width / 2, y: rect.minY + ($0.y + 1) / (1 + bottom) * size.height)
            })
        }
    }

    /// Tip of an arrow: one side, the point, the other side. `retracing` starts at the point instead,
    /// so that it connects to the shaft.
    static func arrowHead(from a: CGPoint, to b: CGPoint, width: CGFloat, retracing: Bool = false) -> [CGPoint] {
        let length = a.distance(to: b)
        guard length > 0 else { return [b, b, b] }
        let back = (a - b) * (min(width * 3 + length * 0.04, width * 6, length * 0.6) / length)
        let head = [b + back.rotated(by: 0.55), b, b + back.rotated(by: -0.55)]
        return retracing ? [b] + head : head
    }

    static func arrow(from a: CGPoint, to b: CGPoint, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [a, b])
        path.addLines(between: arrowHead(from: a, to: b, width: width))
        return path
    }

    static func straightPath(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.count > 1 ? Array(points.dropFirst()) : [first] { path.addLine(to: p) }
        return path
    }

    /// Straight pieces for any closed path.
    static func flatten(_ path: CGPath) -> [CGPoint] {
        let box = path.boundingBoxOfPath
        var points: [CGPoint] = [], first = CGPoint.zero
        path.flattened(threshold: max(box.width, box.height) * 0.0005).applyWithBlock { e in
            switch e.pointee.type {
            case .moveToPoint: first = e.pointee.points[0]; points.append(first)
            case .addLineToPoint: points.append(e.pointee.points[0])
            case .closeSubpath: points.append(first)
            default: break
            }
        }
        return points
    }

    /// For Shift: the end point moved so the line runs in steps of 45°.
    static func snapped(_ p: CGPoint, from a: CGPoint) -> CGPoint {
        let d = p - a, step = CGFloat.pi / 4
        let angle = (atan2(d.y, d.x) / step).rounded() * step
        let along = d.x * cos(angle) + d.y * sin(angle)
        return a + CGPoint(x: cos(angle), y: sin(angle)) * along
    }

    // MARK: Curves

    /// Bézier control points for the curve piece p1→p2 (centripetal Catmull-Rom: passes through
    /// every point and never makes loops).
    private static func controls(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> (CGPoint, CGPoint) {
        let d1 = p0.distance(to: p1), d2 = p1.distance(to: p2), d3 = p2.distance(to: p3)
        let s1 = sqrt(d1), s2 = sqrt(d2), s3 = sqrt(d3)
        var c1 = p1, c2 = p2
        if d1 > 1e-9, d2 > 1e-9 {
            let k = 3 * s1 * (s1 + s2)
            c1 = (p2 * d1 - p0 * d2 + p1 * (2 * d1 + 3 * s1 * s2 + d2)) * (1 / k)
        }
        if d3 > 1e-9, d2 > 1e-9 {
            let k = 3 * s3 * (s3 + s2)
            c2 = (p1 * d3 - p3 * d2 + p2 * (2 * d3 + 3 * s3 * s2 + d2)) * (1 / k)
        }
        return (c1, c2)
    }

    static func smoothPath(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 { path.addLine(to: first); return path }   // a dot
        if points.count == 2 { path.addLine(to: points[1]); return path }
        for i in 0..<points.count - 1 {
            let (c1, c2) = controls(points[max(i - 1, 0)], points[i], points[i + 1], points[min(i + 2, points.count - 1)])
            path.addCurve(to: points[i + 1], control1: c1, control2: c2)
        }
        return path
    }

    /// The same curve as `smoothPath`, as a list of short straight pieces.
    static func flatten(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var out = [points[0]]
        for i in 0..<points.count - 1 {
            let a = points[i], b = points[i + 1]
            let (c1, c2) = controls(points[max(i - 1, 0)], a, b, points[min(i + 2, points.count - 1)])
            let bend = max((a - c1 * 2 + c2).length, (c1 - c2 * 2 + b).length)
            let steps = min(32, max(1, Int(sqrt(0.75 * bend / max(tolerance, 1e-9)).rounded(.up))))
            for s in 1...steps {
                if s == steps { out.append(b); break }
                let t = CGFloat(s) / CGFloat(steps), u = 1 - t
                out.append(a * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + b * (t * t * t))
            }
        }
        return out
    }

    // MARK: Cleaning up hand-drawn input

    /// Drops points that don't change the shape (Ramer-Douglas-Peucker), working in blocks so that
    /// gaps never get long enough to distort the curve.
    static func simplify(_ points: [CGPoint], tolerance: CGFloat, block: Int = 12) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        var stack: [(Int, Int)] = []
        for start in stride(from: 0, to: points.count - 1, by: block) {
            let end = min(start + block, points.count - 1)
            keep[start] = true; keep[end] = true
            stack.append((start, end))
        }
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            var worst = tolerance, index = -1
            for i in a + 1..<b {
                let d = distance(points[i], toSegment: points[a], points[b])
                if d > worst { worst = d; index = i }
            }
            if index > 0 { keep[index] = true; stack.append((a, index)); stack.append((index, b)) }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    // MARK: Distances

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = b - a
        let len2 = ab.x * ab.x + ab.y * ab.y
        guard len2 > 0 else { return p.distance(to: a) }
        let t = min(1, max(0, ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2))
        return p.distance(to: a + ab * t)
    }

    static func segmentsCross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    static func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        if segmentsCross(a, b, c, d) { return 0 }
        return min(distance(a, toSegment: c, d), distance(b, toSegment: c, d),
                   distance(c, toSegment: a, b), distance(d, toSegment: a, b))
    }

    /// Does a line come within `radius` of the segment a–b?
    static func touches(_ line: [CGPoint], _ a: CGPoint, _ b: CGPoint, radius: CGFloat) -> Bool {
        guard line.count > 1 else { return line.first.map { distance($0, toSegment: a, b) <= radius } ?? false }
        for i in 0..<line.count - 1 where segmentDistance(line[i], line[i + 1], a, b) <= radius { return true }
        return false
    }

    /// Removes the parts of `line` within `radius` of the segment a–b.
    /// Returns the remaining pieces, or nil if nothing was touched.
    static func cut(_ line: [CGPoint], _ a: CGPoint, _ b: CGPoint, radius: CGFloat) -> [[CGPoint]]? {
        guard touches(line, a, b, radius: radius) else { return nil }
        guard line.count > 1 else { return [] }
        func inside(_ p: CGPoint) -> Bool { distance(p, toSegment: a, b) <= radius }

        var didCut = inside(line[0])
        var pieces: [[CGPoint]] = []
        var current: [CGPoint] = inside(line[0]) ? [] : [line[0]]
        for i in 0..<line.count - 1 {
            let p = line[i], q = line[i + 1]
            // Long pieces are sampled finely enough that the eraser can't slip through.
            let near = segmentDistance(p, q, a, b) <= radius
            let steps = near ? max(1, min(400, Int((p.distance(to: q) / (radius * 0.25)).rounded(.up)))) : 1
            var from = p, fromInside = inside(p)
            for s in 1...steps {
                let to = s == steps ? q : p + (q - p) * (CGFloat(s) / CGFloat(steps))
                let toInside = inside(to)
                if fromInside != toInside {
                    didCut = true
                    var lo: CGFloat = 0, hi: CGFloat = 1   // find the exact edge of the eraser
                    for _ in 0..<12 {
                        let mid = (lo + hi) / 2
                        if inside(from + (to - from) * mid) == fromInside { lo = mid } else { hi = mid }
                    }
                    let edge = from + (to - from) * (fromInside ? hi : lo)
                    if fromInside { current = [edge] } else {
                        current.append(edge)
                        pieces.append(current)
                        current = []
                    }
                }
                if !toInside, s == steps { current.append(to) }
                from = to; fromInside = toInside
            }
        }
        guard didCut else { return nil }
        if !current.isEmpty { pieces.append(current) }
        return pieces.filter { $0.count > 1 }
    }
}
