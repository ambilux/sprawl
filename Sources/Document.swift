import CoreGraphics
import Foundation

/// One reversible change. Removed positions refer to the list before, inserted ones to the list after.
struct Edit {
    var removed: [(index: Int, node: Node)] = []
    var inserted: [(index: Int, node: Node)] = []

    var inverse: Edit { Edit(removed: inserted, inserted: removed) }
    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }
    var dirtyRects: [CGRect] { removed.map(\.node.bounds) + inserted.map(\.node.bounds) }
}

/// Everything on one board, back to front, with unlimited undo.
final class Document {
    private(set) var nodes: [Node]
    private var undoStack: [[Edit]] = []
    private var redoStack: [[Edit]] = []
    private var group: [Edit]?
    private var mergeKey: String?

    /// Called after every change, including undo and redo.
    var onChange: ((Edit) -> Void)?

    init(items: [Item] = []) {
        nodes = items.map(Node.init)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var contentBounds: CGRect? {
        nodes.isEmpty ? nil : nodes.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    // MARK: Changing

    func append(_ newNodes: [Node]) {
        perform(Edit(inserted: newNodes.enumerated().map { (nodes.count + $0.offset, $0.element) }))
    }

    func insert(_ node: Node, at index: Int) {
        perform(Edit(inserted: [(index, node)]))
    }

    /// Replaces nodes (by position) with zero or more others, keeping their place in the stack.
    func replace(_ changes: [Int: [Node]]) {
        guard !changes.isEmpty else { return }
        var edit = Edit()
        var shift = 0
        for index in changes.keys.sorted() {
            let new = changes[index]!
            edit.removed.append((index, nodes[index]))
            for (k, node) in new.enumerated() { edit.inserted.append((index + shift + k, node)) }
            shift += new.count - 1
        }
        perform(edit)
    }

    /// All changes until `endGroup` become a single undo step.
    func beginGroup() { group = group ?? [] }

    func endGroup() {
        if let edits = group, !edits.isEmpty { undoStack.append(edits); redoStack = [] }
        group = nil
    }

    /// Edits with the same `merging` key in a row (dragging a slider, say) become one undo step.
    private func perform(_ edit: Edit, merging key: String? = nil) {
        guard !edit.isEmpty else { return }
        if group != nil {
            group!.append(edit)
        } else if let key, key == mergeKey, !undoStack.isEmpty {
            undoStack[undoStack.count - 1].append(edit)
        } else {
            undoStack.append([edit])
            redoStack = []
        }
        mergeKey = key
        apply(edit)
    }

    func stopMerging() { mergeKey = nil }

    // MARK: Working on a selection

    /// Changes the given objects; `change` returns nil to leave one as it is.
    func update(_ ids: Set<UUID>, merging key: String? = nil, _ change: (Item) -> Item?) {
        var edit = Edit()
        for (index, node) in nodes.enumerated() where ids.contains(node.id) {
            guard let item = change(node.item) else { continue }
            edit.removed.append((index, node))
            edit.inserted.append((index, Node(item)))
        }
        perform(edit, merging: key)
    }

    func delete(_ ids: Set<UUID>) {
        perform(Edit(removed: nodes.enumerated().filter { ids.contains($0.element.id) }.map { ($0.offset, $0.element) }))
    }

    func reorder(_ ids: Set<UUID>, toFront: Bool) {
        let moved = nodes.enumerated().filter { ids.contains($0.element.id) }
        guard !moved.isEmpty, moved.count < nodes.count else { return }
        let start = toFront ? nodes.count - moved.count : 0
        guard moved.enumerated().contains(where: { $0.element.offset != start + $0.offset }) else { return }
        perform(Edit(removed: moved.map { ($0.offset, $0.element) },
                     inserted: moved.enumerated().map { (start + $0.offset, $0.element.element) }))
    }

    func undo() {
        guard group == nil, let edits = undoStack.popLast() else { return }
        mergeKey = nil
        redoStack.append(edits)
        for edit in edits.reversed() { apply(edit.inverse) }
    }

    func redo() {
        guard group == nil, let edits = redoStack.popLast() else { return }
        mergeKey = nil
        undoStack.append(edits)
        for edit in edits { apply(edit) }
    }

    private func apply(_ edit: Edit) {
        if edit.removed.isEmpty, edit.inserted.first?.index == nodes.count {
            nodes.append(contentsOf: edit.inserted.map(\.node))
        } else {
            var kept: [Node] = []
            kept.reserveCapacity(nodes.count)
            var r = 0
            for (i, node) in nodes.enumerated() {
                if r < edit.removed.count, edit.removed[r].index == i { r += 1 } else { kept.append(node) }
            }
            if edit.inserted.isEmpty {
                nodes = kept
            } else {
                var merged: [Node] = []
                merged.reserveCapacity(kept.count + edit.inserted.count)
                var k = 0
                for (index, node) in edit.inserted {
                    while merged.count < index { merged.append(kept[k]); k += 1 }
                    merged.append(node)
                }
                merged.append(contentsOf: kept[k...])
                nodes = merged
            }
        }
        onChange?(edit)
    }

    // MARK: Erasing

    /// Erases along the segment a–b.
    /// `wholeObjects` removes every line, shape or text touched. Otherwise only the touched parts of lines
    /// and unfilled shapes disappear; text and filled shapes are left alone.
    /// Pictures and sticky notes are never erased, so what is drawn on them can be.
    func erase(from a: CGPoint, to b: CGPoint, radius: CGFloat, wholeObjects: Bool) {
        let area = CGRect(from: a, to: b).insetBy(dx: -radius, dy: -radius)
        var changes: [Int: [Node]] = [:]
        for (index, node) in nodes.enumerated() where node.bounds.intersects(area) {
            // What the remaining pieces will look like; nil if this object can't be cut.
            var piece: Stroke?
            var width: CGFloat = 0
            switch node.item.content {
            case .stroke(let stroke): piece = stroke; width = stroke.width
            case .line(let line):
                width = line.width
                piece = Stroke(points: [], width: width, color: line.color, isStraight: true)
            case .shape(let shape):
                width = shape.width
                if shape.fill == nil, let border = shape.border { piece = Stroke(points: [], width: width, color: border, isStraight: true) }
            case .text(let text): if text.note != nil { continue }
            case .area: break
            case .picture: continue
            }
            // The round line ends reach half a width past the cut, so this lands on the eraser's edge.
            let reach = radius + width / 2
            if wholeObjects {
                var hit = Geometry.touches(node.outline, a, b, radius: reach)
                if case .text(let text) = node.item.content { hit = hit || text.frame.contains(b) }
                if case .area = node.item.content { hit = hit || node.isHit(by: b, tolerance: 0) }
                if hit { changes[index] = [] }
            } else if let piece, let pieces = Geometry.cut(node.outline, a, b, radius: reach) {
                changes[index] = pieces.map {
                    var part = piece
                    part.points = Geometry.simplify($0, tolerance: width * 0.01)
                    return Node(Item(.stroke(part)))
                }
            }
        }
        replace(changes)
    }
}
