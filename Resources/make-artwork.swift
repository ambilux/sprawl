import AppKit

// Draws the app icon and the banner for GitHub, without any fonts, symbols or pictures made by others.
// Only needed when they should change:
//   swiftc Resources/make-artwork.swift -o build.noindex/make-artwork && build.noindex/make-artwork Resources

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

func canvas(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func png(_ ctx: CGContext) -> Data { clean(NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!) }

/// Keeps only the parts of a PNG that hold the picture itself, no metadata.
func clean(_ png: Data) -> Data {
    let keep: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "IDAT", "IEND"]
    let bytes = [UInt8](png)
    var out = Data(bytes.prefix(8)), i = 8
    while i + 12 <= bytes.count {
        let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        let kind = String(bytes: bytes[(i + 4)..<(i + 8)], encoding: .ascii) ?? ""
        if keep.contains(kind) { out.append(contentsOf: bytes[i..<(i + 12 + length)]) }
        i += 12 + length
    }
    return out
}

let chalk = color(0.93, 0.92, 0.9)
let graphite = color(0.17, 0.17, 0.19)
let accent = color(0.89, 0.47, 0.27)

/// Black or white paper, like the app's, with a grid of dots.
func paper(_ ctx: CGContext, _ rect: CGRect, spacing: CGFloat, dot: CGFloat, dark: Bool) {
    let colors = dark ? [color(0.16, 0.16, 0.17), color(0.09, 0.09, 0.1)] : [color(0.995, 0.99, 0.975), color(0.94, 0.93, 0.905)]
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.minX, y: rect.minY), options: [])
    guard dot > 0 else { return }
    ctx.setFillColor(dark ? color(1, 1, 1, 0.13) : color(0.35, 0.33, 0.3, 0.2))
    for x in stride(from: rect.minX + spacing / 2, to: rect.maxX, by: spacing) {
        for y in stride(from: rect.minY + spacing / 2, to: rect.maxY, by: spacing) {
            ctx.fillEllipse(in: CGRect(x: x - dot, y: y - dot, width: 2 * dot, height: 2 * dot))
        }
    }
}

/// One line of ink: light on black paper, graphite on white.
func ink(_ ctx: CGContext, _ points: [CGPoint], width: CGFloat, dark: Bool) {
    let path = CGMutablePath()
    path.addLines(between: points)
    ctx.addPath(path)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(width)
    ctx.setStrokeColor(dark ? chalk : graphite)
    ctx.strokePath()
}

/// A small round mark in the accent color, like the tip of a pen resting on the line.
func dot(_ ctx: CGContext, at p: CGPoint, radius: CGFloat) {
    ctx.setFillColor(accent)
    ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
}

/// One loop, running from far left to far right.
func loop(center: CGPoint, size: CGFloat, reach: Double, steps: Int = 400) -> [CGPoint] {
    (0...steps).map { i in
        let t = (Double(i) / Double(steps) * 2 - 1) * reach
        let x: Double = 0.42 * t - 1.02 * sin(t)
        let y: Double = 0.07 * t + 0.64 * cos(t)
        return CGPoint(x: center.x + size * x, y: center.y + size * y)
    }
}

// MARK: Icon

func icon(_ pixels: Int) -> Data {
    let ctx = canvas(pixels, pixels), k = CGFloat(pixels) / 1024
    ctx.scaleBy(x: k, y: k)
    // The shape and size macOS uses for icons.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: color(0, 0, 0, 0.3))
    ctx.setFillColor(color(1, 1, 1))
    ctx.addPath(shape)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.clip()
    paper(ctx, body, spacing: 103, dot: pixels >= 64 ? 7 : 0, dark: false)     // white, so it stands out in the Dock
    // The line ends on the paper, where the pen still rests.
    let line = Array(loop(center: CGPoint(x: 512, y: 480), size: 330, reach: 3.9).prefix(345))
    ink(ctx, line, width: pixels >= 64 ? 46 : 64, dark: false)
    dot(ctx, at: line[line.count - 1], radius: pixels >= 64 ? 44 : 60)
    return png(ctx)
}

// MARK: Banner

/// The name in letters of our own, as lines. Small letters are 100 high.
func lettering() -> CGPath {
    let p = CGMutablePath()
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    func line(_ points: [CGPoint]) { p.move(to: points[0]); points.dropFirst().forEach { p.addLine(to: $0) } }
    func circle(_ x: CGFloat) { p.addEllipse(in: CGRect(x: x, y: 0, width: 88, height: 100)) }
    // S
    p.move(to: at(84, 124))
    p.addCurve(to: at(46, 150), control1: at(78, 141), control2: at(64, 150))
    p.addCurve(to: at(6, 113), control1: at(22, 150), control2: at(6, 135))
    p.addCurve(to: at(46, 77), control1: at(6, 89), control2: at(26, 83))
    p.addCurve(to: at(88, 38), control1: at(68, 71), control2: at(88, 63))
    p.addCurve(to: at(46, 0), control1: at(88, 14), control2: at(70, 0))
    p.addCurve(to: at(2, 28), control1: at(24, 0), control2: at(8, 11))
    // p
    line([at(130, 100), at(130, -48)]); circle(130)
    // r
    line([at(262, 100), at(262, 0)])
    p.move(to: at(262, 56))
    p.addCurve(to: at(314, 98), control1: at(264, 84), control2: at(284, 102))
    // a
    circle(338); line([at(426, 100), at(426, 0)])
    // w
    line([at(466, 100), at(496, 0), at(530, 92), at(564, 0), at(594, 100)])
    // l
    line([at(636, 152), at(636, 0)])
    return p
}

/// A short line in smaller letters of the same kind. Small letters are 100 high, tall ones 150.
func smallLettering(_ text: String) -> CGPath {
    let p = CGMutablePath()
    var x: CGFloat = 0
    func at(_ dx: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y) }
    func line(_ points: [CGPoint]) { p.move(to: points[0]); points.dropFirst().forEach { p.addLine(to: $0) } }
    func circle() { p.addEllipse(in: CGRect(x: x, y: 0, width: 88, height: 100)) }
    func arch(from dx: CGFloat) {       // the round top of n, h and m
        p.move(to: at(dx, 60))
        p.addCurve(to: at(dx + 40, 100), control1: at(dx, 88), control2: at(dx + 16, 100))
        p.addCurve(to: at(dx + 80, 60), control1: at(dx + 64, 100), control2: at(dx + 80, 88))
        p.addLine(to: at(dx + 80, 0))
    }
    for letter in text {
        let width: CGFloat
        switch letter {
        case "a": circle(); line([at(88, 100), at(88, 0)]); width = 88
        case "c":
            let open = CGMutablePath()      // its own piece, so it doesn't join the letter before
            open.addArc(center: .zero, radius: 50, startAngle: 0.8, endAngle: 2 * .pi - 0.8, clockwise: false,
                        transform: CGAffineTransform(translationX: x + 46, y: 50).scaledBy(x: 0.92, y: 1))
            p.addPath(open)
            width = 84
        case "d": circle(); line([at(88, 150), at(88, 0)]); width = 88
        case "e":
            p.move(to: at(2, 52)); p.addLine(to: at(88, 52))
            p.addCurve(to: at(44, 100), control1: at(88, 82), control2: at(70, 100))
            p.addCurve(to: at(0, 50), control1: at(18, 100), control2: at(0, 78))
            p.addCurve(to: at(44, 0), control1: at(0, 22), control2: at(18, 0))
            p.addCurve(to: at(84, 20), control1: at(62, 0), control2: at(76, 8))
            width = 88
        case "f":
            p.move(to: at(58, 140))
            p.addCurve(to: at(32, 150), control1: at(52, 147), control2: at(44, 150))
            p.addCurve(to: at(10, 124), control1: at(18, 150), control2: at(10, 140))
            p.addLine(to: at(10, 0))
            line([at(-8, 100), at(44, 100)]); width = 52
        case "g":
            circle()
            p.move(to: at(88, 100)); p.addLine(to: at(88, -6))
            p.addCurve(to: at(44, -48), control1: at(88, -34), control2: at(70, -48))
            p.addCurve(to: at(4, -28), control1: at(24, -48), control2: at(10, -40))
            width = 88
        case "h": line([at(0, 150), at(0, 0)]); arch(from: 0); width = 80
        case "i": line([at(0, 100), at(0, 0)]); line([at(0, 140), at(0, 140.5)]); width = 0
        case "l": line([at(0, 150), at(0, 0)]); width = 0
        case "m": line([at(0, 100), at(0, 0)]); arch(from: 0); arch(from: 80); width = 160
        case "n": line([at(0, 100), at(0, 0)]); arch(from: 0); width = 80
        case "o": circle(); width = 88
        case "p": line([at(0, 100), at(0, -48)]); circle(); width = 88
        case "r":
            line([at(0, 100), at(0, 0)])
            p.move(to: at(0, 56)); p.addCurve(to: at(52, 98), control1: at(2, 84), control2: at(22, 102))
            width = 52
        case "s":       // the big S of the name, made lower and narrower
            func q(_ a: CGFloat, _ b: CGFloat) -> CGPoint { at(a * 0.8, b * 2 / 3) }
            p.move(to: q(84, 124))
            p.addCurve(to: q(46, 150), control1: q(78, 141), control2: q(64, 150))
            p.addCurve(to: q(6, 113), control1: q(22, 150), control2: q(6, 135))
            p.addCurve(to: q(46, 77), control1: q(6, 89), control2: q(26, 83))
            p.addCurve(to: q(88, 38), control1: q(68, 71), control2: q(88, 63))
            p.addCurve(to: q(46, 0), control1: q(88, 14), control2: q(70, 0))
            p.addCurve(to: q(2, 28), control1: q(24, 0), control2: q(8, 11))
            width = 72
        case "t":
            p.move(to: at(14, 140)); p.addLine(to: at(14, 18))
            p.addCurve(to: at(44, 0), control1: at(14, 4), control2: at(26, 0))
            line([at(-6, 100), at(44, 100)]); width = 44
        case "w": line([at(0, 100), at(30, 0), at(64, 92), at(98, 0), at(128, 100)]); width = 128
        case "M": line([at(0, 0), at(0, 150), at(60, 44), at(120, 150), at(120, 0)]); width = 120
        default: width = 30         // a space, together with the gaps around it
        }
        x += width + 30
    }
    return p
}

func banner() -> Data {
    let ctx = canvas(1280, 640)     // what GitHub recommends
    let all = CGRect(x: 0, y: 0, width: 1280, height: 640)
    paper(ctx, all, spacing: 40, dot: 2, dark: true)
    // The line of the icon, let loose: one big loop on the left, then under the name and out again.
    var points = Array(loop(center: CGPoint(x: 265, y: 330), size: 200, reach: 3.9).prefix(322))
    let last = points[points.count - 1], before = points[points.count - 8]
    let direction = CGPoint(x: (last.x - before.x) * 12, y: (last.y - before.y) * 12)
    let end = CGPoint(x: 1330, y: 260)
    let c1 = CGPoint(x: last.x + direction.x, y: last.y + direction.y), c2 = CGPoint(x: 1040, y: 60)
    for i in 1...400 {
        let t = CGFloat(i) / 400, u = 1 - t
        let x = u * u * u * last.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * end.x
        let y = u * u * u * last.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * end.y
        points.append(CGPoint(x: x, y: y))
    }
    ink(ctx, points, width: 16, dark: true)

    ctx.saveGState()
    ctx.translateBy(x: 540, y: 360)
    ctx.scaleBy(x: 0.92, y: 0.92)
    ctx.addPath(lettering())
    ctx.setLineWidth(17)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(chalk)
    ctx.strokePath()
    ctx.restoreGState()
    dot(ctx, at: CGPoint(x: 540 + 0.92 * 688, y: 360 + 0.92 * 10), radius: 10)     // the name ends where the pen rests

    // What it is, in a quieter voice.
    ctx.saveGState()
    ctx.translateBy(x: 546, y: 262)
    ctx.scaleBy(x: 0.215, y: 0.215)
    ctx.addPath(smallLettering("a simple drawing app for the Mac"))
    ctx.setLineWidth(24)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(color(0.62, 0.615, 0.6))     // solid, so the dots stay behind it
    ctx.strokePath()
    ctx.restoreGState()
    return png(ctx)
}

let target = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources", isDirectory: true)
try banner().write(to: target.appending(path: "banner.png"))
let folder = FileManager.default.temporaryDirectory.appending(path: "sprawl-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try icon(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try icon(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", folder.path, "-o", target.appending(path: "AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: folder)
exit(tool.terminationStatus)
