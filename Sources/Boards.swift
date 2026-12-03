import SwiftUI

/// What the overview shows about a board, without loading all of it.
struct BoardSummary: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var modified: Date
    var itemCount: Int
    /// False for damaged files or boards from a newer version. They are listed, but never touched.
    var isReadable = true
    /// When it was moved to Recently Deleted. Nil for boards that are not deleted.
    var deleted: Date?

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

    /// All boards, newest first; deleted ones by when they were deleted. Slow for boards that changed, so not for the main thread.
    func summaries(on shelf: Shelf = .boards) -> [BoardSummary] {
        boardIDs(on: shelf).compactMap { id in
            let folder = folder(id, on: shelf), file = folder.appending(path: "board.json"), info = folder.appending(path: "info.json")
            guard let changed = Store.date(file) else { return nil }
            var summary: BoardSummary
            if Store.isFresh(info, since: changed), let data = try? Data(contentsOf: info),
               let known = try? JSONDecoder().decode(BoardSummary.self, from: data), known.id == id {
                summary = known
            } else if let board = try? load(id, from: shelf) {
                summary = BoardSummary(board)
                if let data = try? JSONEncoder().encode(summary) { writeDerived(data, to: info, changed: changed) }
            } else {
                summary = BoardSummary(unreadable: id)
            }
            if shelf == .deleted { summary.deleted = deletedDate(id) ?? .distantPast }
            return summary
        }
        .filter { !$0.isBlank }
        .sorted { ($0.deleted ?? $0.modified) > ($1.deleted ?? $1.modified) }
    }

    /// The preview picture, drawn again only if the board changed since. Not for the main thread.
    func preview(_ id: UUID, on shelf: Shelf = .boards, dark: Bool) -> Data? {
        let folder = folder(id, on: shelf), file = folder.appending(path: dark ? "preview-dark.png" : "preview-light.png")
        guard let changed = Store.date(folder.appending(path: "board.json")) else { return nil }
        if Store.isFresh(file, since: changed), let data = try? Data(contentsOf: file) { return data }
        guard let board = try? load(id, from: shelf), let data = Preview.png(of: board.items, page: board.page, dark: dark) else { return nil }
        writeDerived(data, to: file, changed: changed)
        return data
    }
}

/// The list behind the overview.
final class BoardsModel: ObservableObject {
    @Published var boards: [BoardSummary] = []
    @Published var deleted: [BoardSummary] = []
    /// Showing Recently Deleted instead of the boards.
    @Published var showsDeleted = false
    @Published var previews: [UUID: NSImage] = [:]
    @Published var current: UUID?
    @Published var renaming: UUID?
    @Published var isLoading = false
    private let queue = DispatchQueue(label: "sprawl.boards", qos: .userInitiated)
    private var round = 0
    /// Counts changes to the lists, so a slower load can't bring back what was just moved.
    private var listRound = 0

    func refresh(from store: Store, dark: Bool) {
        round += 1
        listRound += 1
        let round = round, listRound = listRound
        isLoading = true
        previews = [:]
        queue.async {
            store.removeExpired()
            let boards = store.summaries(), deleted = store.summaries(on: .deleted)
            DispatchQueue.main.async {
                guard round == self.round, listRound == self.listRound else { return }
                self.boards = boards
                self.deleted = deleted
                self.isLoading = false
            }
            let all = boards.map { ($0, Store.Shelf.boards) } + deleted.map { ($0, Store.Shelf.deleted) }
            for (board, shelf) in all where board.isReadable {
                guard let data = store.preview(board.id, on: shelf, dark: dark) else { continue }
                DispatchQueue.main.async {
                    guard round == self.round else { return }
                    self.previews[board.id] = NSImage(data: data)
                }
            }
        }
    }

    /// Waits for work in the background, for moving or deleting boards safely.
    func waitUntilIdle() { queue.sync {} }

    /// Reads both lists again right away, after a board was deleted or put back. Previews stay.
    func reloadLists(from store: Store) {
        waitUntilIdle()
        listRound += 1
        boards = store.summaries()
        deleted = store.summaries(on: .deleted)
        isLoading = false
        if deleted.isEmpty { showsDeleted = false }
    }
}

struct BoardsActions {
    var new: () -> Void
    var open: (UUID) -> Void
    var rename: (UUID, String) -> Void
    var trash: (UUID) -> Void
    /// Takes a board out of Recently Deleted; true also opens it.
    var putBack: (UUID, Bool) -> Void
    /// Deletes a board in Recently Deleted for good, after asking.
    var deleteForGood: (UUID) -> Void
    /// Empties Recently Deleted for good, after asking.
    var deleteAll: () -> Void
    var close: () -> Void
}

struct BoardsView: View {
    @ObservedObject var model: BoardsModel
    let actions: BoardsActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if model.showsDeleted {
                    Button { model.showsDeleted = false } label: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).frame(width: 28, height: 28).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Back to all boards")
                    .accessibilityLabel("Back to all boards")
                }
                Text(model.showsDeleted ? "Recently Deleted" : "Boards").font(.system(size: 26, weight: .bold))
                Spacer()
                if !model.showsDeleted, !model.deleted.isEmpty {
                    Button { model.showsDeleted = true } label: {
                        Label("Recently Deleted", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .help("Boards you deleted in the last 30 days")
                }
                if model.showsDeleted, !model.deleted.isEmpty {
                    Button(action: actions.deleteAll) {
                        Label("Delete All", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .help("Delete every board here permanently")
                }
                // No button needed: Escape or ⌘O goes back to the drawing.
                Button("Back to the drawing", action: actions.close)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 32).padding(.vertical, 14)
            ScrollView {
                if model.showsDeleted {
                    Text(model.deleted.isEmpty ? "Nothing here. Deleted boards wait here for 30 days."
                         : "Deleted boards wait here for 30 days, then they move to the Trash on your Mac.")
                        .font(.system(size: 13)).foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 32).padding(.bottom, 10)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 24)], spacing: 24) {
                    if model.showsDeleted {
                        ForEach(model.deleted) { board in
                            DeletedCard(board: board, model: model, actions: actions)
                        }
                    } else {
                        NewBoardCard(action: actions.new)
                        ForEach(model.boards) { board in
                            BoardCard(board: board, model: model, actions: actions)
                        }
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

/// The picture of a board on its card.
private struct Thumbnail: View {
    let board: BoardSummary
    @ObservedObject var model: BoardsModel

    var body: some View {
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
}

/// A round button that shows on a card while the pointer is over it.
private struct CardButton: View {
    let symbol: String
    let help: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20))
                .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.55))
        }
        .buttonStyle(.plain)
        .padding(8)
        .help(help)
        .accessibilityLabel(label)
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
            Button { actions.open(board.id) } label: { Thumbnail(board: board, model: model) }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(board.name)")
                .overlay(alignment: .topTrailing) {
                    if isHovering {
                        CardButton(symbol: "xmark.circle.fill", help: "Delete (it stays in Recently Deleted for 30 days)",
                                   label: "Delete \(board.name)") { actions.trash(board.id) }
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
        Button("Delete", role: .destructive) { actions.trash(board.id) }
    }
}

/// A board in Recently Deleted: a click restores and opens it. Restore and Delete are always shown under it.
private struct DeletedCard: View {
    let board: BoardSummary
    @ObservedObject var model: BoardsModel
    let actions: BoardsActions

    private var daysLeft: Int {
        guard let deleted = board.deleted, deleted != .distantPast else { return 30 }
        let left = Store.keepDeleted - Date().timeIntervalSince(deleted)
        return max(1, Int((left / 86_400).rounded(.up)))
    }

    var body: some View {
        VStack(spacing: 8) {
            Button { actions.putBack(board.id, true) } label: { Thumbnail(board: board, model: model).opacity(0.75) }
                .buttonStyle(.plain)
                .disabled(!board.isReadable)
                .accessibilityLabel("Restore and open \(board.name)")
            Text(board.name).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(height: 18)
            Text(daysLeft == 1 ? "1 day left" : "\(daysLeft) days left")
                .font(.system(size: 11)).foregroundStyle(Color(nsColor: .secondaryLabelColor))
            HStack(spacing: 8) {
                Button("Restore") { actions.putBack(board.id, false) }
                    .help("Put it back with your boards")
                    .accessibilityLabel("Restore \(board.name)")
                Button("Delete") { actions.deleteForGood(board.id) }
                    .help("Delete it permanently")
                    .accessibilityLabel("Delete \(board.name) permanently")
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .contextMenu {
            Button("Restore") { actions.putBack(board.id, false) }
            Button("Restore and Open") { actions.putBack(board.id, true) }.disabled(!board.isReadable)
            Divider()
            Button("Delete Permanently…", role: .destructive) { actions.deleteForGood(board.id) }
        }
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
