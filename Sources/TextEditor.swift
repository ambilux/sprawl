import AppKit

/// The text field shown directly on the canvas while typing.
final class TextEditor: NSTextView {
    private(set) var box: TextBox
    let original: Node?
    private let ownUndo = UndoManager()     // typing has its own undo, separate from the drawing
    private var camera = Camera()
    var onFinish: (() -> Void)?

    override var undoManager: UndoManager? { ownUndo }

    private let storage: NSTextStorage      // a text view made this way doesn't keep its storage alive itself
    private let dark: Bool
    private let startHeight: CGFloat        // notes shrink back to this when text is deleted

    init(box: TextBox, original: Node?, dark: Bool) {
        self.box = box
        self.original = original
        self.dark = dark
        startHeight = box.frame.size.height
        storage = NSTextStorage(string: box.text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1e6, height: 1e6))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        allowsUndo = true
        drawsBackground = false
        textContainerInset = .zero
        isHorizontallyResizable = false
        isVerticallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Matches position and size to the canvas. Rotated text is straight while typing.
    func layout(camera: Camera) {
        self.camera = camera
        if box.note != nil {
            let corner = box.frame.corners[0], size = CGSize(width: box.frame.size.width, height: startHeight)
            box.frame.size = size
            box.frame.center = corner
            box.frame.center = box.frame.toCanvas(CGPoint(x: size.width / 2, y: size.height / 2))
        }
        box = box.with(text: string)
        let fontSize = box.fontSize * camera.scale
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = TextLayout.lineHeight(fontSize)
        paragraph.maximumLineHeight = TextLayout.lineHeight(fontSize)
        let color = NSColor(cgColor: box.textColor(dark: dark)) ?? .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: color, .paragraphStyle: paragraph,
        ]
        typingAttributes = attributes
        insertionPointColor = color
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        let size = box.frame.size
        if let note = box.note {
            drawsBackground = true
            backgroundColor = NSColor(cgColor: note.cgColor(dark: dark)) ?? .white
            let padding = TextBox.notePadding * fontSize
            textContainerInset = NSSize(width: padding, height: padding)
            textContainer?.size = NSSize(width: box.noteTextSize.width * camera.scale, height: 1e6)
            frame = CGRect(origin: camera.toView(box.frame.corners[0]), size: CGSize(width: size.width * camera.scale, height: size.height * camera.scale))
            return
        }
        frame = CGRect(origin: camera.toView(box.frame.corners[0]),
                       size: CGSize(width: size.width * camera.scale + fontSize + 4, height: size.height * camera.scale + 4))
    }

    override func didChangeText() {
        super.didChangeText()
        layout(camera: camera)
    }

    func restyle(_ change: Item.StyleChange, camera: Camera) {
        switch change {
        case .color(let color?): if box.note == nil { box.color = color } else { box.note = color }
        case .fontSize(let size): box.fontSize = size / camera.scale
        default: return
        }
        layout(camera: camera)
    }

    override func cancelOperation(_ sender: Any?) { onFinish?() }      // escape
}

extension CanvasView {
    func startText(at p: CGPoint) {
        if let hit = document.nodes.last(where: { $0.isHit(by: p, tolerance: 0) }), case .text = hit.item.content {
            editText(hit, at: p)
            return
        }
        let fontSize = state.style.fontSize / camera.scale
        // The click marks the middle of the first line.
        let corner = CGPoint(x: p.x, y: p.y - TextLayout.lineHeight(fontSize) / 2)
        open(TextEditor(box: TextBox(text: "", fontSize: fontSize, color: state.style.textColor, topLeft: corner),
                        original: nil, dark: overlay.dark))
    }

    func editText(_ node: Node, at point: CGPoint? = nil) {
        guard case .text(let box) = node.item.content else { return }
        selection = [node.id]
        tiles.hide([node])
        let editor = TextEditor(box: box, original: node, dark: overlay.dark)
        open(editor)
        if let point {
            let local = box.frame.toLocal(point)
            let inEditor = CGPoint(x: (local.x + box.frame.size.width / 2) * camera.scale,
                                   y: (local.y + box.frame.size.height / 2) * camera.scale)
            let index = editor.characterIndexForInsertion(at: inEditor)
            editor.setSelectedRange(NSRange(location: index, length: 0))
        } else {
            editor.selectAll(nil)
        }
    }

    func open(_ editor: TextEditor) {
        self.editor = editor
        editor.onFinish = { [weak self] in
            self?.commitText()
            self?.state.tool = .select
        }
        addSubview(editor)
        editor.layout(camera: camera)
        window?.makeFirstResponder(editor)
        updateSelectionOverlay()
    }

    /// Turns what was typed into an object on the canvas.
    func commitText() {
        guard let editor else { return }
        let box = editor.box.with(text: editor.string)
        let isEmpty = editor.box.note == nil && editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        editor.onFinish = nil
        if let original = editor.original {
            if isEmpty {
                tiles.unhide()
                document.delete([original.id])
            } else if case .text(let old) = original.item.content, old.text == box.text, old.color == box.color, old.note == box.note, old.fontSize == box.fontSize {
                tiles.unhide([original])
            } else {
                tiles.unhide()
                document.update([original.id]) { Item(id: $0.id, .text(box)) }
            }
        } else if !isEmpty {
            document.append([Node(Item(.text(box)))])
        }
        self.editor = nil       // after the change, so the overlay bridges the gap until the tiles are ready
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        updateSelectionOverlay()
    }
}
