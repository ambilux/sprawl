import AppKit

// Makes the screenshots for the README with the real app code, in a temporary data folder.
// Everything is drawn by this file, nothing comes from your own boards or your screen.
// Run ./screenshots.sh, which writes them into Resources.

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources", isDirectory: true)
let root = FileManager.default.temporaryDirectory.appending(path: "sprawl-shots-\(UUID().uuidString)")
setenv("SPRAWL_DATA_DIR", root.path, 1)
defer { try? FileManager.default.removeItem(at: root) }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func wait(_ seconds: Double = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

let delegate = AppDelegate()
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
let window = app.windows.last { $0.contentView?.subviews.first is CanvasView }!
let canvas = window.contentView!.subviews.first as! CanvasView
let state = canvas.state
window.setContentSize(NSSize(width: 1200, height: 760))
window.center()
wait()

func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
func drag(_ points: [CGPoint]) {
    canvas.mouseDown(with: mouse(.leftMouseDown, points[0]))
    points.dropFirst().forEach { canvas.mouseDragged(with: mouse(.leftMouseDragged, $0)) }
    canvas.mouseUp(with: mouse(.leftMouseUp, points.last!))
}
func click(_ x: CGFloat, _ y: CGFloat) { drag([CGPoint(x: x, y: y)]) }
func pick(_ key: String) { _ = state.pick(key: key) }

/// A line as a hand would draw it: through the given points, a little unsteady.
var seed: UInt64 = 7
func wobble() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407        // the same every time
    return CGFloat(Double(seed >> 33) / Double(1 << 31) - 0.5) * 1.2
}
func hand(_ points: [CGPoint], steps: Int = 14) -> [CGPoint] {
    var out: [CGPoint] = []
    for (a, b) in zip(points, points.dropFirst()) {
        for i in 0..<steps {
            let t = CGFloat(i) / CGFloat(steps)
            out.append(CGPoint(x: a.x + (b.x - a.x) * t + wobble(), y: a.y + (b.y - a.y) * t + wobble()))
        }
    }
    out.append(points.last!)
    return out
}
func arc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, from: Double, to: Double) -> [CGPoint] {
    (0...48).map { i in
        let a = from + (to - from) * Double(i) / 48
        return CGPoint(x: cx + r * cos(a) + wobble(), y: cy + r * sin(a) + wobble())
    }
}
func type(_ text: String, at x: CGFloat, _ y: CGFloat) {
    click(x, y)
    canvas.editor?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    canvas.commitText()
}

/// The window's content as it draws itself, written without any metadata.
func save(_ name: String) {
    wait(0.6)
    let view = window.contentView!
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    // Rounded corners, a fine edge and a soft shadow, like a window on the Mac, around a clear background.
    let scale = CGFloat(rep.pixelsWide) / view.bounds.width, margin = 40 * scale, radius = 26 * scale
    let size = CGSize(width: CGFloat(rep.pixelsWide) + 2 * margin, height: CGFloat(rep.pixelsHigh) + 2 * margin)
    let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let body = CGRect(x: margin, y: margin, width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 30 * scale, color: CGColor(gray: 0, alpha: 0.28))
    ctx.addPath(shape); ctx.setFillColor(CGColor(gray: 0.5, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.draw(rep.cgImage!, in: body)
    ctx.restoreGState()
    ctx.addPath(shape); ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.35)); ctx.setLineWidth(1 * scale); ctx.strokePath()
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    try! clean(png).write(to: output.appending(path: name))
    print("Saved \(name)")
}

/// Keeps only the parts of a PNG that hold the picture itself.
func clean(_ png: Data) -> Data {
    let keep: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "IDAT", "IEND"]
    var out = png.prefix(8), i = 8
    let bytes = [UInt8](png)
    while i + 12 <= bytes.count {
        let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        let kind = String(bytes: bytes[(i + 4)..<(i + 8)], encoding: .ascii) ?? ""
        if keep.contains(kind) { out.append(contentsOf: bytes[i..<(i + 12 + length)]) }
        i += 12 + length
    }
    return Data(out)
}

// MARK: Black paper: a sketch with notes

state.paper = .black
state.grid = .none
state.style = Style()
wait()

pick("t"); state.style.fontSize = 34
type("Weekend by the lake", at: 110, 110)
pick("m"); state.style.penWidths["marker"] = 6; pick("4")
drag(hand([CGPoint(x: 112, y: 146), CGPoint(x: 395, y: 143)], steps: 30))

// Mountains, the sun and the water.
pick("p"); state.style.penWidths["pen"] = 3; pick("1")
drag(hand([CGPoint(x: 110, y: 470), CGPoint(x: 230, y: 300), CGPoint(x: 300, y: 390), CGPoint(x: 400, y: 250),
           CGPoint(x: 520, y: 420), CGPoint(x: 580, y: 360), CGPoint(x: 660, y: 470)]))
drag(hand([CGPoint(x: 205, y: 335), CGPoint(x: 228, y: 352), CGPoint(x: 250, y: 330)], steps: 6))
drag(hand([CGPoint(x: 372, y: 290), CGPoint(x: 400, y: 312), CGPoint(x: 428, y: 288)], steps: 6))
pick("4")
drag(arc(560, 250, 38, from: 0, to: 2 * .pi + 0.2))
pick("7"); state.style.penWidths["pen"] = 4
for (y, x0, x1) in [(505.0, 150.0, 330.0), (532.0, 260.0, 470.0), (559.0, 380.0, 600.0)] {
    var wave: [CGPoint] = []
    for i in 0...40 {
        let x = x0 + (x1 - x0) * Double(i) / 40
        wave.append(CGPoint(x: x, y: y + 6 * sin(Double(i) / 40 * 4 * .pi)))
    }
    drag(wave)
}

// A frame around the sketch, and notes beside it.
pick("o"); state.style.shape = .roundedRectangle; pick("2"); state.style.shapeWidth = 2
drag([CGPoint(x: 80, y: 200), CGPoint(x: 690, y: 600)])
pick("n"); state.style.fontSize = 22
state.style.noteColor = Style.notePalette[0].color
type("Pack the small sketchbook and a warm jacket", at: 860, 190)
state.style.noteColor = Style.notePalette[5].color
type("Leave early, the light is best before nine", at: 930, 420)
pick("a"); pick("2"); state.style.shapeWidth = 3
drag([CGPoint(x: 850, y: 300), CGPoint(x: 720, y: 360)])
pick("p")
save("screenshot-black.png")

// MARK: White paper with a grid: a plan

delegate.newBoard(nil)
wait()
state.paper = .white
state.grid = .dots
state.style = Style()
wait()

func box(_ text: String, _ x: CGFloat, _ y: CGFloat, fill: Int) {
    state.style.shape = .roundedRectangle; state.tool = .shape
    state.style.border = Style.palette[0].color; state.style.fill = Style.notePalette[fill].color
    drag([CGPoint(x: x, y: y), CGPoint(x: x + 230, y: y + 80)])
    pick("t"); state.style.fontSize = 22
    type(text, at: x + 28, y + 40)
}
pick("t"); state.style.fontSize = 34
type("Garden plan", at: 110, 110)
box("Clear the bed", 100, 190, fill: 6)
box("Plant tomatoes", 470, 190, fill: 5)
box("Water each evening", 840, 190, fill: 4)
pick("a"); state.style.shapeWidth = 3; pick("1")
drag([CGPoint(x: 345, y: 230), CGPoint(x: 455, y: 230)])
drag([CGPoint(x: 715, y: 230), CGPoint(x: 825, y: 230)])
pick("n"); state.style.fontSize = 20; state.style.noteColor = Style.notePalette[3].color
type("Ask next door for seeds", at: 160, 400)

// A quick drawing of the bed, then select it to show the handles.
pick("p"); state.style.penWidths["pen"] = 3; pick("6")
for x in stride(from: 520.0, through: 760.0, by: 60) {
    drag(hand([CGPoint(x: x, y: 560), CGPoint(x: x + 4, y: 470)], steps: 10))
    drag(arc(x + 4, 450, 20, from: 0, to: 2 * .pi + 0.2))
}
state.style.penWidths["pen"] = 4; state.color = Style.palette[10].color
drag(hand([CGPoint(x: 480, y: 566), CGPoint(x: 820, y: 562)], steps: 30))
pick("v")
drag([CGPoint(x: 460, y: 400), CGPoint(x: 840, y: 600)])
save("screenshot-white.png")

try? FileManager.default.removeItem(at: root)
exit(0)
