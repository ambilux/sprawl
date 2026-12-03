import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// An image on the canvas. The pixels live in their own file, see `ImageLibrary`.
struct Picture: Codable {
    /// Made from the contents, so the same image is only stored once.
    var file: String
    var frame: Frame

    init(file: String, frame: Frame) { self.file = file; self.frame = frame }

    private enum Keys: String, CodingKey { case file, frame }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        file = try c.decode(String.self, forKey: .file)
        frame = try c.decode(Frame.self, forKey: .frame)
        // Never let a damaged or foreign file name point outside the images folder.
        guard ImageLibrary.isValid(file) else {
            throw DecodingError.dataCorruptedError(forKey: .file, in: c, debugDescription: "Bad image name")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(file, forKey: .file)
        try c.encode(frame, forKey: .frame)
    }
}

/// One image: the original bytes, plus smaller versions for drawing that are made when needed.
final class ImageAsset: @unchecked Sendable {
    let name: String
    let data: Data
    /// In pixels, upright.
    let pixelSize: CGSize
    /// How large it wants to be at 100 %.
    let naturalSize: CGSize
    private let source: CGImageSource
    private let lock = NSLock()

    /// Decoded versions of all images together. Old ones are dropped by themselves.
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 500_000_000
        return cache
    }()

    init?(name: String, data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Double, let h = info[kCGImagePropertyPixelHeight] as? Double,
              w >= 1, h >= 1 else { return nil }
        self.name = name
        self.data = data
        self.source = source
        // Photos may be stored sideways with a note on how to turn them.
        let sideways = ((info[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        pixelSize = sideways ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let dpi = max((info[kCGImagePropertyDPIWidth] as? Double) ?? 72, 72)
        naturalSize = CGSize(width: pixelSize.width * 72 / dpi, height: pixelSize.height * 72 / dpi)
    }

    /// The image with at least `width` pixels across, if it has that many. Safe on any thread.
    func image(width: CGFloat) -> CGImage? {
        var level = 0
        while level < 12, pixelSize.width / pow(2, CGFloat(level + 1)) >= width { level += 1 }
        let key = "\(name)@\(level)" as NSString
        if let ready = ImageAsset.cache.object(forKey: key) { return ready }
        lock.lock()
        defer { lock.unlock() }
        if let ready = ImageAsset.cache.object(forKey: key) { return ready }
        let longest = max(pixelSize.width, pixelSize.height) / pow(2, CGFloat(level))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest.rounded(.up))),
        ]
        guard let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Same pixel format as the tiles, so drawing needs no conversion.
        guard let ctx = CGContext(data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return raw }
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        guard let image = ctx.makeImage() else { return raw }
        ImageAsset.cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// All images in use, by file name. Boards keep their own copies on disk.
final class ImageLibrary: @unchecked Sendable {
    static let shared = ImageLibrary()
    private var assets: [String: ImageAsset] = [:]
    private let lock = NSLock()

    subscript(name: String) -> ImageAsset? {
        lock.lock(); defer { lock.unlock() }
        return assets[name]
    }

    static func isValid(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].count == 64 && (1...5).contains(parts[1].count)
            && parts.allSatisfy { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }

    /// Takes in image data of any kind the Mac can read. Returns nil if it isn't an image.
    @discardableResult
    func add(_ data: Data) -> ImageAsset? {
        var data = data
        var type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
        let keep: [UTType] = [.png, .jpeg, .heic, .gif, .webP]
        if type == nil || !keep.contains(type!) {
            guard let png = ImageLibrary.convertToPNG(data) else { return nil }
            data = png
            type = .png
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return register(name: hash + "." + (type!.preferredFilenameExtension ?? "png"), data: data)
    }

    @discardableResult
    func register(name: String, data: Data) -> ImageAsset? {
        if let known = self[name] { return known }
        guard ImageLibrary.isValid(name), let asset = ImageAsset(name: name, data: data) else { return nil }
        lock.lock(); defer { lock.unlock() }
        assets[name] = asset
        return asset
    }

    /// For TIFF, BMP, PDF, SVG and so on.
    private static func convertToPNG(_ data: Data) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = image.representations.map(\.pixelsWide).max() ?? 0
        // Drawings without pixels of their own get twice their size.
        var scale = pixels > 0 ? CGFloat(pixels) / image.size.width : 2
        scale = min(scale, 12000 / max(image.size.width, image.size.height))
        let w = max(1, Int((image.size.width * scale).rounded())), h = max(1, Int((image.size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB) else { return nil }
        rep.size = image.size       // remembers the resolution
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

extension Picture {
    func draw(in ctx: CGContext, fullSize: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: frame.center.x, y: frame.center.y)
        ctx.rotate(by: frame.rotation)
        let rect = CGRect(x: -frame.size.width / 2, y: -frame.size.height / 2, width: frame.size.width, height: frame.size.height)
        let m = ctx.userSpaceToDeviceSpaceTransform
        let asset = ImageLibrary.shared[file]
        let wanted = fullSize ? .infinity : max(frame.size.width * hypot(m.a, m.b),
                                                frame.size.height * hypot(m.c, m.d) * (asset.map { $0.pixelSize.width / $0.pixelSize.height } ?? 1))
        guard let image = asset?.image(width: wanted) else {
            // The file is missing: show where the image was.
            ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.3))
            ctx.fill(rect)
            return
        }
        ctx.interpolationQuality = .medium
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
    }
}

// MARK: Paste and drop

extension CanvasView {
    static let imageTypes: [NSPasteboard.PasteboardType] =
        [.png, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .init(UTType.webP.identifier),
         .init(UTType.gif.identifier), .tiff, .pdf, .init(UTType.svg.identifier)]

    private static func imageFiles(on board: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .pdf)
        }
    }

    /// The images on a pasteboard: files first, otherwise image data.
    static func images(on board: NSPasteboard) -> [ImageAsset] {
        let types = board.types ?? []
        if types.contains(.fileURL) {
            // Data next to a file would only be its icon.
            return imageFiles(on: board).compactMap { try? Data(contentsOf: $0) }.compactMap { ImageLibrary.shared.add($0) }
        }
        // Office apps add a picture of copied text; there the text is what the user wants.
        if types.contains(.rtf), types.contains(.string) { return [] }
        for type in imageTypes where types.contains(type) {
            if let data = board.data(forType: type), let asset = ImageLibrary.shared.add(data) { return [asset] }
        }
        return []
    }

    /// Places images around a canvas point, small enough to fit the window.
    func addImages(_ assets: [ImageAsset], at point: CGPoint) {
        guard drag == nil, !assets.isEmpty else { return }
        let room = CGSize(width: max(bounds.width * 0.6, 50), height: max(bounds.height * 0.6, 50))
        let items = assets.enumerated().map { i, asset in
            let size = asset.naturalSize
            let factor = min(1, room.width / size.width, room.height / size.height) / camera.scale
            var frame = Frame(CGRect(x: 0, y: 0, width: size.width * factor, height: size.height * factor))
            frame.center = point + CGPoint(x: 24, y: 24) * (CGFloat(i) / camera.scale)
            return Item(.picture(Picture(file: asset.name, frame: frame)))
        }
        document.append(items.map(Node.init))
        state.tool = .select
        selection = Set(items.map(\.id))
    }

    func registerForDrops() {
        registerForDraggedTypes([.fileURL] + CanvasView.imageTypes
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard drag == nil else { return [] }
        let board = sender.draggingPasteboard
        if board.types?.contains(.fileURL) == true { return CanvasView.imageFiles(on: board).isEmpty ? [] : .copy }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        commitText()
        let point = camera.toCanvas(convert(sender.draggingLocation, from: nil))
        let board = sender.draggingPasteboard
        let assets = CanvasView.images(on: board)
        if !assets.isEmpty {
            addImages(assets, at: point)
            window?.makeFirstResponder(self)
            return true
        }
        // Browsers often promise a file and only hand it over after the drop.
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty
        else { return false }
        let folder = FileManager.default.temporaryDirectory.appending(path: "sprawl-drop-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        var left = promises.reduce(0) { $0 + max($1.fileTypes.count, 1) }
        for promise in promises {
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                let data = error == nil ? try? Data(contentsOf: url) : nil
                DispatchQueue.main.async { [weak self] in
                    if let data, let asset = ImageLibrary.shared.add(data) { self?.addImages([asset], at: point) }
                    left -= 1
                    if left == 0 { try? FileManager.default.removeItem(at: folder) }
                }
            }
        }
        window?.makeFirstResponder(self)
        return true
    }
}
