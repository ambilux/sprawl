import AppKit

/// A color stored with the drawing. `ink` is special: black on a light canvas, white on a dark one.
struct InkColor: Hashable, Codable {
    var r, g, b, a: Double
    var isInk = false

    static let ink = InkColor(r: 0, g: 0, b: 0, a: 1, isInk: true)

    func cgColor(dark: Bool, alpha: Double = 1) -> CGColor {
        if isInk {
            let v = dark ? 0.95 : 0.08
            return CGColor(srgbRed: v, green: v, blue: v, alpha: alpha)
        }
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a * alpha)
    }

    /// Black or white, whichever is readable on this color.
    func readableInk(dark: Bool) -> CGColor {
        let light = isInk ? dark : 0.299 * r + 0.587 * g + 0.114 * b > 0.5
        return CGColor(srgbRed: light ? 0.1 : 1, green: light ? 0.1 : 1, blue: light ? 0.1 : 1, alpha: 1)
    }

    init(r: Double, g: Double, b: Double, a: Double = 1, isInk: Bool = false) {
        // In steps of 1/255 like in the files, so a saved color still equals the original.
        func step(_ v: Double) -> Double { (min(max(v, 0), 1) * 255).rounded() / 255 }
        self.r = step(r); self.g = step(g); self.b = step(b); self.a = step(a); self.isInk = isInk
    }

    // Saved as "ink" or "#RRGGBBAA".
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        if text == "ink" { self = .ink; return }
        guard text.count == 9, text.hasPrefix("#"), let v = UInt32(text.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad color \(text)")
        }
        self.init(r: Double(v >> 24 & 255) / 255, g: Double(v >> 16 & 255) / 255,
                  b: Double(v >> 8 & 255) / 255, a: Double(v & 255) / 255)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if isInk { try container.encode("ink"); return }
        let parts = [r, g, b, a].map { Int(($0 * 255).rounded()) }
        try container.encode(String(format: "#%02X%02X%02X%02X", parts[0], parts[1], parts[2], parts[3]))
    }
}

/// A freehand line: the points it passes through, in canvas coordinates.
struct Stroke: Codable {
    enum Kind: String, Codable { case pen, marker, highlighter }

    var kind: Kind = .pen
    var points: [CGPoint]
    var width: CGFloat
    var color: InkColor
    /// Straight pieces with sharp corners, for what is left of a partly erased shape.
    var isStraight = false

    var opacity: Double { kind == .highlighter ? 0.35 : 1 }

    init(kind: Kind = .pen, points: [CGPoint], width: CGFloat, color: InkColor, isStraight: Bool = false) {
        self.kind = kind; self.points = points; self.width = width; self.color = color; self.isStraight = isStraight
    }

    private enum Keys: String, CodingKey { case kind, points, width, color, isStraight }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        width = try c.decode(CGFloat.self, forKey: .width)
        color = try c.decode(InkColor.self, forKey: .color)
        isStraight = try c.decodeIfPresent(Bool.self, forKey: .isStraight) ?? false
        let flat = try c.decode([Double].self, forKey: .points)
        guard flat.count >= 2, flat.count % 2 == 0 else {
            throw DecodingError.dataCorruptedError(forKey: .points, in: c, debugDescription: "Bad point list")
        }
        points = stride(from: 0, to: flat.count, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(width, forKey: .width)
        try c.encode(color, forKey: .color)
        if isStraight { try c.encode(true, forKey: .isStraight) }
        // x, y, x, y … rounded relative to the line width, to keep files small but exact enough at any zoom.
        let digits = max(2, 3 - Int(log10(max(width, 1e-6)).rounded(.down)))
        let f = pow(10, Double(digits))
        try c.encode(points.flatMap { [($0.x * f).rounded() / f, ($0.y * f).rounded() / f] }, forKey: .points)
    }
}

/// A straight line or an arrow.
struct Line: Codable {
    var start: CGPoint
    var end: CGPoint
    var width: CGFloat
    var color: InkColor
    var isArrow: Bool
}

/// A shape inside a (possibly rotated) box. No `border` or no `fill` means that part is not drawn.
struct Shape: Codable {
    enum Kind: String, Codable, CaseIterable { case rectangle, roundedRectangle, ellipse, triangle, star }

    var kind: Kind
    var frame: Frame
    var width: CGFloat
    var border: InkColor?
    var fill: InkColor?
}

struct TextBox: Codable {
    var text: String
    var fontSize: CGFloat
    var color: InkColor
    /// The size always matches the text, see `TextLayout`. Sticky notes keep their width and only grow in height.
    var frame: Frame
    /// The paper color of a sticky note; nil for plain text. Notes pick a readable text color by themselves.
    var note: InkColor?

    static let notePadding: CGFloat = 0.7       // times the text size
    private var textWidth: CGFloat { max(frame.size.width - 2 * TextBox.notePadding * fontSize, fontSize) }
    var noteTextSize: CGSize { CGSize(width: textWidth, height: TextLayout.height(of: text, fontSize: fontSize, width: textWidth)) }

    func textColor(dark: Bool) -> CGColor { note?.readableInk(dark: dark) ?? color.cgColor(dark: dark) }

    /// Changes the text or its size while the top-left corner stays where it is.
    func with(text: String? = nil, fontSize: CGFloat? = nil) -> TextBox {
        var copy = self
        copy.text = text ?? self.text
        copy.fontSize = fontSize ?? self.fontSize
        let corner = frame.corners[0]
        if note == nil {
            copy.frame.size = TextLayout.size(of: copy.text, fontSize: copy.fontSize)
        } else {
            copy.frame.size.height = max(frame.size.height, copy.noteTextSize.height + 2 * TextBox.notePadding * copy.fontSize)
        }
        copy.frame.center = corner
        copy.frame.center = copy.frame.toCanvas(CGPoint(x: copy.frame.size.width / 2, y: copy.frame.size.height / 2))
        return copy
    }

    init(text: String, fontSize: CGFloat, color: InkColor, topLeft: CGPoint) {
        self.text = text; self.fontSize = fontSize; self.color = color
        frame = Frame(CGRect(origin: topLeft, size: TextLayout.size(of: text, fontSize: fontSize)))
    }

    /// An empty sticky note.
    init(note: InkColor, fontSize: CGFloat, center: CGPoint, side: CGFloat) {
        text = ""; color = .ink
        self.note = note; self.fontSize = fontSize
        frame = Frame(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
    }
}

/// A region colored by the paint bucket. Loops inside other loops are holes.
struct Area: Codable {
    var loops: [[CGPoint]]
    var color: InkColor
    /// Size of one pixel when it was filled. The area reaches half of that further, so no gaps show next to thin lines.
    var grain: CGFloat

    init(loops: [[CGPoint]], color: InkColor, grain: CGFloat) { self.loops = loops; self.color = color; self.grain = grain }

    private enum Keys: String, CodingKey { case loops, color, grain }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        color = try c.decode(InkColor.self, forKey: .color)
        grain = try c.decode(CGFloat.self, forKey: .grain)
        loops = try c.decode([[Double]].self, forKey: .loops).map { flat in
            guard flat.count >= 6, flat.count % 2 == 0 else {
                throw DecodingError.dataCorruptedError(forKey: .loops, in: c, debugDescription: "Bad point list")
            }
            return stride(from: 0, to: flat.count, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(color, forKey: .color)
        try c.encode(grain, forKey: .grain)
        let f = pow(10, Double(max(1, 2 - Int(log10(max(grain, 1e-6)).rounded(.down)))))
        try c.encode(loops.map { $0.flatMap { [($0.x * f).rounded() / f, ($0.y * f).rounded() / f] } }, forKey: .loops)
    }

    var path: CGPath {
        let path = CGMutablePath()
        for loop in loops { path.addLines(between: loop); path.closeSubpath() }
        return path
    }
}

/// Text drawn with Core Text, which is safe on background threads.
enum TextLayout {
    static func lineHeight(_ fontSize: CGFloat) -> CGFloat { fontSize * 1.25 }

    /// With a `width`, long lines wrap.
    private static func lines(_ text: String, fontSize: CGFloat, color: CGColor?, width: CGFloat? = nil) -> [CTLine] {
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize)]
        if let color { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color }
        return text.components(separatedBy: "\n").flatMap { paragraph -> [CTLine] in
            let string = NSAttributedString(string: paragraph, attributes: attributes)
            guard let width, string.length > 0 else { return [CTLineCreateWithAttributedString(string)] }
            let setter = CTTypesetterCreateWithAttributedString(string)
            var out: [CTLine] = [], start = 0
            while start < string.length {
                let count = max(CTTypesetterSuggestLineBreak(setter, start, width), 1)
                out.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            }
            return out
        }
    }

    static func height(of text: String, fontSize: CGFloat, width: CGFloat) -> CGFloat {
        CGFloat(lines(text, fontSize: fontSize, color: nil, width: width).count) * lineHeight(fontSize)
    }

    static func size(of text: String, fontSize: CGFloat) -> CGSize {
        let all = lines(text, fontSize: fontSize, color: nil)
        let width = all.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        return CGSize(width: max(width, fontSize * 0.3), height: CGFloat(all.count) * lineHeight(fontSize))
    }

    /// Draws with the top-left corner at the current origin; y points down.
    static func draw(_ text: String, fontSize: CGFloat, color: CGColor, width: CGFloat? = nil, in ctx: CGContext) {
        let descent = abs(NSFont.systemFont(ofSize: fontSize).descender)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (i, line) in lines(text, fontSize: fontSize, color: color, width: width).enumerated() {
            ctx.textPosition = CGPoint(x: 0, y: CGFloat(i + 1) * lineHeight(fontSize) - descent)
            CTLineDraw(line, ctx)
        }
    }
}

/// One object on the canvas.
struct Item: Codable {
    enum Content {
        case stroke(Stroke)
        case line(Line)
        case shape(Shape)
        case text(TextBox)
        case picture(Picture)
        case area(Area)
    }

    var id = UUID()
    var content: Content

    init(id: UUID = UUID(), _ content: Content) {
        self.id = id; self.content = content
    }

    private enum Keys: String, CodingKey { case id, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(UUID.self, forKey: .id)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "stroke": content = .stroke(try Stroke(from: decoder))
        case "line": content = .line(try Line(from: decoder))
        case "shape": content = .shape(try Shape(from: decoder))
        case "text": content = .text(try TextBox(from: decoder))
        case "picture": content = .picture(try Picture(from: decoder))
        case "area": content = .area(try Area(from: decoder))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown type \(type)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        switch content {
        case .stroke(let stroke): try c.encode("stroke", forKey: .type); try stroke.encode(to: encoder)
        case .line(let line): try c.encode("line", forKey: .type); try line.encode(to: encoder)
        case .shape(let shape): try c.encode("shape", forKey: .type); try shape.encode(to: encoder)
        case .text(let text): try c.encode("text", forKey: .type); try text.encode(to: encoder)
        case .picture(let picture): try c.encode("picture", forKey: .type); try picture.encode(to: encoder)
        case .area(let area): try c.encode("area", forKey: .type); try area.encode(to: encoder)
        }
    }

    // MARK: Moving, resizing, rotating

    /// Follows a selection box that was moved, resized or rotated.
    func following(_ change: FrameChange) -> Item {
        var copy = self
        switch content {
        case .stroke(var stroke):
            stroke.points = stroke.points.map(change.map)
            stroke.width *= change.averageScale
            copy.content = .stroke(stroke)
        case .line(var line):
            line.start = change.map(line.start)
            line.end = change.map(line.end)
            line.width *= change.averageScale
            copy.content = .line(line)
        case .shape(var shape):
            // Resizing a single shape keeps its border, resizing a group scales everything.
            if shape.frame != change.from { shape.width *= change.averageScale }
            shape.frame = change.map(shape.frame)
            copy.content = .shape(shape)
        case .text(var text):
            text.fontSize = max(text.fontSize * change.averageScale, 1e-3)
            text.frame = change.map(text.frame)
            if text.note == nil { text.frame.size = TextLayout.size(of: text.text, fontSize: text.fontSize) } else { text = text.with() }
            copy.content = .text(text)
        case .picture(var picture):
            picture.frame = change.map(picture.frame)
            copy.content = .picture(picture)
        case .area(var area):
            area.loops = area.loops.map { $0.map(change.map) }
            area.grain *= change.averageScale
            copy.content = .area(area)
        }
        return copy
    }

    // MARK: Style

    enum StyleChange {
        case color(InkColor?)
        case fill(InkColor?)
        case width(CGFloat)
        case fontSize(CGFloat)
    }

    /// Returns nil if the change does not apply to this kind of object.
    func restyled(_ change: StyleChange) -> Item? {
        var copy = self
        switch (content, change) {
        case (.stroke(var s), .color(let color?)): s.color = color; copy.content = .stroke(s)
        case (.stroke(var s), .width(let width)): s.width = width; copy.content = .stroke(s)
        case (.line(var l), .color(let color?)): l.color = color; copy.content = .line(l)
        case (.line(var l), .width(let width)): l.width = width; copy.content = .line(l)
        case (.shape(var s), .color(let color)): s.border = color; copy.content = .shape(s)
        case (.shape(var s), .fill(let fill)): s.fill = fill; copy.content = .shape(s)
        case (.shape(var s), .width(let width)): s.width = width; copy.content = .shape(s)
        case (.text(var t), .color(let color?)):
            if t.note == nil { t.color = color } else { t.note = color }
            copy.content = .text(t)
        case (.area(var a), .color(let color?)), (.area(var a), .fill(let color?)): a.color = color; copy.content = .area(a)
        case (.text(let t), .fontSize(let size)): copy.content = .text(t.with(fontSize: size))
        default: return nil
        }
        return copy
    }
}

/// An item plus everything needed to draw and hit-test it quickly. Never changes after creation,
/// so background threads can read it safely.
final class Node: @unchecked Sendable {
    let item: Item
    /// Area the item covers, including its line width.
    let bounds: CGRect
    let path: CGPath
    /// The outline as short straight pieces, for hit-testing and erasing.
    let outline: [CGPoint]
    /// The box shown when this is the only selected object.
    let frame: Frame

    var id: UUID { item.id }

    init(_ item: Item) {
        self.item = item
        var reach: CGFloat = 0.01
        switch item.content {
        case .stroke(let stroke):
            path = stroke.isStraight ? Geometry.straightPath(through: stroke.points) : Geometry.smoothPath(through: stroke.points)
            outline = stroke.isStraight ? stroke.points : Geometry.flatten(stroke.points, tolerance: stroke.width * 0.03)
            frame = Frame(path.boundingBoxOfPath)
            reach += stroke.width / 2
        case .line(let line):
            path = line.isArrow ? Geometry.arrow(from: line.start, to: line.end, width: line.width)
                                : Geometry.smoothPath(through: [line.start, line.end])
            outline = line.isArrow ? [line.start] + Geometry.arrowHead(from: line.start, to: line.end, width: line.width, retracing: true)
                                   : [line.start, line.end]
            frame = Frame(CGRect(from: line.start, to: line.end))
            reach += line.width / 2
        case .shape(let shape):
            path = Geometry.path(of: shape)
            outline = Geometry.flatten(path)
            frame = shape.frame
            reach += shape.width / 2
        case .picture(let picture):
            outline = picture.frame.corners + [picture.frame.corners[0]]
            path = Geometry.straightPath(through: outline)
            frame = picture.frame
        case .area(let area):
            path = area.path
            outline = area.loops.max { $0.count < $1.count }.map { $0 + [$0[0]] } ?? []
            frame = Frame(path.boundingBoxOfPath)
            reach += area.grain
        case .text(let text):
            path = CGPath(rect: .zero, transform: nil)
            outline = text.frame.corners + [text.frame.corners[0]]
            frame = text.frame
            bounds = text.frame.bounds.insetBy(dx: -text.fontSize * 0.3, dy: -text.fontSize * 0.3)  // some letters stick out
            return
        }
        bounds = path.boundingBoxOfPath.insetBy(dx: -reach, dy: -reach)
    }

    /// `minWidth` keeps lines visible when zoomed far out.
    /// `pixels`: pixels per canvas point. Strokes are drawn just as finely as that resolution shows.
    /// `fullImages` keeps every pixel of pictures, for PDF files.
    func draw(in ctx: CGContext, dark: Bool, minWidth: CGFloat, pixels: CGFloat, fullImages: Bool = false) {
        func strokePath(_ width: CGFloat, _ color: CGColor, join: CGLineJoin = .round) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(max(width, minWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(join)
            ctx.addPath(path)
            ctx.strokePath()
        }
        switch item.content {
        case .stroke(let stroke):
            drawInPieces(stroke, color: stroke.color.cgColor(dark: dark, alpha: stroke.opacity), width: max(stroke.width, minWidth),
                         pixels: pixels, in: ctx)
        case .line(let line):
            strokePath(line.width, line.color.cgColor(dark: dark))
        case .shape(let shape):
            if let fill = shape.fill {
                ctx.setFillColor(fill.cgColor(dark: dark))
                ctx.addPath(path)
                ctx.fillPath()
            }
            if let border = shape.border {
                strokePath(shape.width, border.cgColor(dark: dark), join: shape.kind == .rectangle ? .miter : .round)
            }
        case .text(let text):
            ctx.saveGState()
            ctx.translateBy(x: text.frame.center.x, y: text.frame.center.y)
            ctx.rotate(by: text.frame.rotation)
            ctx.translateBy(x: -text.frame.size.width / 2, y: -text.frame.size.height / 2)
            if let note = text.note {
                let paper = CGRect(origin: .zero, size: text.frame.size), unit = text.fontSize * 0.06
                for i in 1...3 {        // a soft shadow
                    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.07))
                    ctx.fill(paper.offsetBy(dx: 0, dy: unit).insetBy(dx: -unit * CGFloat(i - 1), dy: -unit * CGFloat(i - 1)))
                }
                ctx.setFillColor(note.cgColor(dark: dark))
                ctx.fill(paper)
                let padding = TextBox.notePadding * text.fontSize
                ctx.translateBy(x: padding, y: padding)
            }
            TextLayout.draw(text.text, fontSize: text.fontSize, color: text.textColor(dark: dark),
                            width: text.note == nil ? nil : text.noteTextSize.width, in: ctx)
            ctx.restoreGState()
        case .picture(let picture):
            picture.draw(in: ctx, fullSize: fullImages)
        case .area(let area):
            let color = area.color.cgColor(dark: dark)
            ctx.setFillColor(color)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
            if area.color.isInk || area.color.a == 1 {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(area.grain)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
            }
        }
    }

    /// A long stroke that crosses itself many times (a filled-in scribble) is very slow to draw in one go:
    /// every bit of it gets checked against every other bit. Short pieces drawn one after another look the same
    /// and are many times faster. The curve becomes straight pieces that are off by at most a quarter pixel.
    /// This also avoids the thin spikes Core Graphics draws where a curved stroke turns back sharply.
    private func drawInPieces(_ stroke: Stroke, color: CGColor, width: CGFloat, pixels: CGFloat, in ctx: CGContext) {
        var points = stroke.isStraight ? stroke.points : Geometry.flatten(stroke.points, tolerance: 0.25 / pixels)
        guard let first = points.first else { return }
        if points.count == 1 { points.append(first) }      // a dot
        ctx.saveGState()
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let seeThrough = color.alpha < 1
        if seeThrough {
            // Drawn solid, then made see-through as a whole, so the pieces don't get darker where they overlap.
            ctx.clip(to: bounds.insetBy(dx: -width, dy: -width))
            ctx.setAlpha(color.alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        ctx.setStrokeColor(color.copy(alpha: 1) ?? color)
        var start = 0
        while start < points.count - 1 {
            let end = min(start + 16, points.count - 1)
            ctx.addLines(between: Array(points[start...end]))
            ctx.strokePath()
            start = end
        }
        if seeThrough { ctx.endTransparencyLayer() }
        ctx.restoreGState()
    }

    // MARK: Hit-testing

    func isHit(by p: CGPoint, tolerance: CGFloat) -> Bool {
        guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return false }
        func near(_ width: CGFloat) -> Bool { Geometry.touches(outline, p, p, radius: width / 2 + tolerance) }
        switch item.content {
        case .stroke(let stroke): return near(stroke.width)
        case .line(let line): return near(line.width)
        case .shape(let shape): return near(shape.width) || (shape.fill != nil && path.contains(p))
        case .text(let text): return text.frame.contains(p, margin: tolerance)
        case .picture(let picture): return picture.frame.contains(p, margin: tolerance)
        case .area: return path.contains(p, using: .evenOdd)
        }
    }

    func touches(_ rect: CGRect) -> Bool {
        guard bounds.intersects(rect) else { return false }
        if rect.contains(bounds) || outline.contains(where: rect.contains) { return true }
        let c = Frame(rect).corners
        for (a, b) in zip(outline, outline.dropFirst()) {
            for i in 0..<4 where Geometry.segmentsCross(a, b, c[i], c[(i + 1) % 4]) { return true }
        }
        return false
    }
}
