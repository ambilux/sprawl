import SwiftUI

/// Buttons talk to the canvas through these.
struct CanvasActions {
    var undo: () -> Void
    var redo: () -> Void
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var resetView: () -> Void
    var bringToFront: () -> Void
    var sendToBack: () -> Void
    var duplicate: () -> Void
    var delete: () -> Void
}

private let label = Color(nsColor: .labelColor)

struct BarButton: View {
    let symbol: String
    let title: String
    let help: String
    var selected = false
    var size: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(selected ? Color.accentColor : label)
                .background(selected ? Color.primary.opacity(0.09) : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct BarDivider: View {
    var body: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 22).padding(.horizontal, 4)
    }
}

// MARK: Main toolbar

struct ToolBar: View {
    @ObservedObject var state: AppState
    let actions: CanvasActions

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases, id: \.self) { tool in
                BarButton(symbol: tool == .draw ? state.penKind.symbol : tool.symbol, title: tool.title,
                          help: "\(tool.title) (\(tool.key))", selected: state.tool == tool) {
                    state.tool = tool
                }
            }
            BarDivider()
            BarButton(symbol: "arrow.uturn.backward", title: "Undo", help: "Undo (⌘Z)", action: actions.undo)
                .disabled(!state.canUndo).opacity(state.canUndo ? 1 : 0.35)
            BarButton(symbol: "arrow.uturn.forward", title: "Redo", help: "Redo (⇧⌘Z)", action: actions.redo)
                .disabled(!state.canRedo).opacity(state.canRedo ? 1 : 0.35)
        }
        .padding(6)
        .glassEffect(.regular, in: .capsule)
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 12, trailing: 12))
    }
}

// MARK: Options for the current tool

struct OptionBar: View {
    @ObservedObject var state: AppState
    let actions: CanvasActions

    var body: some View {
        if state.tool != .eyedropper, state.tool != .select || state.selection != nil {
            VStack(spacing: 8) {
                HStack(spacing: 4) { tools }
                if state.hasColors { colors }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
        }
    }

    @ViewBuilder private var tools: some View {
        switch state.tool {
        case .draw:
            ForEach(Stroke.Kind.allCases, id: \.self) { kind in
                BarButton(symbol: kind.symbol, title: kind.title, help: "\(kind.title) (\(kind.key))",
                          selected: state.penKind == kind, size: 30) { state.penKind = kind }
            }
            BarDivider()
        case .eraser:
            Picker("Eraser mode", selection: $state.erasesWholeStrokes) {
                Text("Parts").tag(false)
                Text("Whole objects").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Erase parts of lines or whole objects (press E again to switch)")
            BarDivider()
        case .shape:
            ForEach(ShapeChoice.allCases, id: \.self) { shape in
                BarButton(symbol: shape.symbol, title: shape.title, help: shape.title + (shape.key.map { " (\($0))" } ?? ""),
                          selected: state.style.shape == shape, size: 30) { state.style.shape = shape }
            }
            BarDivider()
        case .select:
            BarButton(symbol: "square.3.layers.3d.top.filled", title: "Bring to front", help: "Bring to front (⇧⌘↑)", size: 30, action: actions.bringToFront)
            BarButton(symbol: "square.3.layers.3d.bottom.filled", title: "Send to back", help: "Send to back (⇧⌘↓)", size: 30, action: actions.sendToBack)
            BarButton(symbol: "plus.square.on.square", title: "Duplicate", help: "Duplicate (⌘D)", size: 30, action: actions.duplicate)
            BarButton(symbol: "trash", title: "Delete", help: "Delete (⌫)", size: 30, action: actions.delete)
            if state.width != nil || state.fontSize != nil { BarDivider() }
        case .note: hint("Click to place a note, then type")
        case .fill: hint("Click inside an outline to fill it, or on a line to color it")
        case .area: hint("Drag over an area, then press ⌘C to copy it or ⌘S to save it")
        case .text, .eyedropper: EmptyView()
        }
        if let width = state.width {
            SizeSlider(title: state.tool == .eraser ? "Eraser size" : "Thickness", value: width, range: state.widthRange) { state.width = $0 }
        }
        if let fontSize = state.fontSize {
            SizeSlider(title: "Text size", value: fontSize, range: 10...120) { state.fontSize = $0 }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(label)
    }

    private var colors: some View {
        HStack(spacing: 5) {
            if state.hasFill {
                Picker("Color of", selection: $state.colorsFill) {
                    Text("Border").tag(false)
                    Text("Fill").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Choose whether the colors change the border or the fill")
                Button { state.color = nil } label: {
                    Image(systemName: "circle.slash").font(.system(size: 19)).foregroundStyle(label)
                        .overlay { if state.color == nil { SelectionRing() } }
                }
                .buttonStyle(.plain)
                .help(state.colorsFill ? "No fill" : "No border")
                .accessibilityLabel(state.colorsFill ? "No fill" : "No border")
            }
            ForEach(Array(state.palette.enumerated()), id: \.offset) { i, entry in
                Button { state.color = entry.color } label: {
                    Swatch(color: entry.color).overlay { if state.color == entry.color { SelectionRing() } }
                }
                .buttonStyle(.plain)
                .help(entry.name + (i < 9 ? " (\(i + 1))" : ""))
                .accessibilityLabel(entry.name)
            }
            ColorPicker("Custom color", selection: customColor, supportsOpacity: true)
                .labelsHidden()
                .help("Any other color")
        }
    }

    private var customColor: Binding<Color> {
        Binding {
            Color(cgColor: (state.color ?? .ink).cgColor(dark: false))
        } set: { new in
            guard let c = NSColor(new).usingColorSpace(.sRGB) else { return }
            let picked = InkColor(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
            if picked != state.color { state.color = picked }
        }
    }
}

private struct SelectionRing: View {
    var body: some View { Circle().stroke(label.opacity(0.55), lineWidth: 1.5).padding(-3) }
}

private struct Swatch: View {
    @Environment(\.colorScheme) private var scheme
    let color: InkColor

    var body: some View {
        Circle()
            .fill(Color(cgColor: color.cgColor(dark: scheme == .dark)))
            .overlay { Circle().stroke(label.opacity(0.25), lineWidth: 1) }
            .frame(width: 18, height: 18)
            .padding(3)
            .contentShape(.circle)
    }
}

private struct SizeSlider: View {
    let title: String
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let change: (CGFloat) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: Binding { min(max(value, range.lowerBound), range.upperBound) } set: { change($0.rounded()) }, in: range)
                .frame(width: 120)
                .accessibilityLabel(title)
            Text("\(Int(value.rounded()))").font(.system(size: 12, weight: .medium)).monospacedDigit()
                .foregroundStyle(label).frame(width: 28, alignment: .leading)
        }
        .help(title)
    }
}

// MARK: Top: short messages

struct MessageBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        if let message = state.message {
            Text(message)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(label)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(12)
        }
    }
}

// MARK: Bottom right: paper and zoom

struct ZoomBar: View {
    @ObservedObject var state: AppState
    @ObservedObject var zoom: Zoom
    let actions: CanvasActions
    @State private var showsPaper = false

    private var percent: String {
        let value = zoom.scale * 100
        return value < 10 ? String(format: "%.1f%%", value) : "\(Int(value.rounded()))%"
    }

    var body: some View {
        HStack(spacing: 2) {
            BarButton(symbol: "squareshape.split.3x3", title: "Paper", help: "Paper color and grid", size: 32) { showsPaper.toggle() }
                .popover(isPresented: $showsPaper, arrowEdge: .top) { PaperSettings(state: state) }
            BarDivider()
            BarButton(symbol: "minus", title: "Zoom out", help: "Zoom out (⌘-)", size: 32, action: actions.zoomOut)
            Text(percent).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(label).frame(width: 46)
            BarButton(symbol: "plus", title: "Zoom in", help: "Zoom in (⌘+)", size: 32, action: actions.zoomIn)
            BarButton(symbol: "arrow.counterclockwise", title: "Reset zoom", help: "Reset zoom to 100% (⌘0)", size: 32, action: actions.resetView)
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
    }
}

struct PaperSettings: View {
    @ObservedObject var state: AppState

    var body: some View {
        Grid2 {
            GridRow {
                Text("Paper")
                Picker("Paper", selection: $state.paper) {
                    Text("Black").tag(Paper.black)
                    Text("White").tag(Paper.white)
                }
            }
            GridRow {
                Text("Grid")
                Picker("Grid", selection: $state.grid) {
                    Text("None").tag(Grid.none)
                    Text("Dots").tag(Grid.dots)
                    Text("Lines").tag(Grid.lines)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(16)
    }
}

/// SwiftUI's own `Grid` layout; the plain name belongs to the paper pattern in this app.
private typealias Grid2 = SwiftUI.Grid
