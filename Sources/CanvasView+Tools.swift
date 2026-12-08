import AppKit

/// Sticky notes, paint bucket and eyedropper.
extension CanvasView {
    // MARK: Sticky notes

    func startNote(at p: CGPoint) {
        if let hit = document.nodes.last(where: { $0.isHit(by: p, tolerance: 0) }), case .text(let box) = hit.item.content, box.note != nil {
            editText(hit, at: p)
            return
        }
        let unit = 1 / camera.scale
        let box = TextBox(note: state.noteColor, fontSize: 18 * unit, center: p, side: 180 * unit)
        open(TextEditor(box: box, original: nil, dark: overlay.dark))
    }

    // MARK: Paint bucket

    func fill(at p: CGPoint) {
        let color = state.bucketColor
        var nodes = document.nodes
        if let page {
            // The edges of the page hold the paint, too. Last in the list, so no positions change.
            let r = page.rect.insetBy(dx: -1 / camera.scale, dy: -1 / camera.scale)
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            nodes.append(Node(Item(.stroke(Stroke(points: corners + [corners[0]], width: 1 / camera.scale, color: .ink, isStraight: true)))))
        }
        switch Filler.fill(at: p, color: color, nodes: nodes, view: camera.toCanvas(bounds), scale: camera.scale) {
        case .recolor(let node, let change):
            document.stopMerging()
            document.update([node.id]) { $0.restyled(change) }
        case .add(let area, let index):
            document.insert(Node(Item(.area(area))), at: index)
        case .open:
            state.show(message: "This area is not closed. Close the outline, or zoom out if it is larger than the window.")
        }
    }

    // MARK: Eyedropper

    /// The color seen at this spot, without the grid.
    func color(at p: CGPoint) -> InkColor {
        let side = 1 / camera.scale
        let spot = CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side)
        let paper = TileRenderer.background(dark: overlay.dark)
        func same(_ a: [CGFloat], _ b: CGColor) -> Bool { zip(a, b.components ?? []).allSatisfy { abs($0 - $1) < 0.012 } }
        var rgb = Array((paper.components ?? [1, 1, 1, 1]).prefix(3))
        if let image = TileRenderer.image(of: spot, nodes: document.nodes, scale: camera.scale, ratio: 1, dark: overlay.dark),
           let data = image.dataProvider?.data as Data?, data.count >= 4 {
            rgb = [data[2], data[1], data[0]].map { CGFloat($0) / 255 }     // stored as blue, green, red
        }
        // Ink stays ink, so it still adapts to light and dark paper.
        if same(rgb, InkColor.ink.cgColor(dark: overlay.dark)) { return .ink }
        return InkColor(r: rgb[0], g: rgb[1], b: rgb[2])
    }

    func pickColor(at p: CGPoint) {
        state.finishEyedropper(with: isOnPage(p) ? color(at: p) : nil)
    }

    /// A ring in the color under the mouse.
    func eyedropperCursor(at p: CGPoint) -> NSCursor {
        let color = NSColor(cgColor: color(at: p).cgColor(dark: overlay.dark)) ?? .black
        let image = NSImage(size: NSSize(width: 44, height: 44), flipped: false) { rect in
            func ring(_ inset: CGFloat, _ width: CGFloat, _ color: NSColor) {
                let path = NSBezierPath(ovalIn: rect.insetBy(dx: inset, dy: inset))
                path.lineWidth = width
                color.setStroke()
                path.stroke()
            }
            ring(7, 12, .black.withAlphaComponent(0.4))
            ring(7, 11, .white)
            ring(7, 8, color)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 21, y: 21, width: 2, height: 2)).fill()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 22, y: 22))
    }
}
