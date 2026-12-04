import AppKit
import UniformTypeIdentifiers

/// Turns a part of the canvas into a PNG or PDF, looking exactly like it does there (without the grid).
struct Exporter {
    var nodes: [Node]
    var area: CGRect
    /// Pixels and PDF points per canvas unit.
    var pngScale: CGFloat
    var pdfScale: CGFloat

    /// Any part of the canvas.
    init(nodes: [Node], area: CGRect) {
        self.nodes = nodes
        self.area = area
        let longest = max(area.width, area.height)
        // Twice the canvas size, but never tiny and never bigger than 8,000 pixels.
        pngScale = min(max(2, 1500 / longest), 8000 / longest)
        // PDF pages have size limits, so very small and very large drawings are scaled.
        pdfScale = min(max(1, 400 / longest), 10000 / longest)
    }

    /// Some objects with a little space around them.
    init?(_ nodes: [Node]) {
        guard !nodes.isEmpty else { return nil }
        let box = nodes.reduce(CGRect.null) { $0.union($1.bounds) }
        let margin = max(min(max(box.width, box.height) * 0.04, 40), 0.5)
        self.init(nodes: nodes, area: box.insetBy(dx: -margin, dy: -margin))
    }

    /// A whole page in exactly its own size.
    init(_ nodes: [Node], page: Page) {
        self.nodes = nodes
        area = page.rect
        pngScale = 1
        pdfScale = 72 / page.dpi
    }

    func png(dark: Bool) -> Data? {
        guard let image = TileRenderer.image(of: area, nodes: nodes, scale: pngScale, ratio: 1, dark: dark, page: area) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    func pdf(dark: Bool) -> Data? {
        var page = CGRect(x: 0, y: 0, width: area.width * pdfScale, height: area.height * pdfScale)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &page, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(TileRenderer.background(dark: dark))
        ctx.fill(page)
        ctx.clip(to: page)
        ctx.translateBy(x: 0, y: page.height)
        ctx.scaleBy(x: pdfScale, y: -pdfScale)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        for node in nodes where node.bounds.intersects(area) { node.draw(in: ctx, dark: dark, minWidth: 0, pixels: pdfScale * 8, fullImages: true) }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}

/// A button that keeps its own action, so it still works when nothing else holds on to it (as in a save panel).
private final class ActionButton: NSButton {
    private var run: () -> Void = {}

    convenience init(title: String, run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run
        target = self
        action = #selector(clicked(_:))
    }

    @objc private func clicked(_ sender: Any?) { run() }
}

extension CanvasView {
    /// What can be saved right now, the most likely wish first.
    var exportChoices: [(title: String, exporter: Exporter)] {
        var choices: [(String, Exporter)] = []
        if let area = overlay.area { choices.append(("The chosen area", Exporter(nodes: document.nodes, area: area))) }
        if let selected = Exporter(selectedNodes) { choices.append(("The selected objects", selected)) }
        if let page {
            choices.append(("The whole page", Exporter(document.nodes, page: page)))
        } else if let everything = Exporter(document.nodes) {
            choices.append(("Everything (fitted automatically)", everything))
        }
        let visible = camera.toCanvas(bounds).intersection(page?.rect ?? .infinite)
        if !visible.isEmpty {
            // Just as sharp as on the screen.
            var window = Exporter(nodes: document.nodes, area: visible)
            window.pngScale = min(camera.scale * (self.window?.backingScaleFactor ?? 2), 8000 / max(visible.width, visible.height))
            window.pdfScale = camera.scale
            choices.append(("What you see in the window", window))
        }
        return choices
    }

    var exporter: Exporter? { exportChoices.first?.exporter }
    var canExport: Bool { !exportChoices.isEmpty }

    @objc func saveAs(_ sender: Any?) {
        commitText()
        let choices = exportChoices
        guard !choices.isEmpty, let window else { NSSound.beep(); return }
        let dark = overlay.dark
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .pdf]
        panel.showsContentTypes = true          // lets the user choose PNG or PDF
        panel.nameFieldStringValue = window.title.isEmpty ? "Drawing" : window.title
        panel.canCreateDirectories = true

        // What to save: a menu of the choices, or drawing a new area by hand.
        let what = NSPopUpButton(frame: .zero, pullsDown: false)
        what.addItems(withTitles: choices.map(\.title))
        what.setAccessibilityLabel("What to save")
        var wantsArea = false
        let button = ActionButton(title: "Choose an Area…") { [weak panel] in
            wantsArea = true
            panel?.cancel(nil)      // closes the panel the way its own Cancel button does
        }
        let row = NSStackView(views: [NSTextField(labelWithString: "Save:"), what, button])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = row

        panel.beginSheetModal(for: window) { [weak self] response in
            if wantsArea {
                self?.state.tool = .area
                self?.state.show(message: "Drag over the area you want, then press ⌘S")
                return
            }
            guard response == .OK, let url = panel.url else { return }
            let exporter = choices[max(what.indexOfSelectedItem, 0)].exporter
            let data = url.pathExtension.lowercased() == "pdf" ? exporter.pdf(dark: dark) : exporter.png(dark: dark)
            do {
                guard let data else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    @objc func copyAsImage(_ sender: Any?) {
        commitText()
        guard let data = exporter?.png(dark: overlay.dark) else { NSSound.beep(); return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
        state.show(message: "Copied as an image")
    }
}
