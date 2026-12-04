import SwiftUI

enum Tool: CaseIterable {
    case select, draw, eraser, shape, text, note, fill, eyedropper, area

    var title: String {
        switch self {
        case .select: "Select"
        case .draw: "Pen"
        case .eraser: "Eraser"
        case .shape: "Shapes"
        case .text: "Text"
        case .note: "Sticky note"
        case .fill: "Paint bucket"
        case .eyedropper: "Eyedropper"
        case .area: "Select area"
        }
    }
    var key: String {
        switch self {
        case .select: "V"
        case .draw: "P"
        case .eraser: "E"
        case .shape: "S"
        case .text: "T"
        case .note: "N"
        case .fill: "F"
        case .eyedropper: "I"
        case .area: "C"
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .draw: "pencil.tip"
        case .eraser: "eraser"
        case .shape: "square.on.circle"
        case .text: "textformat"
        case .note: "note.text"
        case .fill: "paint.bucket.classic"
        case .eyedropper: "eyedropper"
        case .area: "rectangle.dashed"
        }
    }
}

extension Stroke.Kind: CaseIterable {
    static let allCases: [Stroke.Kind] = [.pen, .marker, .highlighter]
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .marker: "paintbrush.pointed.fill"
        case .highlighter: "highlighter"
        }
    }
    var key: String {
        switch self {
        case .pen: "P"
        case .marker: "M"
        case .highlighter: "H"
        }
    }
    var widths: ClosedRange<CGFloat> {
        switch self {
        case .pen: 1...12
        case .marker: 4...40
        case .highlighter: 8...60
        }
    }
}

/// What the Shapes tool draws.
enum ShapeChoice: String, CaseIterable, Codable {
    case line, arrow, rectangle, roundedRectangle, ellipse, triangle, star

    var title: String { self == .roundedRectangle ? "Rounded rectangle" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .line: "line.diagonal"
        case .arrow: "line.diagonal.arrow"
        case .rectangle: "rectangle"
        case .roundedRectangle: "app"
        case .ellipse: "circle"
        case .triangle: "triangle"
        case .star: "star"
        }
    }
    var key: String? {
        switch self {
        case .line: "L"
        case .arrow: "A"
        case .rectangle: "R"
        case .ellipse: "O"
        default: nil
        }
    }
}

enum Paper: String, CaseIterable {
    case black, white

    var appearance: NSAppearance? {
        switch self {
        case .white: NSAppearance(named: .aqua)
        case .black: NSAppearance(named: .darkAqua)
        }
    }
}

/// The current look of new objects. Sizes are in screen points, so a line looks equally thick
/// at any zoom while drawing. Remembered between launches.
struct Style: Codable {
    var penColors: [String: InkColor] = ["highlighter": InkColor(r: 0.98, g: 0.82, b: 0.25)]
    var penWidths: [String: CGFloat] = ["pen": 3, "marker": 10, "highlighter": 24]
    var shape = ShapeChoice.rectangle
    var shapeWidth: CGFloat = 3
    var border: InkColor? = .ink
    var fill: InkColor?
    var textColor = InkColor.ink
    var fontSize: CGFloat = 24
    var eraserRadius: CGFloat = 10
    // Optional, so settings saved by earlier versions can still be read.
    var bucketColor: InkColor?
    var noteColor: InkColor?

    static let palette: [(name: String, color: InkColor)] = [
        ("Black or white ink", .ink),
        // Calm, slightly muted tones that still look clear on white and on black paper.
        ("Graphite", InkColor(r: 0.47, g: 0.48, b: 0.5)),
        ("Red", InkColor(r: 0.85, g: 0.28, b: 0.23)),
        ("Orange", InkColor(r: 0.91, g: 0.52, b: 0.22)),
        ("Yellow", InkColor(r: 0.93, g: 0.74, b: 0.2)),
        ("Green", InkColor(r: 0.3, g: 0.62, b: 0.38)),
        ("Teal", InkColor(r: 0.23, g: 0.6, b: 0.65)),
        ("Blue", InkColor(r: 0.23, g: 0.44, b: 0.82)),
        ("Purple", InkColor(r: 0.45, g: 0.36, b: 0.76)),
        ("Pink", InkColor(r: 0.82, g: 0.36, b: 0.53)),
        ("Brown", InkColor(r: 0.55, g: 0.42, b: 0.32)),
        ("White", InkColor(r: 1, g: 1, b: 1)),
    ]

    static let notePalette: [(name: String, color: InkColor)] = [
        ("Yellow", InkColor(r: 0.99, g: 0.92, b: 0.62)),
        ("Peach", InkColor(r: 0.98, g: 0.85, b: 0.72)),
        ("Rose", InkColor(r: 0.96, g: 0.83, b: 0.85)),
        ("Lavender", InkColor(r: 0.87, g: 0.84, b: 0.96)),
        ("Blue", InkColor(r: 0.81, g: 0.89, b: 0.97)),
        ("Sage", InkColor(r: 0.84, g: 0.92, b: 0.83)),
        ("Gray", InkColor(r: 0.9, g: 0.9, b: 0.91)),
        ("White", InkColor(r: 1, g: 1, b: 1)),
    ]
}

/// What the toolbar needs to know about the selected objects. Sizes are in screen points.
struct SelectionInfo: Equatable {
    var count = 0
    var color: InkColor?
    var fill: InkColor?
    var width: CGFloat?
    var fontSize: CGFloat?
    var hasShapes = false
    var onlyNotes = false
    /// False if only pictures are selected.
    var hasColor = true
}

/// What the toolbar shows and changes. Shared by the toolbar and the canvas.
final class AppState: ObservableObject {
    @Published var tool = Tool.draw {
        didSet { if tool == .eyedropper, oldValue != .eyedropper { toolBeforeEyedropper = oldValue } }
    }
    private(set) var toolBeforeEyedropper = Tool.draw
    /// A short hint at the top of the window. Disappears by itself.
    @Published private(set) var message: String?
    @Published var penKind = Stroke.Kind.pen
    @Published var erasesWholeStrokes = false
    /// For shapes: do the color buttons change the fill or the border?
    @Published var colorsFill = false
    /// Changes many times a second while zooming, so only the zoom display watches it.
    let zoom = Zoom()
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var selection: SelectionInfo?

    @Published var style: Style { didSet { defaults.set(try? JSONEncoder().encode(style), forKey: "style") } }
    @Published var grid: Grid { didSet { defaults.set(grid.rawValue, forKey: "grid") } }
    @Published var paper: Paper { didSet { defaults.set(paper.rawValue, forKey: "paper") } }
    @Published var smoothsLines: Bool { didSet { defaults.set(smoothsLines, forKey: "smoothsLines") } }

    /// Set by the canvas: changes the selected objects (or the text being typed).
    var restyleSelection: ((Item.StyleChange) -> Void)?

    private let defaults = UserDefaults.standard

    init() {
        style = defaults.data(forKey: "style").flatMap { try? JSONDecoder().decode(Style.self, from: $0) } ?? Style()
        grid = Grid(rawValue: defaults.string(forKey: "grid") ?? "") ?? .none
        paper = Paper(rawValue: defaults.string(forKey: "paper") ?? "") ?? .black    // dark by default
        smoothsLines = defaults.object(forKey: "smoothsLines") as? Bool ?? true
    }

    func show(message text: String) {
        message = text
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in self?.message = nil }
    }
    private var messageTimer: Timer?

    /// Back to the tool used before, which gets the new color (nil: nothing was picked).
    func finishEyedropper(with picked: InkColor?) {
        guard tool == .eyedropper else { return }
        tool = toolBeforeEyedropper
        guard let picked else { return }
        // Nothing here that could take a color? Then it's for the pen.
        if tool == .eraser || tool == .area || (tool == .select && selection?.hasColor != true) { tool = .draw }
        color = picked
    }

    // MARK: The values the option bar shows, for the current tool or the selection

    var penColor: InkColor { style.penColors[penKind.rawValue] ?? .ink }
    var penWidth: CGFloat { style.penWidths[penKind.rawValue] ?? 3 }

    var bucketColor: InkColor { style.bucketColor ?? Style.palette[4].color }
    var noteColor: InkColor { style.noteColor ?? Style.notePalette[0].color }

    var palette: [(name: String, color: InkColor)] {
        tool == .note || (tool == .select && selection?.onlyNotes == true) ? Style.notePalette : Style.palette
    }

    var hasColors: Bool {
        switch tool {
        case .eraser, .eyedropper, .area: false
        case .select: selection?.hasColor ?? false
        default: true
        }
    }

    var hasFill: Bool {
        switch tool {
        case .shape: style.shape != .line && style.shape != .arrow
        case .select: selection?.hasShapes ?? false
        default: false
        }
    }

    var color: InkColor? {
        get {
            switch tool {
            case .draw: penColor
            case .shape: colorsFill && hasFill ? style.fill : style.border
            case .text: style.textColor
            case .note: noteColor
            case .fill: bucketColor
            case .select: colorsFill && hasFill ? selection?.fill : selection?.color
            case .eraser, .eyedropper, .area: nil
            }
        }
        set {
            let toFill = colorsFill && hasFill
            switch tool {
            case .draw: if let newValue { style.penColors[penKind.rawValue] = newValue }
            case .shape: if toFill { style.fill = newValue } else { style.border = newValue }
            case .text:
                if let newValue { style.textColor = newValue; restyleSelection?(.color(newValue)) }
            case .note:
                if let newValue { style.noteColor = newValue; restyleSelection?(.color(newValue)) }
            case .fill: if let newValue { style.bucketColor = newValue }
            case .select: restyleSelection?(toFill ? .fill(newValue) : .color(newValue))
            case .eraser, .eyedropper, .area: break
            }
        }
    }

    var width: CGFloat? {
        get {
            switch tool {
            case .draw: penWidth
            case .shape: style.shapeWidth
            case .eraser: style.eraserRadius * 2
            case .select: selection?.width
            case .text, .note, .fill, .eyedropper, .area: nil
            }
        }
        set {
            guard let newValue else { return }
            switch tool {
            case .draw: style.penWidths[penKind.rawValue] = newValue
            case .shape: style.shapeWidth = newValue
            case .eraser: style.eraserRadius = newValue / 2
            case .select: restyleSelection?(.width(newValue))
            case .text, .note, .fill, .eyedropper, .area: break
            }
        }
    }

    var widthRange: ClosedRange<CGFloat> {
        switch tool {
        case .draw: penKind.widths
        case .shape: 1...24
        case .eraser: 8...80
        default: 1...60
        }
    }

    var fontSize: CGFloat? {
        get { tool == .text ? style.fontSize : tool == .select ? selection?.fontSize : nil }
        set {
            guard let newValue else { return }
            if tool == .text { style.fontSize = newValue }
            restyleSelection?(.fontSize(newValue))
        }
    }

    // MARK: Keyboard

    /// Picks a tool or color by its key. Returns false if the key means nothing.
    func pick(key: String) -> Bool {
        let key = key.uppercased()
        if let number = Int(key), (1...9).contains(number) {
            if number <= palette.count { color = palette[number - 1].color }
        } else if let kind = Stroke.Kind.allCases.first(where: { $0.key == key }) {
            penKind = kind
            tool = .draw
        } else if let shape = ShapeChoice.allCases.first(where: { $0.key == key }) {
            style.shape = shape
            tool = .shape
        } else if let next = Tool.allCases.first(where: { $0.key == key }) {
            if next == .eraser, tool == .eraser { erasesWholeStrokes.toggle() }   // E again switches the mode
            tool = next
        } else {
            return false
        }
        return true
    }
}

/// The zoom level shown in the corner, kept apart from `AppState`: otherwise every toolbar would be
/// redrawn many times a second while zooming.
final class Zoom: ObservableObject {
    @Published var scale: CGFloat = 1
}
