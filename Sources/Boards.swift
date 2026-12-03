import SwiftUI

/// What the overview shows about a board, without loading all of it.
struct BoardSummary: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var modified: Date
    var itemCount: Int
    /// False for damaged files or boards from a newer version. They are listed, but never touched.
    var isReadable = true

    init(_ board: BoardFile) {
        id = board.id; name = board.name; modified = board.modified; itemCount = board.items.count
    }

    init(unreadable id: UUID) {
        self.id = id
        name = "Can't be opened"; modified = .distantPast; itemCount = 0; isReadable = false
    }

    /// Nothing on it and never named: not worth showing.
    var isBlank: Bool { isReadable && itemCount == 0 && name == BoardFile.defaultName }
}

/// Previews for the overview.
enum Preview {
    static let size = CGSize(width: 480, height: 320)

    static func png(of items: [Item], page: Page? = nil, dark: Bool) -> Data? {
        let nodes = items.map(Node.init)
        let box = page?.rect ?? nodes.reduce(CGRect.null) { $0.union($1.bounds) }
        guard !nodes.isEmpty, box.width.isFinite, box.height.isFinite else { return nil }
        let room = CGSize(width: size.width * 0.88, height: size.height * 0.88)
        let scale = min(room.width / max(box.width, 1e-6), room.height / max(box.height, 1e-6), 2)
        let area = CGRect(x: box.midX - size.width / scale / 2, y: box.midY - size.height / scale / 2,
                          width: size.width / scale, height: size.height / scale)
        guard let image = TileRenderer.image(of: area, nodes: nodes, scale: scale, ratio: 1, dark: dark, page: page?.rect) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

extension Store {
    /// Writes something made from a board and gives it the board's date. If the board changes meanwhile,
    /// the file is older and gets made again.
    private func writeDerived(_ data: Data, to file: URL, changed: Date) {
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: file.path)
    }

    private static func isFresh(_ file: URL, since changed: Date) -> Bool {
        date(file).map { $0 > changed.addingTimeInterval(-0.001) } ?? false     // dates are rounded a little
    }

    private static func date(_ url: URL) -> Date? {
        // A fresh URL each time, because URLs remember old values.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// All boards, newest first. Slow for boards that changed, so not for the main thread.
    func summaries() -> [BoardSummary] {
        boardIDs().compactMap { id in
            let folder = folder(id), file = folder.appending(path: "board.json"), info = folder.appending(path: "info.json")
            guard let changed = Store.date(file) else { return nil }
            if Store.isFresh(info, since: changed), let data = try? Data(contentsOf: info),
               let summary = try? JSONDecoder().decode(BoardSummary.self, from: data), summary.id == id { return summary }
            guard let board = try? load(id) else { return BoardSummary(unreadable: id) }
            let summary = BoardSummary(board)
            if let data = try? JSONEncoder().encode(summary) { writeDerived(data, to: info, changed: changed) }
            return summary
        }
        .filter { !$0.isBlank }
        .sorted { $0.modified > $1.modified }
    }

    /// The preview picture, drawn again only if the board changed since. Not for the main thread.
    func preview(_ id: UUID, dark: Bool) -> Data? {
        let folder = folder(id), file = folder.appending(path: dark ? "preview-dark.png" : "preview-light.png")
        guard let changed = Store.date(folder.appending(path: "board.json")) else { return nil }
        if Store.isFresh(file, since: changed), let data = try? Data(contentsOf: file) { return data }
        guard let board = try? load(id), let data = Preview.png(of: board.items, page: board.page, dark: dark) else { return nil }
        writeDerived(data, to: file, changed: changed)
        return data
    }
}

/// The list behind the overview.
final class BoardsModel: ObservableObject {
    @Published var boards: [BoardSummary] = []
    @Published var previews: [UUID: NSImage] = [:]
    @Published var current: UUID?
    @Published var renaming: UUID?
    @Published var isLoading = false
    private let queue = DispatchQueue(label: "sprawl.boards", qos: .userInitiated)
    private var round = 0

    func refresh(from store: Store, dark: Bool) {
        round += 1
        let round = round
        isLoading = true
        previews = [:]
        queue.async {
            let boards = store.summaries()
            DispatchQueue.main.async {
                guard round == self.round else { return }
                self.boards = boards
                self.isLoading = false
            }
            for board in boards where board.isReadable {
                guard let data = store.preview(board.id, dark: dark) else { continue }
                DispatchQueue.main.async {
                    guard round == self.round else { return }
                    self.previews[board.id] = NSImage(data: data)
                }
            }
        }
    }

    /// Waits for work in the background, for moving or deleting boards safely.
    func waitUntilIdle() { queue.sync {} }
}

struct BoardsActions {
    var new: () -> Void
    var open: (UUID) -> Void
    var rename: (UUID, String) -> Void
    var trash: (UUID) -> Void
    var close: () -> Void
}

struct BoardsView: View {
    @ObservedObject var model: BoardsModel
    let actions: BoardsActions

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Boards").font(.system(size: 26, weight: .bold))
                Spacer()
                // No button needed: Escape or ⌘O goes back to the drawing.
                Button("Back to the drawing", action: actions.close)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 32).padding(.vertical, 14)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 24)], spacing: 24) {
                    NewBoardCard(action: actions.new)
                    ForEach(model.boards) { board in
                        BoardCard(board: board, model: model, actions: actions)
                    }
                }
                .padding(.horizontal, 32).padding(.bottom, 32).padding(.top, 6)
                if model.isLoading, model.boards.isEmpty { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    }
}

private struct NewBoardCard: View {
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color(nsColor: .tertiaryLabelColor), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .aspectRatio(1.5, contentMode: .fit)
                    .overlay { Image(systemName: "square.and.pencil").font(.system(size: 28, weight: .regular)).foregroundStyle(Color(nsColor: .secondaryLabelColor)) }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("New board (⌘N)")
            .accessibilityLabel("New board")
            Text("New board").font(.system(size: 13, weight: .medium)).frame(height: 18)
            Text(" ").font(.system(size: 11))
        }
    }
}

private struct BoardCard: View {
    let board: BoardSummary
    @ObservedObject var model: BoardsModel
    let actions: BoardsActions
    @State private var name = ""
    @State private var isHovering = false
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 8) {
            Button { actions.open(board.id) } label: {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let preview = model.previews[board.id] {
                            Image(nsImage: preview).resizable().scaledToFill()
                        } else if !board.isReadable {
                            Image(systemName: "exclamationmark.triangle").font(.system(size: 26)).foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(model.current == board.id ? Color.accentColor : Color(nsColor: .separatorColor),
                                          lineWidth: model.current == board.id ? 2.5 : 1)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(board.name)")
            .overlay(alignment: .topTrailing) {
                if isHovering {
                    Button { actions.trash(board.id) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 20))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help("Move to Trash")
                    .accessibilityLabel("Delete \(board.name)")
                }
            }
            .onHover { isHovering = $0 }
            if model.renaming == board.id {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
                    .focused($isTyping)
                    .frame(height: 18)
                    .onAppear { name = board.name; isTyping = true }
                    .onSubmit { actions.rename(board.id, name) }
                    .onExitCommand { model.renaming = nil }
                    .onChange(of: isTyping) { _, typing in
                        if !typing, model.renaming == board.id { actions.rename(board.id, name) }
                    }
            } else {
                Text(board.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .frame(height: 18)
                    .onTapGesture(count: 2) { if board.isReadable { model.renaming = board.id } }
            }
            Text(board.isReadable ? board.modified.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "en_US"))) : " ")
                .font(.system(size: 11)).foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Open") { actions.open(board.id) }
        Button("Rename") { model.renaming = board.id }.disabled(!board.isReadable)
        Divider()
        Button("Move to Trash", role: .destructive) { actions.trash(board.id) }
    }
}

/// Top left: boards.
struct BoardBar: View {
    let showBoards: () -> Void
    let newBoard: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            BarButton(symbol: "square.grid.2x2", title: "All boards", help: "All boards (⌘O)", size: 32, action: showBoards)
            BarButton(symbol: "square.and.pencil", title: "New board", help: "New board (⌘N)", size: 32, action: newBoard)
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
    }
}
