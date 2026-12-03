import CoreGraphics
import Foundation

struct BoardFile: Codable {
    static let currentVersion = 4    // 2: lines, shapes and text, 3: pictures, sticky notes and filled areas, 4: pages

    var version = BoardFile.currentVersion
    var id = UUID()
    static let defaultName = "Untitled"
    var name = BoardFile.defaultName
    var created = Date()
    var modified = Date()
    /// Nil: infinite.
    var page: Page?
    var items: [Item] = []

    var imageNames: Set<String> {
        Set(items.compactMap { if case .picture(let picture) = $0.content { picture.file } else { nil } })
    }
}

/// Where on the canvas the user was looking. Kept in its own tiny file so that
/// scrolling never rewrites the whole board.
struct Camera: Codable, Equatable {
    static let minScale: CGFloat = 0.002
    static let maxScale: CGFloat = 64

    /// Canvas point at the top-left corner of the view.
    var origin = CGPoint.zero
    var scale: CGFloat = 1

    func toCanvas(_ p: CGPoint) -> CGPoint { origin + p * (1 / scale) }
    func toView(_ p: CGPoint) -> CGPoint { (p - origin) * scale }
    func toCanvas(_ r: CGRect) -> CGRect {
        CGRect(origin: toCanvas(r.origin), size: CGSize(width: r.width / scale, height: r.height / scale))
    }
    func toView(_ r: CGRect) -> CGRect {
        CGRect(origin: toView(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale))
    }

    /// Zooms while keeping the canvas point under `anchor` in place.
    mutating func zoom(to newScale: CGFloat, around anchor: CGPoint) {
        let fixed = toCanvas(anchor)
        scale = min(max(newScale, Camera.minScale), Camera.maxScale)
        origin = fixed - anchor * (1 / scale)
    }
}

enum StoreError: LocalizedError {
    case newerVersion
    var errorDescription: String? {
        "This board was saved by a newer version of Sprawl."
    }
}

/// Reads and writes boards: <root>/Boards/<id>/board.json, with pictures next to it in Images. All writing happens on one background queue.
/// Deleted boards wait in <root>/Deleted/<id> for `Store.keepDeleted`, then go to the Mac's Trash.
final class Store: @unchecked Sendable {
    /// Where a board is kept.
    enum Shelf: String { case boards = "Boards", deleted = "Deleted" }

    /// How long deleted boards stay in Recently Deleted.
    static let keepDeleted: TimeInterval = 30 * 24 * 60 * 60

    let root: URL
    private let queue = DispatchQueue(label: "sprawl.store", qos: .utility)

    /// Replaced in tests, so they don't fill the real Trash.
    var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Called on the main thread when saving fails.
    var onError: ((Error) -> Void)?

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else if let override = ProcessInfo.processInfo.environment["SPRAWL_DATA_DIR"] {
            self.root = URL(fileURLWithPath: override, isDirectory: true)   // used for testing
        } else {
            self.root = URL.applicationSupportDirectory.appending(path: "Sprawl", directoryHint: .isDirectory)
        }
    }

    func folder(_ id: UUID, on shelf: Shelf = .boards) -> URL {
        root.appending(path: "\(shelf.rawValue)/\(id.uuidString)", directoryHint: .isDirectory)
    }

    func boardIDs(on shelf: Shelf = .boards) -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: shelf.rawValue).path)) ?? []
        return names.compactMap(UUID.init(uuidString:))
    }

    func load(_ id: UUID, from shelf: Shelf = .boards) throws -> BoardFile {
        let data = try Data(contentsOf: folder(id, on: shelf).appending(path: "board.json"))
        struct Header: Decodable { var version: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard try decoder.decode(Header.self, from: data).version <= BoardFile.currentVersion else {
            throw StoreError.newerVersion
        }
        var board = try decoder.decode(BoardFile.self, from: data)
        board.version = BoardFile.currentVersion        // how it will be saved from now on
        board.page = board.page?.checked
        for name in board.imageNames {
            let file = folder(id, on: shelf).appending(path: "Images/\(name)")
            if ImageLibrary.shared[name] == nil, let data = try? Data(contentsOf: file, options: .mappedIfSafe) { ImageLibrary.shared.register(name: name, data: data) }
        }
        return board
    }

    private func imageFolder(_ id: UUID) -> URL { folder(id).appending(path: "Images", directoryHint: .isDirectory) }

    /// Deletes image files whose pictures were removed from the board. Only call this right after loading,
    /// when nothing can be undone anymore.
    func removeUnusedImages(of board: BoardFile) {
        let folder = imageFolder(board.id), used = board.imageNames
        queue.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where ImageLibrary.isValid(name) && !used.contains(name) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    func loadCamera(_ id: UUID) -> Camera? {
        guard let data = try? Data(contentsOf: folder(id).appending(path: "view.json")),
              let camera = try? JSONDecoder().decode(Camera.self, from: data),
              camera.scale >= Camera.minScale, camera.scale <= Camera.maxScale else { return nil }
        return camera
    }

    /// Saves in the background.
    func save(_ board: BoardFile) {
        queue.async { [self] in
            do { try write(board) } catch { DispatchQueue.main.async { self.onError?(error) } }
        }
    }

    /// Saves right now, for when the board is about to be closed.
    func saveAndWait(_ board: BoardFile) throws {
        try queue.sync { try write(board) }
    }

    private func write(_ board: BoardFile) throws {
        let folder = folder(board.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(board)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Pictures first, so the board never mentions one that isn't there.
        let images = imageFolder(board.id)
        for name in board.imageNames {
            let file = images.appending(path: name)
            guard !FileManager.default.fileExists(atPath: file.path), let asset = ImageLibrary.shared[name] else { continue }
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try asset.data.write(to: file, options: .atomic)
        }
        // Atomic: a crash while saving can never leave a half-written board.
        try data.write(to: folder.appending(path: "board.json"), options: .atomic)
        // Only a shortcut for the overview, which can rebuild it.
        try? JSONEncoder().encode(BoardSummary(board)).write(to: folder.appending(path: "info.json"), options: .atomic)
    }

    /// Moves a board to Recently Deleted, from where it can be put back.
    func trash(_ id: UUID, now: Date = Date()) throws {
        try queue.sync {
            let place = folder(id, on: .deleted)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: place.path) { try moveToTrash(place) }
            try FileManager.default.moveItem(at: folder(id), to: place)
            try JSONEncoder().encode(DeletedNote(date: now)).write(to: place.appending(path: "deleted.json"), options: .atomic)
        }
    }

    /// Takes a board out of Recently Deleted again.
    func putBack(_ id: UUID) throws {
        try queue.sync {
            let place = folder(id, on: .deleted)
            try? FileManager.default.removeItem(at: place.appending(path: "deleted.json"))
            try FileManager.default.createDirectory(at: root.appending(path: Shelf.boards.rawValue), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: place, to: folder(id))
        }
    }

    /// Moves a board from Recently Deleted to the Mac's Trash, which is still not quite the end.
    func deleteNow(_ id: UUID) throws {
        try queue.sync { try moveToTrash(folder(id, on: .deleted)) }
    }

    /// Removes a board from Recently Deleted for good, not even to the Mac's Trash. Only after the user said so.
    func deleteForGood(_ id: UUID) throws {
        try queue.sync { try FileManager.default.removeItem(at: folder(id, on: .deleted)) }
    }

    /// Empties Recently Deleted for good.
    func deleteAllForGood() throws {
        for id in boardIDs(on: .deleted) { try deleteForGood(id) }
    }

    /// When a board was deleted. Nil if that is not known; such boards stay until they are deleted by hand.
    func deletedDate(_ id: UUID) -> Date? {
        let file = folder(id, on: .deleted).appending(path: "deleted.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONDecoder().decode(DeletedNote.self, from: data))?.date
    }

    /// Sends boards that were deleted long enough ago to the Mac's Trash.
    func removeExpired(now: Date = Date()) {
        for id in boardIDs(on: .deleted) {
            guard let date = deletedDate(id), now.timeIntervalSince(date) > Store.keepDeleted else { continue }
            try? deleteNow(id)
        }
    }

    private struct DeletedNote: Codable { var date: Date }

    /// Removes a board for good. Only for boards with nothing on them.
    func removeBlank(_ id: UUID) {
        queue.sync { try? FileManager.default.removeItem(at: folder(id)) }
    }

    func saveCamera(_ camera: Camera, for id: UUID) {
        let folder = folder(id)
        queue.async {
            // Boards that were never drawn on have no folder, and need no view either.
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            try? JSONEncoder().encode(camera).write(to: folder.appending(path: "view.json"), options: .atomic)
        }
    }

    /// Waits until everything is on disk.
    func flush() { queue.sync {} }
}
