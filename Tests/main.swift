import AppKit

// Simple checks without XCTest (which needs Xcode).
setenv("SPRAWL_NO_NETWORK", "1", 1)     // nothing here goes online, not even the update check
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok    \(what)" : "  FAIL  \(what)")
    if !ok { failures += 1 }
}
func line(_ points: [CGPoint], width: CGFloat = 4) -> Node {
    Node(Item(.stroke(Stroke(points: points, width: width, color: .ink))))
}
func points(_ node: Node) -> [CGPoint] {
    if case .stroke(let s) = node.item.content { return s.points }
    return []
}

// Every test run starts with default settings (these belong to the test program, not to the app).
["style", "grid", "paper", "smoothsLines"].forEach(UserDefaults.standard.removeObject)
UserDefaults.standard.set("off", forKey: "globalShortcut")     // never take keys away from the real app

print("Undo")
do {
    let doc = Document()
    let a = line([.zero, CGPoint(x: 100, y: 0)]), b = line([CGPoint(x: 0, y: 50), CGPoint(x: 100, y: 50)])
    let c = line([CGPoint(x: 0, y: 99), CGPoint(x: 100, y: 99)])
    doc.append([a]); doc.append([b]); doc.append([c])
    doc.replace([0: [], 1: [a, c], 2: [b]])
    check(doc.nodes.map(\.id) == [a.id, c.id, b.id], "replace keeps the order")
    doc.undo()
    check(doc.nodes.map(\.id) == [a.id, b.id, c.id], "undo restores the order")
    doc.redo()
    check(doc.nodes.map(\.id) == [a.id, c.id, b.id], "redo applies again")
    doc.undo(); doc.undo(); doc.undo(); doc.undo(); doc.undo()
    check(doc.nodes.isEmpty && !doc.canUndo, "undo back to empty")
    doc.redo(); doc.redo(); doc.redo()
    check(doc.nodes.count == 3, "redo everything")
}
do {
    // Random edits, then all the way back and forward again.
    let doc = Document()
    var history: [[UUID]] = [[]]
    for _ in 0..<300 {
        if doc.nodes.isEmpty || Bool.random() {
            doc.append((0..<Int.random(in: 1...3)).map { _ in line([.zero, CGPoint(x: 1, y: 1)]) })
        } else {
            var changes: [Int: [Node]] = [:]
            for i in doc.nodes.indices where Int.random(in: 0..<4) == 0 {
                changes[i] = (0..<Int.random(in: 0...2)).map { _ in line([.zero, CGPoint(x: 1, y: 1)]) }
            }
            if changes.isEmpty { continue }
            doc.replace(changes)
        }
        history.append(doc.nodes.map(\.id))
    }
    var same = true
    for state in history.dropLast().reversed() { doc.undo(); same = same && doc.nodes.map(\.id) == state }
    for state in history.dropFirst() { doc.redo(); same = same && doc.nodes.map(\.id) == state }
    check(same, "300 random edits undo and redo exactly")
}

print("Eraser")
do {
    let doc = Document(items: [line([.zero, CGPoint(x: 100, y: 0)]).item])
    doc.beginGroup()
    doc.erase(from: CGPoint(x: 50, y: -20), to: CGPoint(x: 50, y: 20), radius: 5, wholeObjects: false)
    doc.endGroup()
    check(doc.nodes.count == 2, "cuts a line in two")
    let left = points(doc.nodes[0]).last!, right = points(doc.nodes[1]).first!
    check(abs(left.x - 43) < 0.2 && abs(right.x - 57) < 0.2, "cut ends exactly at the eraser (\(left.x), \(right.x))")
    doc.undo()
    check(doc.nodes.count == 1, "one undo brings the line back")
    doc.erase(from: CGPoint(x: 50, y: 30), to: CGPoint(x: 60, y: 30), radius: 5, wholeObjects: false)
    check(doc.nodes.count == 1 && doc.canRedo, "missing the line changes nothing")
    doc.erase(from: CGPoint(x: 0, y: 4), to: CGPoint(x: 0, y: 4), radius: 5, wholeObjects: true)
    check(doc.nodes.isEmpty, "whole-stroke mode removes the line")
    let dot = Document(items: [line([CGPoint(x: 5, y: 5)]).item])
    dot.erase(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5), radius: 5, wholeObjects: false)
    check(dot.nodes.isEmpty, "a dot can be erased")
}
do {
    let circle = (0...60).map { CGPoint(x: cos(Double($0) / 60 * 2 * .pi) * 100, y: sin(Double($0) / 60 * 2 * .pi) * 100) }
    let node = line(circle)
    let worst = node.outline.map { abs($0.length - 100) }.max()!
    check(worst < 0.2, "curves stay on a circle (max error \(worst))")
    let doc = Document(items: [node.item])
    for i in 0..<40 { doc.erase(from: CGPoint(x: -150, y: -60 + i), to: CGPoint(x: -60, y: -60 + i), radius: 3, wholeObjects: false) }
    let after = doc.nodes.flatMap(\.outline).map { abs($0.length - 100) }.max()!
    check(after < 0.4, "repeated erasing does not bend what is left (max error \(after))")
}

print("Simplifying")
do {
    let straight = (0..<200).map { CGPoint(x: Double($0), y: 0) }
    let fewer = Geometry.simplify(straight, tolerance: 0.06)
    check(fewer.first == straight.first && fewer.last == straight.last && fewer.count < straight.count / 5, "a straight line needs few points (\(fewer.count))")
}

print("Shapes and text")
do {
    let box = Shape(kind: .star, frame: Frame(CGRect(x: 10, y: 20, width: 80, height: 60)), width: 2, border: .ink, fill: nil)
    for kind in Shape.Kind.allCases {
        var shape = box; shape.kind = kind
        let b = Geometry.path(of: shape).boundingBoxOfPath
        check(abs(b.minX - 10) < 0.01 && abs(b.maxX - 90) < 0.01 && abs(b.minY - 20) < 0.01 && abs(b.maxY - 80) < 0.01, "\(kind.rawValue) fills its box")
    }
    var f = box.frame; f.rotation = 0.7
    let r = f.resized(corner: 2, to: f.corners[2] + CGPoint(x: 13, y: 5), keepRatio: false, minSize: 1)
    check(r.corners[0].distance(to: f.corners[0]) < 1e-6 && r.corners[2].distance(to: f.corners[2] + CGPoint(x: 13, y: 5)) < 1e-6, "resizing a rotated box keeps the opposite corner")
    let k = f.resized(corner: 1, to: f.corners[1] + CGPoint(x: 30, y: 5), keepRatio: true, minSize: 1)
    check(abs(k.size.width / k.size.height - 80 / 60) < 1e-9, "resizing can keep the ratio")
    let change = FrameChange(from: f, to: k)
    check(zip(f.corners, k.corners).allSatisfy { change.map($0.0).distance(to: $0.1) < 1e-6 }, "contents follow the box")
    let rect = Document(items: [Item(.shape(Shape(kind: .rectangle, frame: Frame(CGRect(x: 0, y: 0, width: 100, height: 100)), width: 2, border: .ink, fill: nil)))])
    rect.erase(from: CGPoint(x: 50, y: -10), to: CGPoint(x: 50, y: 10), radius: 5, wholeObjects: false)
    let corners = [CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)]
    let rest = rect.nodes.flatMap(\.outline)
    check(!rect.nodes.isEmpty && corners.allSatisfy { c in rest.contains { $0.distance(to: c) < 0.01 } }, "a partly erased rectangle keeps sharp corners")
    let text = TextBox(text: "Hello\nWorld!", fontSize: 20, color: .ink, topLeft: CGPoint(x: 5, y: 5))
    check(text.with(text: "Much longer text than before").frame.corners[0].distance(to: CGPoint(x: 5, y: 5)) < 1e-6 && text.frame.size.height == 50, "text grows from its top-left corner")
    let items: [Item] = [Item(.shape(box)), Item(.text(text)), Item(.line(Line(start: .zero, end: CGPoint(x: 9, y: 9), width: 2, color: .ink, isArrow: true)))]
    let back = try JSONDecoder().decode([Item].self, from: JSONEncoder().encode(items))
    check(back.map(\.id) == items.map(\.id) && Node(back[1]).bounds == Node(items[1]).bounds, "shapes, text and arrows can be saved and loaded")
    let doc = Document(items: items), ids = items.map(\.id)
    doc.reorder([ids[0]], toFront: true)
    check(doc.nodes.map(\.id) == [ids[1], ids[2], ids[0]], "bring to front")
    doc.undo()
    check(doc.nodes.map(\.id) == ids, "undo bring to front")
    for w in 1...5 { doc.update([ids[0]], merging: "width") { $0.restyled(.width(CGFloat(w))) } }
    doc.undo()
    if case .shape(let s) = doc.nodes[0].item.content { check(s.width == 2, "a slider drag is one undo step") }
    let png = NSBitmapImageRep(data: Exporter(doc.nodes)!.png(dark: false)!)!
    check(png.pixelsWide >= 1000 && Exporter(doc.nodes)!.pdf(dark: false)!.prefix(4) == Data("%PDF".utf8), "PNG (\(png.pixelsWide) px) and PDF export")
}
do {
    let names = Tool.allCases.map(\.symbol) + Stroke.Kind.allCases.map(\.symbol) + ShapeChoice.allCases.map(\.symbol)
        + ["square.3.layers.3d.top.filled", "square.3.layers.3d.bottom.filled", "plus.square.on.square", "trash", "circle.slash",
           "squareshape.split.3x3", "arrow.counterclockwise", "doc.on.clipboard", "square.and.arrow.down", "square.grid.2x2", "plus.rectangle", "ellipsis.circle.fill"]
    let missing = names.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
    check(missing.isEmpty, "all toolbar symbols exist \(missing)")
}

/// A picture made of four colored quarters: red, green / blue, white.
func testImage(_ w: Int, _ h: Int, type: NSBitmapImageRep.FileType = .png) -> Data {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(0, 0, 1), (1, 1, 1), (1, 0, 0), (0, 1, 0)]    // y points up here
    for (i, c) in colors.enumerated() {
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fill(CGRect(x: i % 2 * w / 2, y: i / 2 * h / 2, width: w / 2, height: h / 2))
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: type, properties: [:])!
}

print("Pictures")
do {
    let library = ImageLibrary.shared
    let asset = library.add(testImage(400, 200))!
    check(asset.pixelSize == CGSize(width: 400, height: 200) && library.add(testImage(400, 200)) === asset, "the same image is kept once")
    check(library.add(testImage(40, 20, type: .tiff))?.name.hasSuffix(".png") == true, "TIFF becomes PNG")
    check(library.add(testImage(40, 20, type: .jpeg))?.name.hasSuffix(".jpeg") == true, "JPEG stays JPEG")
    check(library.add(Data("no image".utf8)) == nil, "other data is refused")
    let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' width='60' height='30'><rect width='60' height='30' fill='red'/></svg>".utf8)
    check(library.add(svg)?.pixelSize == CGSize(width: 120, height: 60), "SVG becomes pixels")
    check(asset.image(width: 90)!.width == 100 && asset.image(width: .infinity)!.width == 400, "smaller versions for drawing")
    check(!ImageLibrary.isValid("../../secret.png") && ImageLibrary.isValid(asset.name), "file names can't leave the folder")

    let picture = Item(.picture(Picture(file: asset.name, frame: Frame(CGRect(x: 0, y: 0, width: 200, height: 100)))))
    let root = FileManager.default.temporaryDirectory.appending(path: "sprawl-images-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    var board = BoardFile(items: [picture])
    store.save(board); store.flush()
    let file = store.folder(board.id).appending(path: "Images/" + asset.name)
    check((try? Data(contentsOf: file)) == asset.data, "saved as a file next to the board")
    let json = try Data(contentsOf: store.folder(board.id).appending(path: "board.json"))
    let reloaded = try store.load(board.id)
    check(json.count < 1000 && reloaded.imageNames == [asset.name], "the board only mentions its name")
    board.items = []
    store.save(board); store.flush()
    check(FileManager.default.fileExists(atPath: file.path), "deleting keeps the file for undo")
    store.removeUnusedImages(of: try store.load(board.id)); store.flush()
    check(!FileManager.default.fileExists(atPath: file.path), "the next start cleans up")

    let doc = Document(items: [picture, line([CGPoint(x: -50, y: 50), CGPoint(x: 250, y: 50)]).item])
    doc.erase(from: CGPoint(x: 100, y: 50), to: CGPoint(x: 100, y: 50), radius: 5, wholeObjects: true)
    check(doc.nodes.count == 1 && doc.nodes[0].id == picture.id, "the eraser only removes what is drawn on a picture")

    let clipboard = NSPasteboard(name: .init("sprawl-test-\(UUID().uuidString)"))      // not the user's clipboard
    defer { clipboard.releaseGlobally() }
    clipboard.clearContents(); clipboard.setData(testImage(400, 200), forType: .png)
    check(CanvasView.images(on: clipboard).first === asset, "image data on the clipboard")
    let onDisk = root.appending(path: "photo.png")
    try asset.data.write(to: onDisk)
    clipboard.clearContents(); clipboard.writeObjects([onDisk as NSURL])
    check(CanvasView.images(on: clipboard).first === asset, "image file on the clipboard")
    clipboard.clearContents(); clipboard.setString("Hi", forType: .string)
    check(CanvasView.images(on: clipboard).isEmpty, "text is not an image")
}

print("Sticky notes")
do {
    var note = TextBox(note: Style.notePalette[0].color, fontSize: 18, center: .zero, side: 180)
    note = note.with(text: "Short")
    check(note.frame.size == CGSize(width: 180, height: 180), "a short text leaves the note alone")
    let long = note.with(text: String(repeating: "many words ", count: 40))
    check(long.frame.size.width == 180 && long.frame.size.height > 300 && long.frame.corners[0].distance(to: note.frame.corners[0]) < 1e-6, "a long text makes it taller")
    let item = Item(.text(long))
    let back = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
    if case .text(let t) = back.content { check(t.note == long.note && t.frame == long.frame, "notes can be saved and loaded") }
    if case .text(let t)? = item.restyled(.color(Style.notePalette[2].color))?.content { check(t.note == Style.notePalette[2].color, "the color changes the paper") }
}

print("Paint bucket")
do {
    let view = CGRect(x: 0, y: 0, width: 1400, height: 900), red = Style.palette[2].color
    func arc(_ x: Double, _ y: Double, _ r: Double, from: Double = 0, to: Double = 2 * .pi, width: CGFloat = 3) -> Node {
        line((0...90).map { let a = from + (to - from) * Double($0) / 90; return CGPoint(x: x + cos(a) * r, y: y + sin(a) * r) }, width: width)
    }
    func fill(_ x: Double, _ y: Double, _ nodes: [Node], scale: CGFloat = 1, view v: CGRect? = nil) -> Filler.Result {
        Filler.fill(at: CGPoint(x: x, y: y), color: red, nodes: nodes, view: v ?? view, scale: scale)
    }
    func box(_ rect: CGRect, fill: InkColor? = nil, kind: Shape.Kind = .rectangle) -> Node {
        Node(Item(.shape(Shape(kind: kind, frame: Frame(rect), width: 3, border: .ink, fill: fill))))
    }
    func size(_ area: Area) -> Double { abs(area.loops.reduce(0) { $0 + Filler.signedSize($1) }) }

    if case .add(let a, 0) = fill(500, 400, [arc(500, 400, 100)]) {
        check(abs(size(a) / (.pi * 100 * 100) - 1) < 0.02 && a.loops.count == 1, "fills a drawn circle (\(a.loops[0].count) points)")
    } else { check(false, "fills a drawn circle") }
    if case .add(let a, 0) = fill(500, 400, [arc(500, 400, 100, from: 0.06)]) {
        check(abs(size(a) / (.pi * 100 * 100) - 1) < 0.03, "bridges a small gap")
    } else { check(false, "bridges a small gap") }
    if case .open = fill(500, 400, [arc(500, 400, 100, from: 0.6)]) { check(true, "a wide gap stays open") } else { check(false, "a wide gap stays open") }
    if case .open = fill(10, 10, [arc(500, 400, 100)]) { check(true, "empty paper is not filled") } else { check(false, "empty paper is not filled") }
    if case .open = fill(10, 10, []) { check(true, "an empty board is not filled") } else { check(false, "an empty board is not filled") }
    if case .recolor(_, .color) = fill(600, 400, [arc(500, 400, 100)]) { check(true, "a click on a line colors it") } else { check(false, "a click on a line colors it") }
    if case .add(let a, 0) = fill(500, 400, [arc(500, 400, 100), arc(540, 400, 20)]) { check(a.loops.count == 2, "a ring has a hole") } else { check(false, "a ring has a hole") }

    let rect = box(CGRect(x: 300, y: 300, width: 200, height: 100))
    if case .recolor(let n, .fill) = fill(400, 350, [rect]) { check(n === rect, "a shape gets a fill color") } else { check(false, "a shape gets a fill color") }
    for kind in Shape.Kind.allCases {
        let shape = box(CGRect(x: 300, y: 300, width: 60, height: 60), kind: kind)
        if case .recolor(_, .fill) = fill(330, 335, [shape]) { check(true, "also a small \(kind.rawValue)") } else { check(false, "also a small \(kind.rawValue)") }
    }
    let divider = line([CGPoint(x: 400, y: 280), CGPoint(x: 400, y: 420)])
    if case .add(let a, 0) = fill(350, 350, [rect, divider]) { check(abs(size(a) / 10000 - 1) < 0.05, "half of a divided shape") } else { check(false, "half of a divided shape") }
    let solid = box(CGRect(x: 300, y: 300, width: 200, height: 100), fill: Style.palette[4].color)
    if case .add(_, 1) = fill(350, 350, [solid, divider]) { check(true, "half of a filled shape, on top of it") } else { check(false, "half of a filled shape, on top of it") }
    if case .add(_, 0) = fill(400, 350, [arc(350, 350, 10), rect]) { check(true, "never covers what was drawn earlier") } else { check(false, "never covers what was drawn earlier") }

    let doc = Document(items: [arc(500, 400, 100).item])
    if case .add(let a, let i) = fill(500, 400, doc.nodes) { doc.insert(Node(Item(.area(a))), at: i) }
    if case .recolor(let n, .color) = fill(500, 400, doc.nodes) { check(n === doc.nodes[0], "filling again changes the color") } else { check(false, "filling again changes the color") }
    let saved = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(doc.nodes[0].item))
    check(Node(saved).bounds.insetBy(dx: -0.1, dy: -0.1).contains(doc.nodes[0].bounds), "areas can be saved and loaded")
    doc.erase(from: CGPoint(x: 470, y: 400), to: CGPoint(x: 470, y: 400), radius: 5, wholeObjects: true)
    check(doc.nodes.count == 1, "whole-object eraser removes an area")

    let asset = ImageLibrary.shared.add(testImage(400, 200))!
    let photo = Node(Item(.picture(Picture(file: asset.name, frame: Frame(CGRect(x: 300, y: 200, width: 400, height: 400))))))
    if case .add(_, 1) = fill(500, 400, [photo, arc(500, 400, 100)]) { check(true, "a circle on a photo is filled above the photo") } else { check(false, "a circle on a photo is filled above the photo") }
    if case .open = fill(310, 210, [photo, arc(500, 400, 100)]) { check(true, "a photo itself is not filled") } else { check(false, "a photo itself is not filled") }
    let note = Node(Item(.text(TextBox(note: Style.notePalette[0].color, fontSize: 18, center: CGPoint(x: 500, y: 400), side: 180))))
    if case .recolor(let n, .color) = fill(500, 400, [arc(500, 400, 300), note]) { check(n === note, "a note inside a circle changes its paper") } else { check(false, "a note inside a circle changes its paper") }
    let tiny = CGRect(x: 499, y: 399, width: 1400 / 64, height: 900 / 64)
    if case .add(let a, 0) = fill(505, 404, [arc(505, 404, 2, width: 0.05)], scale: 64, view: tiny) { check(abs(size(a) / (.pi * 4) - 1) < 0.05, "works zoomed in") } else { check(false, "works zoomed in") }
    let many = (0..<3000).map { _ in arc(.random(in: 0...1400), .random(in: 0...900), 12) } + [arc(700, 450, 300)]
    let t = Date(); _ = fill(700, 450, many)
    print("  filling among 3,000 strokes: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    let t2 = Date(); _ = fill(500, 400, [arc(700, 450, 400, from: 0.015)], view: CGRect(x: 0, y: 0, width: 2560, height: 1440))
    print("  large area with a gap: \(Int(Date().timeIntervalSince(t2) * 1000)) ms")
}

print("Camera")
do {
    var camera = Camera(origin: CGPoint(x: 1e7, y: -1e7), scale: 1)
    let anchor = CGPoint(x: 300, y: 200), before = camera.toCanvas(anchor)
    for _ in 0..<50 { camera.zoom(to: camera.scale * 1.07, around: anchor) }
    check(camera.toCanvas(anchor).distance(to: before) < 1e-4, "zoom stays under the cursor, even far away")
}

print("Paper")
do {
    // Tiles bring no paper of their own: two ways of drawing the same color can differ by a shade on some displays.
    let area = CGRect(x: 0, y: 0, width: 64, height: 64)
    let image = TileRenderer.image(of: area, nodes: [line([CGPoint(x: 4, y: 4), CGPoint(x: 20, y: 4)])], scale: 1, ratio: 1,
                                   dark: true, transparent: true)
    let data = image?.dataProvider?.data as Data?
    let corner = data.map { $0[(63 * image!.bytesPerRow) + 63 * 4 + 3] }     // alpha of the far corner
    check(corner == 0, "a drawn tile is see-through where nothing is drawn")
}

print("Dense scribbles")
do {
    // Coloring in: hundreds of points going back and forth over a small spot.
    let scribble = (0..<800).map { i -> CGPoint in
        CGPoint(x: 5 + 30 * abs(sin(Double(i) * 0.4)), y: 5 + Double(i) * 0.04 + sin(Double(i) * 1.3))
    }
    // A long curve without sharp turns.
    let spiral = (0..<400).map { i -> CGPoint in
        let a = Double(i) * 0.05, r = 4 + Double(i) * 0.04
        return CGPoint(x: 22 + cos(a) * r, y: 22 + sin(a) * r)
    }
    func node(_ points: [CGPoint], _ kind: Stroke.Kind = .pen) -> Node {
        Node(Item(.stroke(Stroke(kind: kind, points: points, width: 3, color: .ink))))
    }
    // At 400 % on a 2x screen: 8 pixels per point.
    func pixels(_ draw: (CGContext) -> Void) -> [UInt8] {
        let ctx = CGContext(data: nil, width: 360, height: 360, bitsPerComponent: 8, bytesPerRow: 360 * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.scaleBy(x: 8, y: 8)
        draw(ctx)
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 360 * 360 * 4))
    }
    func difference(_ a: [UInt8], _ b: [UInt8]) -> String? {
        let d = zip(a, b).map { abs(Int($0) - Int($1)) }
        let average = Double(d.reduce(0, +)) / Double(d.count)
        let clearlyOff = d.filter { $0 > 64 }.count
        return average < 0.2 && clearlyOff < 20 && a.contains { $0 > 0 } ? String(format: "%.2f of 255 off on average", average) : nil
    }
    let pen = node(scribble)
    let pieces = pixels { pen.draw(in: $0, dark: false, minWidth: 0, pixels: 8) }
    let inOneGo = pixels { ctx in
        ctx.setStrokeColor(InkColor.ink.cgColor(dark: false))
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addLines(between: Geometry.flatten(scribble, tolerance: 0.25 / 8))
        ctx.strokePath()
    }
    let scribbleResult = difference(inOneGo, pieces)
    check(scribbleResult != nil, "a dense scribble looks the same in pieces as in one go (\(scribbleResult ?? "too different"))")
    // Alpha is every 4th byte. Where a highlighter crosses itself, it must not get darker.
    let highlighter = node(scribble, .highlighter)
    let alphas = pixels { highlighter.draw(in: $0, dark: false, minWidth: 0, pixels: 8) }.enumerated().filter { $0.offset % 4 == 3 }.map(\.element)
    check(Double(alphas.max()!) <= 0.36 * 255 && alphas.filter { $0 > 80 }.count > 10000,
          "a highlighter scribble is evenly see-through, even where it crosses itself")
    let spiralNode = node(spiral)
    let exactCurve = pixels { ctx in
        ctx.setStrokeColor(InkColor.ink.cgColor(dark: false))
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(Geometry.smoothPath(through: spiral))
        ctx.strokePath()
    }
    let result = difference(exactCurve, pixels { spiralNode.draw(in: $0, dark: false, minWidth: 0, pixels: 8) })
    check(result != nil, "a long curve drawn in pieces follows the exact curve (\(result ?? "too different"))")
    let dot = node([CGPoint(x: 20, y: 20)])
    check(pixels { dot.draw(in: $0, dark: false, minWidth: 0, pixels: 8) }.contains { $0 > 0 }, "a single dot is still drawn")
}

print("Updates")
do {
    func release(_ tag: String, draft: Bool = false, page: String? = nil) -> Data {
        try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": false,
                                                     "html_url": page ?? "https://github.com/someone/sprawl/releases/tag/\(tag)"])
    }
    check(Updates.release(from: release("v0.2.1"))?.version == "0.2.1" && Updates.release(from: release("0.3"))?.version == "0.3", "reads the version of a release")
    check(Updates.release(from: release("v1.0-beta")) == nil && Updates.release(from: release("v2", draft: true)) == nil
          && Updates.release(from: Data("<html>".utf8)) == nil, "ignores drafts and anything that is not a version")
    check(Updates.release(from: release("v0.3", page: "https://github.com/renamed/sprawl/releases/tag/v0.3"))?.page.absoluteString
          == "https://github.com/renamed/sprawl/releases/tag/v0.3", "the download page is the one GitHub names, even after a rename")
    check(["https://example.com/a/b/releases/tag/v0.3", "http://github.com/a/b/releases/tag/v0.3", "https://github.com.evil.com/a/b/releases/tag/v0.3",
           "https://github.com/a/b/releases/tag/v0.4", "https://github.com/a/b/archive/v0.3.zip", "https://user@github.com/a/b/releases/tag/v0.3",
           "https://github.com/a/b/releases/tag/v0.3?x=1"].allSatisfy { Updates.release(from: release("v0.3", page: $0)) == nil },
          "any other link is not opened")
    check(Updates.isNewer("0.2.1", than: "0.2") && Updates.isNewer("0.10", than: "0.9") && !Updates.isNewer("0.2", than: "0.2.0")
          && !Updates.isNewer("0.1.1", than: "0.2"), "compares versions by number")

    let suite = "sprawl-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let updates = Updates(current: "0.2", defaults: defaults)
    var asked = 0, latest = "v0.2.1", found: [String] = []
    updates.fetch = { asked += 1; $0(release(latest)) }
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let start = Date()
    check(updates.isAutomatic, "automatic checks are on at first")
    updates.fetch = { $0(nil) }
    updates.checkIfDue(now: start.addingTimeInterval(-60)) { found.append($0.version) }; settle()
    updates.fetch = { asked += 1; $0(release(latest)) }
    updates.checkIfDue(now: start) { found.append($0.version) }; settle()
    check(asked == 1 && found == ["0.2.1"], "offline, it tries again; then a newer version is found")
    updates.checkIfDue(now: start.addingTimeInterval(3600)) { found.append($0.version) }; settle()
    check(asked == 1, "at most once a day")
    updates.checkIfDue(now: start.addingTimeInterval(Updates.interval + 1)) { found.append($0.version) }; settle()
    check(asked == 2 && found == ["0.2.1"], "each version is mentioned only once")
    latest = "v0.3"
    updates.checkIfDue(now: start.addingTimeInterval(2 * Updates.interval + 2)) { found.append($0.version) }; settle()
    check(found == ["0.2.1", "0.3"], "but the next one is")
    updates.isAutomatic = false
    updates.checkIfDue(now: start.addingTimeInterval(9 * Updates.interval)) { found.append($0.version) }; settle()
    check(asked == 3, "turned off, it never asks by itself")
    var result: Updates.Result?
    updates.check { result = $0 }; settle()
    check(result == .newer(Updates.Release(version: "0.3", page: URL(string: "https://github.com/someone/sprawl/releases/tag/v0.3")!)), "but Check for Updates still works")
    updates.fetch = { $0(nil) }
    updates.check { result = $0 }; settle()
    check(result == .failed, "no answer is reported as such")
    latest = "v0.2"
    updates.fetch = { $0(release(latest)) }
    updates.check { result = $0 }; settle()
    check(result == .upToDate, "the same version is up to date")
}

print("Saving")
do {
    let root = FileManager.default.temporaryDirectory.appending(path: "sprawl-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    check(store.summaries().isEmpty, "starts empty")
    var board = BoardFile()
    board.items = [line([CGPoint(x: 1.2345, y: -2), CGPoint(x: 1e6, y: 3)]).item,
                   Item(.stroke(Stroke(kind: .highlighter, points: [.zero], width: 0.05, color: InkColor(r: 1, g: 0.2, b: 0))))]
    store.save(board)
    store.saveCamera(Camera(origin: CGPoint(x: 5, y: 6), scale: 2), for: board.id)
    store.flush()
    let loaded = try store.load(board.id)
    check(loaded.items.map(\.id) == board.items.map(\.id) && store.summaries().map(\.id) == [board.id], "loads what was saved")
    check(points(Node(loaded.items[0]))[0].distance(to: CGPoint(x: 1.2345, y: -2)) < 0.001, "points survive")
    check(store.loadCamera(board.id) == Camera(origin: CGPoint(x: 5, y: 6), scale: 2), "view survives")
    board.version = 99
    store.save(board); store.flush()
    check((try? store.load(board.id)) == nil, "refuses boards from a newer version")
    let info = store.folder(board.id).appending(path: "info.json")
    try FileManager.default.removeItem(at: info)
    check(store.summaries().first?.isReadable == false, "but lists them")
    board.version = 3
    board.name = "Plan"
    try store.saveAndWait(board)
    try FileManager.default.removeItem(at: info)
    check(store.summaries().first?.name == "Plan" && store.summaries().first?.itemCount == 2, "the overview can rebuild its notes")
    let old = store.preview(board.id, dark: false)
    check(old != nil && store.preview(board.id, dark: false) == old && store.preview(board.id, dark: true) != old, "previews for light and dark")
    board.items = [line([.zero, CGPoint(x: 100, y: 100)]).item]
    try store.saveAndWait(board)
    check(store.preview(board.id, dark: false) != old, "a changed board gets a new preview")
    try store.saveAndWait(BoardFile())
    check(store.summaries().count == 1, "blank boards are not listed")
}

do {
    // Recently Deleted: boards wait there for 30 days, then go to the Trash.
    let root = FileManager.default.temporaryDirectory.appending(path: "sprawl-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    var trashed: [URL] = []
    store.moveToTrash = { trashed.append($0); try FileManager.default.removeItem(at: $0) }
    var old = BoardFile(), recent = BoardFile()
    old.items = [line([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)]).item]
    recent.items = [line([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 5)]).item]
    recent.name = "Recent"
    try store.saveAndWait(old); try store.saveAndWait(recent)
    try store.trash(old.id, now: Date().addingTimeInterval(-31 * 86_400))
    try store.trash(recent.id)
    let deleted = store.summaries(on: .deleted)
    check(store.summaries().isEmpty && deleted.map(\.id) == [recent.id, old.id] && deleted.allSatisfy { $0.deleted != nil }, "deleted boards are listed apart, newest first")
    check(store.preview(recent.id, on: .deleted, dark: true) != nil && trashed.isEmpty, "with previews, and nothing is in the Trash yet")
    store.removeExpired()
    check(store.boardIDs(on: .deleted) == [recent.id] && trashed.count == 1, "after 30 days a board goes to the Trash")
    try store.putBack(recent.id)
    check(store.summaries().map(\.name) == ["Recent"] && (try? store.load(recent.id))?.items.count == 1 && store.boardIDs(on: .deleted).isEmpty, "put back, a board is as it was")
    check(!FileManager.default.fileExists(atPath: store.folder(recent.id).appending(path: "deleted.json").path), "and forgets that it was deleted")
    var third = BoardFile()
    third.items = recent.items
    try store.saveAndWait(third)
    try store.trash(recent.id); try store.trash(third.id)
    try store.deleteForGood(recent.id)
    check(store.boardIDs(on: .deleted) == [third.id] && store.boardIDs().isEmpty && trashed.count == 1, "deleting permanently removes just that board, not to the Trash")
    var fourth = BoardFile()
    fourth.items = recent.items
    try store.saveAndWait(fourth); try store.trash(fourth.id)
    try store.deleteAllForGood()
    check(store.boardIDs(on: .deleted).isEmpty && trashed.count == 1, "Delete All empties Recently Deleted")
}

print("Real window")
do {
    // Runs the real app code in its own data folder and feeds events straight into its own window.
    let root = FileManager.default.temporaryDirectory.appending(path: "sprawl-ui-\(UUID().uuidString)")
    setenv("SPRAWL_DATA_DIR", root.path, 1)
    defer { try? FileManager.default.removeItem(at: root) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // Nothing of the test run shows on screen or takes the keyboard: every window, also sheets and the About
    // window, is made see-through and lets the mouse pass, before it is drawn.
    AppDelegate.staysInBackground = true
    let hider = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in
        for window in app.windows where window.alphaValue != 0 { window.alphaValue = 0; window.ignoresMouseEvents = true }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), hider, .commonModes)

    func wait(_ seconds: Double = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func launch() -> (AppDelegate, NSWindow, CanvasView) {
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = app.windows.last { $0.contentView?.subviews.first is CanvasView }!
        window.setContentSize(NSSize(width: 1000, height: 700))
        wait()
        return (delegate, window, window.contentView!.subviews.first as! CanvasView)
    }
    var (delegate, window, canvas) = launch()
    check(canvas.isInTitleBar(CGPoint(x: 500, y: 10)) && !canvas.isInTitleBar(CGPoint(x: 500, y: 60)),
          "the strip under the invisible title bar moves the window instead of drawing")

    func mouse(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func drag(_ points: [CGPoint], _ flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, points[0], flags))
        points.dropFirst().forEach { canvas.mouseDragged(with: mouse(.leftMouseDragged, $0, flags)) }
        canvas.mouseUp(with: mouse(.leftMouseUp, points.last!, flags))
        canvas.settleMovement()
    }
    func key(_ text: String, up: Bool = false) {
        let event = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: text,
                                     charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
        if up { canvas.keyUp(with: event) } else { canvas.keyDown(with: event) }
    }
    func scroll(_ dx: Int32, _ dy: Int32) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        canvas.scrollWheel(with: NSEvent(cgEvent: event)!)
        canvas.settleMovement()
    }
    /// The canvas draws itself into a picture; nothing is captured from the screen.
    func picture(_ name: String) -> NSBitmapImageRep {
        let size = canvas.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.translateBy(x: 0, y: size.height * 2); ctx.scaleBy(x: 2, y: -2)
        canvas.layer!.render(in: ctx)
        if let folder = ProcessInfo.processInfo.environment["SPRAWL_TEST_PICTURES"] {
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appending(path: name + ".png"))
        }
        return rep
    }
    func inked(_ rep: NSBitmapImageRep, _ p: CGPoint) -> Bool {
        let c = rep.colorAt(x: Int(p.x * 2), y: Int(p.y * 2))!, paper = rep.colorAt(x: 3, y: 300)!
        return abs(c.redComponent - paper.redComponent) > 0.3
    }

    let circle: [CGPoint] = (0...80).map { i in
        let angle = Double(i) / 80 * 2 * Double.pi
        return CGPoint(x: 300 + cos(angle) * 120, y: 300 + sin(angle) * 120)
    }
    let wave: [CGPoint] = (0...60).map { i in
        let y = 420 + sin(Double(i) / 4) * 40 + Double.random(in: -1.5...1.5)
        return CGPoint(x: 550 + Double(i) * 5, y: y)
    }
    drag(circle)
    check(canvas.document.nodes.count == 1, "pen draws right after launch")
    check(inked(picture("1-right-after-drawing"), CGPoint(x: 420, y: 300)), "stroke visible at once (no flicker)")
    // What is shown while drawing (the pen follows with a little lag) is exactly what stays: nothing moves on release.
    let scribble: [CGPoint] = (0...120).map { i in CGPoint(x: 150 + Double(i) * 2, y: 520 + (i % 6 < 3 ? 0 : 14) + Double(i % 3) * 4) }
    var steady = scribble[0], expected = [scribble[0]]
    for p in scribble.dropFirst() { steady = steady + (p - steady) * 0.55; expected.append(steady) }
    expected.append(scribble.last!)
    drag(scribble)
    let kept = points(canvas.document.nodes.last!)
    check(kept.allSatisfy { k in expected.contains { $0.distance(to: k) < 1e-6 } } && kept.first == expected.first && kept.last == expected.last,
          "a scribble keeps its shape when the pen is lifted")
    canvas.undo(nil)
    wait()
    check(inked(picture("2-settled"), CGPoint(x: 420, y: 300)), "stroke visible after it moved into the tiles")
    drag([CGPoint(x: 600, y: 300)])
    drag(wave)
    wait()
    check(inked(picture("3-dot-and-wave"), CGPoint(x: 600, y: 300)), "a click makes a dot")

    key("e")
    drag([CGPoint(x: 420, y: 250), CGPoint(x: 420, y: 350)])
    wait()
    check(!inked(picture("4-partly-erased"), CGPoint(x: 420, y: 300)) && canvas.document.nodes.count >= 3, "eraser removes part of the circle")
    canvas.undo(nil)
    wait()
    check(canvas.document.nodes.count == 3 && inked(picture("5-undone"), CGPoint(x: 420, y: 300)), "one undo restores it")
    key("e")
    drag([CGPoint(x: 420, y: 300)])
    check(canvas.document.nodes.count == 2, "E twice: erases the whole stroke")
    canvas.undo(nil)
    key("p")

    scroll(-150, -100)
    check(canvas.camera.origin.distance(to: CGPoint(x: 150, y: 100)) < 1, "two-finger scroll moves the canvas")
    let beforeSwipe = canvas.camera
    canvas.scrollWheel(with: NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -7, wheel2: -5, wheel3: 0)!)!)
    canvas.scrollWheel(with: NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -3, wheel2: -5, wheel3: 0)!)!)
    wait(0.1)
    check(canvas.camera.origin.distance(to: beforeSwipe.origin + CGPoint(x: 10, y: 10)) < 0.01, "trackpad moves show up by themselves, none lost (screen frames)")
    scroll(10, 10)
    key(" ")
    drag([CGPoint(x: 100, y: 100), CGPoint(x: 250, y: 200)])
    key(" ", up: true)
    check(canvas.camera.origin.length < 1 && canvas.document.nodes.count == 3, "space + drag moves it back without drawing")
    drag([CGPoint(x: 150, y: 150), CGPoint(x: 450, y: 450)], .shift)
    check(canvas.state.tool == .select && canvas.document.nodes.count == 3 && canvas.selection.count >= 1,
          "pen + Shift + drag selects instead of drawing, and the selection tool stays on")
    key("p")
    check(canvas.selection.isEmpty, "back to the pen: nothing selected")
    drag([CGPoint(x: 900, y: 60), CGPoint(x: 960, y: 90)], .shift)
    check(canvas.state.tool == .draw && canvas.document.nodes.count == 3, "Shift + drag over empty paper: draws nothing, the pen stays")

    scroll(80, 0)      // put the edge of the circle in the middle
    for _ in 0..<9 { canvas.zoomIn(nil) }
    wait()
    _ = picture("6-zoomed-in")
    let tileContents = (canvas.tiles.host.sublayers ?? []).compactMap(\.contents)
    check(!tileContents.isEmpty && tileContents.allSatisfy { CFGetTypeID($0 as CFTypeRef) == IOSurfaceGetTypeID() },
          "tiles go on screen without being copied (no hitch when new tiles arrive mid-zoom)")
    canvas.showEverything(nil)
    wait()
    let content = canvas.camera.toView(canvas.document.contentBounds!)
    check(canvas.bounds.contains(content), "Show Everything fits it all")
    scroll(-30000, 20000)
    drag([CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 350)])
    canvas.showEverything(nil)
    wait()
    _ = picture("7-everything")
    check(canvas.bounds.contains(canvas.camera.toView(canvas.document.contentBounds!)), "also with something very far away")

    window.appearance = NSAppearance(named: .darkAqua)
    canvas.showEverything(nil)
    wait()
    let paper = picture("8-dark").colorAt(x: 3, y: 300)!
    check(paper.redComponent < 0.3, "dark mode has dark paper")

    wait(1)    // autosave, without quitting
    let ids = canvas.document.nodes.map(\.id), camera = canvas.camera
    check((try? Store(root: root).load(Store(root: root).summaries()[0].id))?.items.count == 4, "saved by itself")
    delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    window.orderOut(nil)
    (delegate, window, canvas) = launch()
    check(canvas.document.nodes.isEmpty && canvas.state.tool == .draw, "every start is an empty board with the pen")
    delegate.openBoard(delegate.store.summaries()[0].id)
    check(canvas.document.nodes.map(\.id) == ids && canvas.camera == camera, "the old board opens just as it was")

    // Stage 2, on a fresh board in light mode.
    let state = canvas.state
    state.paper = .white
    canvas.show(Document(), camera: Camera())
    wait()
    func items() -> [Item] { canvas.document.nodes.map(\.item) }
    let origin = CGPoint.zero
    key("r"); key("3")
    drag([CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 200)])
    state.colorsFill = true; state.color = Style.palette[4].color
    key("o")
    drag([CGPoint(x: 320, y: 100), CGPoint(x: 420, y: 130)], .shift)
    state.color = nil; state.colorsFill = false
    key("a"); key("8")
    drag([CGPoint(x: 120, y: 300), CGPoint(x: 300, y: 260)])
    state.style.shape = .star
    drag([CGPoint(x: 480, y: 90), CGPoint(x: 600, y: 200)])
    if case .shape(let s) = items()[1].content { check(s.frame.size.width == s.frame.size.height && s.fill != nil, "shift makes a circle, fill color works") }
    check(items().count == 4, "rectangle, circle, arrow and star drawn")
    key("h"); drag([CGPoint(x: 100, y: 340), CGPoint(x: 200, y: 335), CGPoint(x: 320, y: 340)])
    key("m"); key("6"); drag([CGPoint(x: 400, y: 300), CGPoint(x: 480, y: 330), CGPoint(x: 560, y: 290)])
    if case .stroke(let s) = items()[4].content { check(s.kind == .highlighter && s.width == 24, "highlighter") }

    key("t")
    drag([CGPoint(x: 120, y: 450)])
    check(canvas.editor != nil, "text tool opens a text field")
    canvas.editor?.insertText("Hello Sprawl\ngÄ 123", replacementRange: NSRange(location: 0, length: 0))
    wait(0.1)
    _ = picture("10-typing")
    drag([CGPoint(x: 700, y: 600)])
    wait()
    _ = picture("11-objects")
    check(items().count == 7 && canvas.editor == nil && state.tool == .select, "clicking elsewhere keeps the text")

    drag([CGPoint(x: 100, y: 150)])
    check(canvas.selection == [items()[0].id] && state.selection?.hasShapes == true, "click selects the rectangle by its border")
    drag([CGPoint(x: 180, y: 150), CGPoint(x: 190, y: 170)])
    if case .shape(let s) = items()[0].content { check(s.frame.center == CGPoint(x: 190, y: 170), "drag moves it") }
    let pad = OverlayView.handlePadding
    drag([CGPoint(x: 270 + pad, y: 220 + pad), CGPoint(x: 300 + pad, y: 240 + pad)])
    if case .shape(let s) = items()[0].content { check(s.frame.size == CGSize(width: 190, height: 120) && s.width == 3, "corner handle resizes it") }
    let knob = OverlayView.rotateHandle(canvas.overlay.handles!.frame, camera: canvas.camera)
    drag([knob, CGPoint(x: knob.x + 60, y: knob.y + 10)])
    if case .shape(let s) = items()[0].content { check(s.frame.rotation > 0.3, "round handle rotates it") }
    wait()
    _ = picture("12-selected")
    state.color = Style.palette[8].color
    state.width = 8
    if case .shape(let s) = items()[0].content { check(s.border == Style.palette[8].color && s.width == 8, "color and thickness of the selection change") }
    for _ in 0..<5 { canvas.undo(nil) }
    if case .shape(let s) = items()[0].content { check(s.frame == Frame(CGRect(x: 100, y: 100, width: 160, height: 100)) && s.width == 3, "five undos bring it all back") }
    canvas.selection = []

    drag([CGPoint(x: 180, y: 290), CGPoint(x: 180, y: 290)])
    let arrowID = items()[2].id
    check(canvas.selection == [arrowID] && canvas.overlay.handles?.lineEnds != nil, "an arrow has handles at its ends")
    drag([CGPoint(x: 300, y: 260), CGPoint(x: 350, y: 220)])
    if case .line(let l) = items()[2].content { check(l.end == CGPoint(x: 350, y: 220) && l.start == CGPoint(x: 120, y: 300), "dragging an end moves only that end") }
    drag([CGPoint(x: 200, y: 400), CGPoint(x: 650, y: 60)])
    check(canvas.selection.count > 2, "dragging over empty paper selects several (\(canvas.selection.count))")
    let before = items().count, chosen = canvas.selection.count
    let grab = canvas.overlay.handles!.frame.center
    drag([grab, CGPoint(x: grab.x + 200, y: grab.y + 250)], .option)
    check(items().count == before + chosen, "option + drag duplicates")
    wait()
    _ = picture("13-duplicated")
    canvas.delete(nil)
    check(items().count == before, "delete removes the copies")
    canvas.undo(nil); canvas.undo(nil)
    check(items().count == before && canvas.selection.isEmpty, "undo forgets selected objects that are gone")

    let textNode = canvas.document.nodes.last { if case .text = $0.item.content { true } else { false } }!
    canvas.mouseDown(with: mouse(.leftMouseDown, canvas.camera.toView(textNode.frame.center), clicks: 2))
    check(canvas.editor != nil, "double-click edits text")
    canvas.editor?.selectAll(nil)
    canvas.editor?.insertText("Line 1\nLine 2\nLine 3\nLine 4\nLine 5", replacementRange: canvas.editor!.selectedRange())
    canvas.editor?.cancelOperation(nil)
    if case .text(let t) = items().last!.content {
        check(t.text == "Line 1\nLine 2\nLine 3\nLine 4\nLine 5" && items().last!.id == textNode.id, "escape keeps the new text")
    }
    // Single click on an already-selected multiline text places the cursor in the clicked line.
    let multiNode = canvas.document.nodes.last { $0.id == textNode.id }!
    canvas.selection = [multiNode.id]
    let midLine = canvas.camera.toView(multiNode.frame.center)
    canvas.mouseDown(with: mouse(.leftMouseDown, midLine))
    canvas.mouseUp(with: mouse(.leftMouseUp, midLine))
    check(canvas.editor != nil && canvas.editor!.selectedRange().length == 0, "clicking selected text opens it at the cursor")
    canvas.editor?.insertText("X", replacementRange: canvas.editor!.selectedRange())
    canvas.editor?.cancelOperation(nil)
    if case .text(let t) = items().last!.content {
        let lines = t.text.components(separatedBy: "\n")
        check(lines.count == 5 && lines[2].contains("X"), "typing after clicking the middle line writes into the middle line")
    }
    // Shrinking text by dragging a corner keeps the blue selection box around the real text and pins the opposite corner.
    let shrinkNode = canvas.document.nodes.last { $0.id == textNode.id }!
    canvas.selection = [shrinkNode.id]
    let anchorBefore = shrinkNode.frame.corners[0]
    let handleBR = OverlayView.handleCorners(shrinkNode.frame, camera: canvas.camera)[2]
    let targetBR = CGPoint(x: anchorBefore.x + (handleBR.x - anchorBefore.x) * 0.35,
                           y: anchorBefore.y + (handleBR.y - anchorBefore.y) * 0.35)
    canvas.mouseDown(with: mouse(.leftMouseDown, handleBR))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, targetBR))
    let liveFrame = canvas.overlay.liveNodes.first?.frame
    let handleFrame = canvas.overlay.handles?.frame
    check(liveFrame != nil && handleFrame == liveFrame, "selection box matches the real text size while shrinking")
    check((liveFrame?.corners[0].distance(to: anchorBefore) ?? 99) < 1e-4, "opposite corner stays pinned while shrinking text")
    canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: targetBR.x - 10, y: targetBR.y + 40), .shift))
    check(canvas.overlay.handles?.frame == canvas.overlay.liveNodes.first?.frame, "holding Shift still keeps the selection box around the text")
    canvas.mouseUp(with: mouse(.leftMouseUp, targetBR))
    let afterShrink = canvas.document.nodes.last { $0.id == textNode.id }!.frame
    check(afterShrink.corners[0].distance(to: anchorBefore) < 1e-4, "opposite corner stays pinned after shrinking text")

    state.grid = .dots; wait()
    _ = picture("14-dots")
    state.grid = .lines; state.paper = .black; wait()
    check(picture("15-lines-black").colorAt(x: 7, y: 607)!.redComponent < 0.35, "paper can be black")
    state.grid = .none; state.paper = .white
    scroll(-9000, 0)
    for _ in 0..<4 { canvas.zoomOut(nil) }
    canvas.resetView(nil)
    check(canvas.camera.scale == 1 && canvas.document.nodes.contains { $0.bounds.intersects(canvas.camera.toCanvas(canvas.bounds)) }, "reset: 100% and the drawing is in view")
    _ = origin

    // Stage 3, on a fresh board.
    canvas.show(Document(), camera: Camera())
    state.tool = .draw; state.penKind = .pen; state.color = .ink
    canvas.addImages([ImageLibrary.shared.add(testImage(3000, 1500))!], at: CGPoint(x: 300, y: 250))
    let shown = canvas.selectedNodes[0].frame
    check(state.tool == .select && abs(shown.size.width - 600) < 1 && abs(shown.size.height - 300) < 1, "a large picture is placed to fit and selected")
    let corner = shown.corners[2]
    drag([corner + CGPoint(x: pad, y: pad), corner + CGPoint(x: pad - 200, y: pad - 60)])
    let smaller = canvas.selectedNodes[0].frame.size
    check(smaller.width < 500 && abs(smaller.width / smaller.height - 2) < 1e-6, "resizing keeps its proportions")
    let corner2 = canvas.selectedNodes[0].frame.corners[2]
    drag([corner2 + CGPoint(x: pad, y: pad), corner2 + CGPoint(x: pad, y: pad + 60)], .shift)
    check(abs(canvas.selectedNodes[0].frame.size.height - smaller.height - 60) < 1, "shift stretches it freely")
    let turn = OverlayView.rotateHandle(canvas.overlay.handles!.frame, camera: canvas.camera)
    drag([turn, turn + CGPoint(x: 40, y: 5)])
    check(canvas.selectedNodes[0].frame.rotation > 0.1, "pictures can be rotated")
    // A side stretches the picture in one direction, also when it is turned.
    let turned = canvas.selectedNodes[0].frame
    let rightSide = OverlayView.sideHandles(canvas.overlay.handles!.frame, camera: canvas.camera)[1]
    drag([rightSide, rightSide + CGPoint(x: 80, y: 0).rotated(by: turned.rotation)])
    let stretched = canvas.selectedNodes[0].frame
    check(abs(stretched.size.width - turned.size.width - 80) < 0.5 && abs(stretched.size.height - turned.size.height) < 0.01, "dragging a side makes it longer in that direction only")
    canvas.undo(nil)
    // Just outside a corner, the mouse turns it.
    let handleCorner = OverlayView.handleCorners(canvas.overlay.handles!.frame, camera: canvas.camera)[2]
    let middle = canvas.camera.toView(turned.center), outward = handleCorner - middle
    let grabTurn = handleCorner + outward * (16 / outward.length)
    check(canvas.selectCursor(at: canvas.camera.toCanvas(grabTurn)) === CanvasView.rotateCursor, "outside a corner the cursor turns into the rotate arrow")
    drag([grabTurn, middle + (grabTurn - middle).rotated(by: .pi / 2)])
    let quarter = canvas.selectedNodes[0].frame.rotation - turned.rotation
    check(abs(quarter - .pi / 2) < 0.05 && canvas.selectedNodes[0].frame.size == turned.size, "and dragging there turns it")
    canvas.undo(nil)
    canvas.undo(nil); canvas.undo(nil); canvas.undo(nil)
    wait()
    let rep = picture("20-picture")
    let q = rep.colorAt(x: 2 * 100, y: 2 * 180)!, r = rep.colorAt(x: 2 * 100, y: 2 * 320)!
    check(q.redComponent > 0.9 && q.blueComponent < 0.2 && r.blueComponent > 0.9 && r.redComponent < 0.2, "the picture is drawn the right way up")

    key("i")
    drag([CGPoint(x: 100, y: 180)])
    check(state.tool == .draw && state.penColor == InkColor(r: 1, g: 0, b: 0), "eyedropper takes a color from the picture for the pen (\(state.penColor))")
    key("i")
    check(state.tool == .eyedropper, "I starts the eyedropper")
    canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    check(state.tool == .draw, "escape leaves it again")
    key("1")
    drag((0...80).map { let a = Double($0) / 80 * 2 * .pi; return CGPoint(x: 450 + cos(a) * 60, y: 250 + sin(a) * 60) })
    key("f"); key("5")
    drag([CGPoint(x: 450, y: 250)])
    check(items().count == 3, "bucket fills a circle on the picture")
    if case .area = items()[1].content { check(true, "between picture and line") } else { check(false, "between picture and line") }
    drag([CGPoint(x: 900, y: 600)])
    check(items().count == 3 && state.message != nil, "open paper shows a hint instead")
    wait()
    _ = picture("21-filled")
    key("n")
    drag([CGPoint(x: 780, y: 400)])
    check(canvas.editor != nil, "N and a click open a sticky note")
    canvas.editor?.insertText("Buy milk, bread and a very long shopping list", replacementRange: NSRange(location: 0, length: 0))
    wait(0.1)
    _ = picture("22-typing-note")
    drag([CGPoint(x: 950, y: 650)])
    wait()
    if case .text(let t) = items().last!.content { check(t.note == state.noteColor && t.text.hasPrefix("Buy"), "the note stays") } else { check(false, "the note stays") }
    drag([CGPoint(x: 780, y: 400)])
    check(state.selection?.onlyNotes == true && state.palette.count == Style.notePalette.count, "notes offer paper colors")
    key("i"); drag([CGPoint(x: 100, y: 180)])
    if case .text(let t) = items().last!.content { check(t.note == InkColor(r: 1, g: 0, b: 0), "eyedropper colors the selected object") }
    canvas.undo(nil)
    wait()
    _ = picture("23-all")
    wait(1)
    let count = items().count
    delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    window.orderOut(nil)
    (delegate, window, canvas) = launch()
    delegate.openBoard(delegate.store.summaries()[0].id)
    check(canvas.document.nodes.count == count, "pictures, areas and notes are back after a restart")
    wait()
    _ = picture("24-after-restart")
    try? Exporter(canvas.document.nodes)!.png(dark: true)!.write(to: root.appending(path: "x.png"))
    canvas.selection = []

    // Stage 4: boards.
    let store = delegate.store
    store.moveToTrash = { try FileManager.default.removeItem(at: $0) }
    /// The whole window without the glass, which can't be drawn this way.
    func windowPicture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SPRAWL_TEST_PICTURES"], let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appending(path: name + ".png"))
    }
    let saved = store.summaries().count, first = store.summaries()[0].id
    delegate.newBoard(nil)
    check(canvas.document.nodes.isEmpty && canvas.state.tool == .draw && !canvas.document.canUndo, "a new board is empty, with the pen")
    check(window.title.isEmpty, "a board without a name of its own shows no name")
    delegate.newBoard(nil); delegate.newBoard(nil)
    check(store.summaries().count == saved && store.boardIDs().count == saved, "boards that stay empty leave nothing behind")
    drag(wave)
    delegate.newBoard(nil)
    check(store.summaries().count == saved + 1, "a drawing is kept without waiting for the autosave")
    drag(circle); canvas.undo(nil)
    delegate.newBoard(nil)
    check(store.boardIDs().count == saved + 1, "a drawing that was undone completely disappears")
    let second = store.summaries()[0].id
    drag(circle)
    delegate.showBoards(nil)
    wait(1)
    let model = delegate.boardsModel
    check(delegate.isShowingBoards && canvas.isHidden && model.boards.count == saved + 2 && model.previews.count == saved + 2, "the overview shows every board with a preview")
    delegate.renameBoard(second, to: "  Holiday plan ")
    check(model.boards.first { $0.id == second }?.name == "Holiday plan" && store.summaries()[1].name == "Holiday plan", "renaming keeps the order")
    delegate.renameBoard(model.current!, to: "Circle")
    check(window.title.isEmpty && model.boards.first { $0.id == model.current }?.name == "Circle", "the overview shows no board name in the title bar")
    delegate.renameBoard(second, to: "   ")
    check(model.boards.first { $0.id == second }?.name == "Holiday plan", "an empty name is ignored")
    wait(0.3)
    windowPicture("30-boards")
    let windowsBefore = Set(app.windows.map(ObjectIdentifier.init))
    delegate.showAbout(nil)
    wait(0.5)
    let about = app.windows.first { !windowsBefore.contains(ObjectIdentifier($0)) && $0.isVisible }
    check(about != nil && AppDelegate.credits.string == "Made by @ambilux on GitHub", "About Sprawl shows the version and a credit line")
    if let about, let view = about.contentView, let folder = ProcessInfo.processInfo.environment["SPRAWL_TEST_PICTURES"],
       let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "32-about.png"))
    }
    about?.close()
    model.renaming = second
    wait(0.3)
    windowPicture("31-renaming")
    model.renaming = nil
    delegate.openBoard(second)
    check(!delegate.isShowingBoards && !canvas.isHidden && canvas.document.nodes.count == 1 && window.title == "Holiday plan" && window.firstResponder === canvas, "a click opens a board")
    delegate.showBoards(nil)
    delegate.trashBoard(second)
    check(canvas.document.nodes.isEmpty && !store.boardIDs().contains(second), "deleting the open board leaves an empty one")
    check(delegate.isShowingBoards && window.title.isEmpty, "and the overview still shows no name above it")
    wait(1.2)
    check(!store.boardIDs().contains(second), "and it does not come back")
    check(store.boardIDs(on: .deleted).contains(second) && model.deleted.first?.id == second, "it waits in Recently Deleted")
    model.showsDeleted = true
    wait(0.5)
    windowPicture("33-recently-deleted")
    delegate.putBackBoard(second, open: true)
    check(store.boardIDs().contains(second) && !store.boardIDs(on: .deleted).contains(second) && !delegate.isShowingBoards
          && window.title == "Holiday plan" && canvas.document.nodes.count == 1, "a click there puts it back and opens it")
    delegate.showBoards(nil)
    check(!model.showsDeleted, "the overview opens on the boards")
    delegate.trashBoard(second)
    check(model.deleted.map(\.id) == [second] && !model.showsDeleted, "deleting shows Recently Deleted in the overview")
    wait(0.5)
    windowPicture("34-boards-with-deleted")
    delegate.askToDeleteBoard(second)
    wait(0.3)
    let question = window.attachedSheet
    check(question != nil && store.boardIDs(on: .deleted).contains(second), "deleting permanently asks first")
    windowPicture("35-delete-permanently")
    if let question { window.endSheet(question, returnCode: .alertSecondButtonReturn) }
    wait(0.3)
    check(window.attachedSheet == nil && store.boardIDs(on: .deleted).contains(second), "Cancel keeps it")
    delegate.askToDeleteBoard(second)
    wait(0.3)
    if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
    wait(0.3)
    check(!store.boardIDs().contains(second) && !store.boardIDs(on: .deleted).contains(second) && model.deleted.isEmpty, "Delete takes it away for good")
    delegate.askToDeleteAll()
    check(window.attachedSheet == nil, "with nothing in Recently Deleted, Delete All asks nothing")
    delegate.openBoard(first)
    canvas.selectAll(nil); canvas.delete(nil)
    delegate.showBoards(nil); delegate.hideOverview()
    canvas.undo(nil)
    delegate.newBoard(nil)
    delegate.openBoard(first)
    check(canvas.document.nodes.count == count, "emptied, looked at the overview, undone: everything is still there")
    drag(wave)
    let folderNow = store.folder(first).path
    try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folderNow)
    check((try? store.saveAndWait(BoardFile(id: first))) == nil, "a failed save is noticed")
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderNow)
    wait(1)
    windowPicture("32-window")
    for (i, tool) in Tool.allCases.enumerated() {
        canvas.state.tool = tool
        if tool == .select { canvas.selectAll(nil) }
        wait(0.2)
        check(window.contentView!.subviews.allSatisfy { window.contentView!.bounds.insetBy(dx: -1, dy: -1).contains($0.frame) }, "bars fit the window (\(tool.title))")
        _ = i
    }

    // Stage 5: pages, areas, menus and the global shortcut. Uses a clipboard of its own.
    canvas.pasteboard = NSPasteboard(name: .init("sprawl-test-\(UUID().uuidString)"))
    defer { canvas.pasteboard.releaseGlobally() }
    func menuItem(_ action: Selector, tag: Int = 0, in menu: NSMenu? = NSApp.mainMenu) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == action, item.tag == tag { return item }
            if let found = item.submenu.flatMap({ menuItem(action, tag: tag, in: $0) }) { return found }
        }
        return nil
    }
    func pixel(_ data: Data, _ x: Int, _ y: Int) -> NSColor { NSBitmapImageRep(data: data)!.colorAt(x: x, y: y)! }

    UserDefaults.standard.set("auto", forKey: "paper")      // what an earlier version may have saved
    check(Paper.allCases == [.black, .white] && AppState().paper == .black, "paper is black by default, or white")
    check(NSApp.mainMenu!.items.compactMap(\.submenu?.title) == ["Sprawl", "File", "Edit", "Tools", "View", "Window"], "the menu bar has every menu")
    delegate.newBoard(nil)
    check(canvas.page == nil, "new boards are infinite")
    delegate.newPage(menuItem(#selector(AppDelegate.newPage(_:)), tag: 3)!)
    wait()
    check(canvas.page?.rect.size == CGSize(width: 1920, height: 1080) && canvas.bounds.contains(canvas.camera.toView(canvas.page!.rect)), "a new page is shown completely")
    let pageView = canvas.camera.toView(canvas.page!.rect)
    drag([CGPoint(x: pageView.minX - 20, y: 200), CGPoint(x: pageView.minX - 10, y: 300)])
    check(canvas.document.nodes.isEmpty, "nothing is drawn outside the page")
    drag([CGPoint(x: pageView.minX - 20, y: pageView.midY), CGPoint(x: pageView.midX, y: pageView.midY)])
    check(canvas.document.nodes.count == 1, "lines may start outside")
    wait()
    let pageShot = picture("40-page")
    check(pageShot.colorAt(x: Int(pageView.minX - 10) * 2, y: Int(pageView.midY) * 2)!.redComponent > 0.8, "but only show on the page")
    key("f"); key("5")
    drag([CGPoint(x: pageView.midX, y: pageView.minY + 40)])
    check(canvas.document.nodes.count == 2, "the bucket fills the page up to its edges")
    wait()
    _ = picture("41-page-filled")
    let whole = canvas.exporter!.png(dark: false)!, wholeRep = NSBitmapImageRep(data: whole)!
    check(wholeRep.pixelsWide == 1920 && wholeRep.pixelsHigh == 1080, "a page is saved in exactly its own size")
    check([(0, 0), (1919, 0), (0, 1079), (1919, 1079)].allSatisfy { pixel(whole, $0, $1).blueComponent < 0.4 }, "with paint right into the corners")
    delegate.newBoard(nil)
    let pageID = store.summaries()[0].id
    let pagePreview = store.preview(pageID, dark: false)
    check(pagePreview != nil, "pages have previews")
    delegate.openBoard(pageID)
    check(canvas.page?.rect.size == CGSize(width: 1920, height: 1080) && canvas.document.nodes.count == 2, "a page is still a page when opened again")
    delegate.newPage(menuItem(#selector(AppDelegate.newPage(_:)), tag: 0)!)
    let a4 = CGPDFDocument(CGDataProvider(data: canvas.exporter!.pdf(dark: false)! as CFData)!)!.page(at: 1)!.getBoxRect(.mediaBox)
    check(abs(a4.width - 595) < 1 && abs(a4.height - 842) < 1, "A4 pages become real A4 as PDF, even when empty")
    check(Page(width: 0, height: 5).checked == nil && Page(width: .infinity, height: 100).checked == nil, "impossible page sizes are refused")

    delegate.newBoard(nil)
    canvas.state.paper = .white; canvas.state.penKind = .pen; canvas.state.color = Style.palette[2].color
    drag([CGPoint(x: 100, y: 300), CGPoint(x: 700, y: 300)])
    let copyItem = menuItem(#selector(CanvasView.copy(_:)))!, saveItem = menuItem(#selector(CanvasView.saveAs(_:)))!
    check(!canvas.validateMenuItem(copyItem) && canvas.validateMenuItem(saveItem) && saveItem.title == "Save As PNG or PDF…", "File > Save is there for the whole board")
    key("c")
    drag([CGPoint(x: 200, y: 250), CGPoint(x: 400, y: 350)])
    check(canvas.overlay.area == CGRect(x: 200, y: 250, width: 200, height: 100) && canvas.document.nodes.count == 1, "C and dragging chooses an area")
    check(canvas.validateMenuItem(copyItem) && canvas.validateMenuItem(saveItem) && saveItem.title.contains("Area"), "File > Save now means the area")
    wait()
    _ = picture("42-area")
    windowPicture("43-area-window")
    canvas.copy(nil)
    let areaPNG = canvas.pasteboard.data(forType: .png)!, areaRep = NSBitmapImageRep(data: areaPNG)!
    check(abs(Double(areaRep.pixelsWide) / Double(areaRep.pixelsHigh) - 2) < 0.01, "⌘C copies exactly the area")
    let areaMiddle = areaRep.colorAt(x: 5, y: areaRep.pixelsHigh / 2)!, areaTop = areaRep.colorAt(x: 5, y: 5)!
    check(areaMiddle.redComponent > 0.8 && areaMiddle.greenComponent < 0.4 && areaTop.greenComponent > 0.95, "with the line cut off at its edge, on paper")
    check(canvas.exporter!.pdf(dark: false) != nil, "an area can be saved as PDF")
    check(canvas.exportChoices.map(\.title) == ["The chosen area", "Everything (fitted automatically)", "What you see in the window"], "saving offers the area, everything or the window")
    let screen = NSBitmapImageRep(data: canvas.exportChoices[2].exporter.png(dark: false)!)!
    check(abs(screen.pixelsWide - Int(canvas.bounds.width * 2)) <= 1, "the window is saved as sharp as it is shown")
    key("v")
    check(canvas.overlay.area == nil, "another tool forgets the area")
    canvas.saveAs(nil)
    wait(1)
    let savePanel = window.attachedSheet as? NSSavePanel
    let chooseButton = (savePanel?.accessoryView as? NSStackView)?.views.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Choose an Area") }
    check(savePanel != nil && chooseButton != nil, "Save As offers Choose an Area")
    chooseButton?.performClick(nil)
    wait(1)
    check(window.attachedSheet == nil && canvas.state.tool == .area, "Choose an Area closes the dialog and switches to the area tool")
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    key("v")

    // A sticky note, typed, selected and thrown away with the trash button, leaves nothing behind.
    canvas.state.paper = .black
    key("n"); drag([CGPoint(x: 600, y: 450)])
    canvas.editor?.insertText("Note to delete", replacementRange: NSRange(location: 0, length: 0))
    drag([CGPoint(x: 950, y: 120)])
    wait()
    let clean = picture("44-before-note")
    let noteNode = canvas.document.nodes.last!
    let noteBox = canvas.camera.toView(noteNode.bounds)
    key("v"); drag([CGPoint(x: 600, y: 450)])
    check(canvas.selection == [noteNode.id], "a click selects the note")
    wait()
    _ = picture("45-note-selected")
    canvas.delete(nil)
    wait(0.6)
    let after = picture("46-note-deleted")
    var leftovers = 0
    for x in stride(from: Int(noteBox.minX) - 12, to: Int(noteBox.maxX) + 12, by: 2) {
        for y in [Int(noteBox.minY) - 6, Int(noteBox.minY), Int(noteBox.midY), Int(noteBox.maxY), Int(noteBox.maxY) + 6] {
            let c = after.colorAt(x: x * 2, y: y * 2)!, p = clean.colorAt(x: 3, y: 600)!
            if abs(c.redComponent - p.redComponent) > 0.04 { leftovers += 1 }
        }
    }
    check(canvas.document.nodes.count == 1 && leftovers == 0, "a deleted note leaves no border (\(leftovers) pixels)")
    check(canvas.overlay.handles == nil && canvas.state.selection == nil, "and no handles or options of it stay")
    canvas.selection = []

    let pasteItem = menuItem(#selector(CanvasView.paste(_:)))!
    check(pasteItem.keyEquivalent == "v" && pasteItem.keyEquivalentModifierMask == .command && canvas.validateMenuItem(pasteItem), "paste is ⌘V")
    check(NSApp.sendAction(pasteItem.action!, to: canvas, from: pasteItem) && canvas.document.nodes.count == 2, "⌘V pastes a picture from the clipboard")
    if case .picture = canvas.document.nodes[1].item.content { check(true, "as a picture") } else { check(false, "as a picture") }
    canvas.pasteboard.clearContents(); canvas.pasteboard.setString("Hello", forType: .string)
    canvas.paste(nil)
    if case .text(let t) = canvas.document.nodes.last!.item.content { check(t.text == "Hello", "and text as text") } else { check(false, "and text as text") }
    let buttonBar = window.contentView!.subviews[1]
    check(buttonBar.superview?.supplementalTarget(forAction: #selector(CanvasView.paste(_:)), sender: nil) as? CanvasView === canvas, "menu commands find the canvas from the bars, too")

    check(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp) && delegate.windowShouldClose(window) && window.attachedSheet == nil && canvas.document.nodes.count == 3, "without the shortcut, closing quits as usual, without asking")
    check(delegate.shortcut.use(.shiftOptionSpace), "the Mac accepts the global shortcut")
    check(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp) && delegate.windowShouldClose(window), "with it, the app stays ready after closing")
    check(canvas.document.nodes.isEmpty && store.summaries()[0].itemCount == 3, "and waits with an empty board, the old one is saved")
    window.orderOut(nil)
    delegate.newBoard(nil)
    check(window.isVisible, "New Board opens the window again")
    delegate.shortcut.use(.off)
    window.orderOut(nil)
}

do {
    // Trackpad events at uneven times, the hand moving at 1 point per ms: every frame of the screen still moves evenly.
    var moves: [(time: TimeInterval, camera: Camera)] = [(0, Camera())]
    var t = 0.0
    for gap in [8.3, 0.2, 3.5, 13.9, 8.3, 5.1, 9.6, 0.4, 16.2, 8.3, 7.9, 8.6, 4.4, 12.0, 8.3, 8.3, 8.3, 8.3] {
        t += gap
        moves.append((t / 1000, Camera(origin: CGPoint(x: t, y: 0), scale: 1)))
    }
    var shown: [CGFloat] = []
    for frame in 1...14 { shown.append(CanvasView.follow(&moves, at: Double(frame) * 0.00833).origin.x) }
    let steps = zip(shown, shown.dropFirst()).map { $1 - $0 }
    check(steps.allSatisfy { abs($0 - 8.33) < 0.1 }, "moving with uneven trackpad events, every frame moves the same")
    check(CanvasView.follow(&moves, at: 1).origin.x == CGFloat(t) && moves.isEmpty, "and it ends where the trackpad ended")
}

print("Speed")
do {
    func time(_ work: () -> Void) -> Double { let t = Date(); work(); return Date().timeIntervalSince(t) * 1000 }
    var items: [Item] = []
    for _ in 0..<20000 {
        var p = CGPoint(x: .random(in: -8000...8000), y: .random(in: -8000...8000)), angle = Double.random(in: 0...6)
        items.append(line((0..<40).map { _ in
            angle += .random(in: -0.6...0.6); p = p + CGPoint(x: cos(angle) * 8, y: sin(angle) * 8); return p
        }, width: 3).item)
    }
    var doc = Document()
    print("  20,000 strokes: prepare \(Int(time { doc = Document(items: items) })) ms")
    for scale in [1.0, 0.25, 0.08] {
        let cols = 4, rows = 3, size = 512 / scale
        let ms = time {
            DispatchQueue.concurrentPerform(iterations: cols * rows) { i in
                let area = CGRect(x: Double(i % cols - 2) * size, y: Double(i / cols - 1) * size, width: size, height: size)
                _ = TileRenderer.image(of: area, nodes: doc.nodes, scale: scale, ratio: 2, dark: false)
            }
        }
        print("  full screen at \(Int(scale * 100))%: \(Int(ms)) ms")
    }
    // Coloring in: 60 small scribbles, each going back and forth hundreds of times.
    let scribbles = Document(items: (0..<60).map { n in
        let corner = CGPoint(x: Double(n % 10) * 120 - 600, y: Double(n / 10) * 120 - 360)
        return line((0..<800).map { i in
            corner + CGPoint(x: 30 * abs(sin(Double(i) * 0.4)), y: Double(i) * 0.04 + sin(Double(i) * 1.3))
        }, width: 3).item
    })
    let scribbleMs = time {
        DispatchQueue.concurrentPerform(iterations: 12) { i in
            let area = CGRect(x: Double(i % 4 - 2) * 512, y: Double(i / 4 - 1) * 512, width: 512, height: 512)
            _ = TileRenderer.image(of: area, nodes: scribbles.nodes, scale: 1, ratio: 2, dark: false)
        }
    }
    print("  full screen of dense scribbles: \(Int(scribbleMs)) ms")
    print("  one eraser step: \(String(format: "%.1f", time { doc.erase(from: .zero, to: CGPoint(x: 5, y: 5), radius: 10, wholeObjects: false) })) ms")
    var data = Data()
    print("  encode: \(Int(time { data = try! JSONEncoder().encode(items) })) ms, \(data.count / 1_000_000) MB")
    print("  decode: \(Int(time { _ = try! JSONDecoder().decode([Item].self, from: data) })) ms")
}

do {
    // Drag a very large selection.
    let state = AppState(), canvas = CanvasView(state: state)
    canvas.setFrameSize(NSSize(width: 1400, height: 900))
    var items: [Item] = []
    for _ in 0..<5000 {
        let p = CGPoint(x: .random(in: 0...1300), y: .random(in: 0...800))
        items.append(line((0..<30).map { CGPoint(x: p.x + Double($0) * 3, y: p.y + .random(in: 0...20)) }, width: 3).item)
    }
    canvas.show(Document(items: items), camera: Camera())
    canvas.selectAll(nil)
    func event(_ type: NSEvent.EventType, _ x: Double) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 400), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func time(_ work: () -> Void) -> Int { let t = Date(); work(); return Int(Date().timeIntervalSince(t) * 1000) }
    canvas.mouseDown(with: event(.leftMouseDown, 500))
    print("  drag 5,000 selected: start \(time { canvas.mouseDragged(with: event(.leftMouseDragged, 520)) }) ms", terminator: "")
    print(", each step \(time { canvas.mouseDragged(with: event(.leftMouseDragged, 540)) }) ms", terminator: "")
    print(", drop \(time { canvas.mouseUp(with: event(.leftMouseUp, 540)) }) ms")
}

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) FAILED.")
exit(failures == 0 ? 0 : 1)
