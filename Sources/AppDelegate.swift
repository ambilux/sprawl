import AppKit
import SwiftUI

/// Menu commands still reach the canvas when a button or slider next to it has the keyboard.
private final class ContentView: NSView {
    weak var canvas: CanvasView?

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let canvas, !canvas.isHidden, canvas.responds(to: action) { return canvas }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let state = AppState()
    let store = Store()
    private lazy var canvas = CanvasView(state: state)
    private var window: NSWindow!
    private var board = BoardFile()
    private var boardNeedsSaving = false
    private var cameraNeedsSaving = false
    private var saveTimer: Timer?
    private var didWarnAboutSaving = false
    /// Changed at any time since it was opened.
    private var boardWasChanged = false
    private let boards = BoardsModel()
    private var overview: NSView?
    private(set) lazy var shortcut = GlobalShortcut { [weak self] in self?.toggleFromAnywhere() }
    let updates = Updates()
    private var updateTimer: Timer?
    /// For tests and measuring: Sprawl never comes to the front or takes the keyboard, so the Mac can be used meanwhile.
    static var staysInBackground = Benchmark.isOn
    /// Found while the window was hidden: told about the next time it shows.
    private var waitingUpdate: Updates.Release?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSEvent.isMouseCoalescingEnabled = false    // more points per second, smoother lines
        NSApp.mainMenu = makeMenu()
        makeWindow()
        store.onError = { [weak self] in self?.savingFailed($0) }
        canvas.onDocumentChange = { [weak self] in self?.scheduleSave(board: true) }
        canvas.onCameraChange = { [weak self] in self?.scheduleSave(board: false) }
        if Benchmark.isOn { Benchmark.start(window: window, canvas: canvas); return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        if !AppDelegate.staysInBackground { NSApp.activate() }
        if !shortcut.start() { warnAboutShortcut() }
        checkForUpdatesIfDue()
        // Sprawl can stay open for days in the background, so it looks again now and then.
        updateTimer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in self?.checkForUpdatesIfDue() }
    }

    /// With the global shortcut on, the app stays ready in the background.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { shortcut.choice == .off }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWindow() }
        return false
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationDidResignActive(_ notification: Notification) { saveNow() }
    func applicationWillTerminate(_ notification: Notification) {
        canvas.commitText()
        saveNow()
        store.flush()
        dropIfBlank()
    }

    // MARK: Global shortcut

    private func toggleFromAnywhere() {
        if NSApp.isActive, window.isVisible, !window.isMiniaturized { NSApp.hide(nil) } else { showWindow() }
    }

    private func showWindow() {
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if !AppDelegate.staysInBackground { NSApp.activate(ignoringOtherApps: true) }   // the polite version may be refused when another app is in front
        if let release = waitingUpdate { waitingUpdate = nil; tellAboutUpdate(release) }
    }

    // MARK: About

    /// The standard About window, with a small credit line under the version.
    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: AppDelegate.credits])
        if !AppDelegate.staysInBackground { NSApp.activate() }
    }

    static var credits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                                    .paragraphStyle: paragraph]
        let text = NSMutableAttributedString(string: "Made by ", attributes: plain)
        var link = plain
        link[.link] = URL(string: "https://github.com/ambilux")!
        text.append(NSAttributedString(string: "@ambilux", attributes: link))
        text.append(NSAttributedString(string: " on GitHub", attributes: plain))
        return text
    }

    // MARK: Updates

    private func checkForUpdatesIfDue() {
        updates.checkIfDue { [weak self] release in
            guard let self else { return }
            if window.isVisible, !window.isMiniaturized, window.attachedSheet == nil { tellAboutUpdate(release) }
            else { waitingUpdate = release }
        }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        updates.check { [weak self] result in
            guard let self else { return }
            switch result {
            case .newer(let release): tellAboutUpdate(release)
            case .upToDate: tell("Sprawl is up to date.", "You have the newest version, \(updates.current).")
            case .failed: tell("Sprawl could not check for updates.", "GitHub could not be reached. Please try again later.")
            }
        }
    }

    @objc func toggleAutomaticUpdates(_ sender: Any?) { updates.isAutomatic.toggle() }

    /// A calm question with Download and Later. Download opens the release page in the browser.
    private func tellAboutUpdate(_ release: Updates.Release) {
        let alert = NSAlert()
        alert.messageText = "Sprawl \(release.version) is available."
        alert.informativeText = "You have \(updates.current). Download the new version, then replace Sprawl in your Applications folder. Your boards stay as they are."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        present(alert) { if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) } }
    }

    private func tell(_ message: String, _ info: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        present(alert) { _ in }
    }

    /// As a sheet on the window when it is showing, otherwise on its own.
    private func present(_ alert: NSAlert, then done: @escaping (NSApplication.ModalResponse) -> Void) {
        if window.isVisible, !window.isMiniaturized, window.attachedSheet == nil { alert.beginSheetModal(for: window, completionHandler: done) }
        else { done(alert.runModal()) }
    }

    @objc func pickShortcut(_ sender: NSMenuItem) {
        if !shortcut.use(GlobalShortcut.Choice.allCases[sender.tag]) { warnAboutShortcut() }
    }

    private func warnAboutShortcut() {
        state.show(message: "\(shortcut.choice.title) is taken by another app. Choose another shortcut in the Sprawl menu.")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(pickShortcut(_:)) {
            item.state = GlobalShortcut.Choice.allCases[item.tag] == shortcut.choice ? .on : .off
        }
        if item.action == #selector(toggleAutomaticUpdates(_:)) { item.state = updates.isAutomatic ? .on : .off }
        return true
    }

    /// The app may live on after this, so the next time it opens it should be as fresh as after a start.
    /// No question first: the drawing is saved automatically.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard shortcut.choice != .off else { return true }
        guard finishBoard() else { return false }
        hideOverview()
        show(BoardFile(), camera: nil)
        state.tool = .draw
        return true
    }

    // MARK: Boards

    /// Makes sure everything is on disk before something else takes the place of the board.
    private func finishBoard() -> Bool {
        canvas.commitText()
        canvas.finishDrag()
        saveNow()
        guard boardWasChanged else { return true }
        do {
            try store.saveAndWait(board)
            dropIfBlank()
            return true
        } catch {
            savingFailed(error, always: true)
            return false
        }
    }

    /// Boards that ended up empty and were never named disappear by themselves.
    private func dropIfBlank() {
        guard boardWasChanged, canvas.document.nodes.isEmpty, board.name == BoardFile.defaultName else { return }
        store.removeBlank(board.id)
    }

    /// Without a camera, pages are shown completely and infinite boards at 100 %.
    private func show(_ new: BoardFile, camera: Camera?) {
        board = new
        canvas.show(Document(items: new.items), camera: camera ?? Camera(), page: new.page)
        if camera == nil, new.page != nil { canvas.showEverything(nil) }
        saveTimer?.invalidate()     // showing is not a change
        saveTimer = nil
        boardNeedsSaving = false
        cameraNeedsSaving = false
        boardWasChanged = false
        boards.current = new.id
        updateTitle()
    }

    /// The board's name above the drawing. Nothing in the overview, and nothing while the board has no name of its own.
    private func updateTitle() {
        window.title = isShowingBoards || board.name == BoardFile.defaultName ? "" : board.name
    }

    @objc func newBoard(_ sender: Any?) { open(nil) }

    /// Opens an empty board, infinite or with a page.
    func open(_ page: Page?) {
        guard finishBoard() else { return }
        var new = BoardFile()
        new.page = page
        show(new, camera: nil)
        state.tool = .draw
        hideOverview()
        if !window.isVisible { showWindow() }
    }

    @objc func newPage(_ sender: NSMenuItem) { open(Page.presets[sender.tag].page) }

    @objc func newCustomPage(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "New Page"
        alert.informativeText = "Size in pixels, from \(Int(Page.sides.lowerBound)) to \(Int(Page.sides.upperBound)):"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let width = NSTextField(string: "1600"), height = NSTextField(string: "1200"), times = NSTextField(labelWithString: "×")
        width.setAccessibilityLabel("Width"); height.setAccessibilityLabel("Height")
        width.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
        times.frame = NSRect(x: 88, y: 3, width: 14, height: 18)
        height.frame = NSRect(x: 106, y: 0, width: 80, height: 24)
        width.nextKeyView = height
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 186, height: 24))
        [width, times, height].forEach(fields.addSubview)
        alert.accessoryView = fields
        alert.window.initialFirstResponder = width
        while alert.runModal() == .alertFirstButtonReturn {
            if let w = Int(width.stringValue), let h = Int(height.stringValue),
               let page = Page(width: CGFloat(w), height: CGFloat(h)).checked { open(page); return }
            NSSound.beep()
        }
    }

    func openBoard(_ id: UUID) {
        if id == board.id { hideOverview(); return }
        guard finishBoard() else { return }
        do {
            let loaded = try store.load(id)
            store.removeUnusedImages(of: loaded)
            show(loaded, camera: store.loadCamera(id))
            hideOverview()
        } catch {
            let alert = NSAlert()
            alert.messageText = "This board could not be opened."
            alert.informativeText = "\(error.localizedDescription)\n\nThe file was left untouched."
            alert.runModal()
        }
    }

    func renameBoard(_ id: UUID, to text: String) {
        boards.renaming = nil
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            if id == board.id {
                guard name != board.name else { return }
                board.name = name
                updateTitle()
                boardWasChanged = true
                try store.saveAndWait(board)
            } else {
                var other = try store.load(id)
                guard name != other.name else { return }
                other.name = name       // the date stays, so the order in the overview doesn't change
                try store.saveAndWait(other)
            }
        } catch { savingFailed(error, always: true) }
        if let i = boards.boards.firstIndex(where: { $0.id == id }) { boards.boards[i].name = name }
    }

    /// Moves a board to Recently Deleted.
    func trashBoard(_ id: UUID) {
        boards.waitUntilIdle()      // so that no preview is written into a folder that is moving
        do {
            try store.trash(id)
            if id == board.id { show(BoardFile(), camera: nil) }
        } catch { NSAlert(error: error).runModal() }
        boards.reloadLists(from: store)
    }

    /// Takes a board out of Recently Deleted, and opens it if asked.
    func putBackBoard(_ id: UUID, open: Bool) {
        boards.waitUntilIdle()
        do {
            try store.putBack(id)
            boards.reloadLists(from: store)
            if open { openBoard(id) }
        } catch { NSAlert(error: error).runModal() }
    }

    /// Asks first, then deletes a board in Recently Deleted for good.
    func askToDeleteBoard(_ id: UUID) {
        let name = boards.deleted.first { $0.id == id }?.name ?? BoardFile.defaultName
        confirm("Delete “\(name)” permanently?", button: "Delete") { [weak self] in self?.deleteBoardForGood(id) }
    }

    /// Asks first, then empties Recently Deleted for good.
    func askToDeleteAll() {
        let count = boards.deleted.count
        guard count > 0 else { return }
        confirm(count == 1 ? "Delete the board in Recently Deleted permanently?" : "Delete all \(count) boards in Recently Deleted permanently?",
                button: "Delete All") { [weak self] in self?.deleteAllForGood() }
    }

    /// A question with a destructive button and Cancel, as a sheet on the window.
    private func confirm(_ question: String, button: String, then action: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = "You can't undo this."
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { action() } }
    }

    /// Deletes a board in Recently Deleted for good, without asking.
    func deleteBoardForGood(_ id: UUID) {
        boards.waitUntilIdle()
        do {
            try store.deleteForGood(id)
        } catch { NSAlert(error: error).runModal() }
        boards.reloadLists(from: store)
    }

    /// Empties Recently Deleted for good, without asking.
    func deleteAllForGood() {
        boards.waitUntilIdle()
        do {
            try store.deleteAllForGood()
        } catch { NSAlert(error: error).runModal() }
        boards.reloadLists(from: store)
    }

    // MARK: Overview

    var isShowingBoards: Bool { overview != nil }
    var boardsModel: BoardsModel { boards }

    @objc func showBoards(_ sender: Any?) {
        if !window.isVisible { showWindow() }
        guard overview == nil else { hideOverview(); return }
        guard finishBoard() else { return }
        // A blank board was just removed from disk, but stays open to come back to.
        if canvas.document.nodes.isEmpty, board.name == BoardFile.defaultName { boardWasChanged = false }
        boards.current = board.id
        boards.renaming = nil
        boards.showsDeleted = false
        let dark = canvas.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        boards.refresh(from: store, dark: dark)
        let view = NSHostingView(rootView: BoardsView(model: boards, actions: BoardsActions(
            new: { [weak self] in self?.newBoard(nil) }, open: { [weak self] in self?.openBoard($0) },
            rename: { [weak self] in self?.renameBoard($0, to: $1) },
            trash: { [weak self] in self?.trashBoard($0) },     // it waits in Recently Deleted, so no question
            putBack: { [weak self] in self?.putBackBoard($0, open: $1) },
            deleteForGood: { [weak self] in self?.askToDeleteBoard($0) },
            deleteAll: { [weak self] in self?.askToDeleteAll() },
            close: { [weak self] in
                guard let self else { return }
                // Escape while renaming only cancels that, and in Recently Deleted it goes back to the boards.
                if boards.renaming != nil { boards.renaming = nil }
                else if boards.showsDeleted { boards.showsDeleted = false }
                else { hideOverview() }
            })))
        guard let content = window.contentView else { return }
        content.subviews.forEach { $0.isHidden = true }     // the canvas must not get keys, clicks or drops meanwhile
        view.sizingOptions = []
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        overview = view
        updateTitle()     // the overview has its own heading
        window.makeFirstResponder(view)
    }

    func hideOverview() {
        guard let view = overview else { return }
        overview = nil
        view.removeFromSuperview()
        updateTitle()
        window.contentView?.subviews.forEach { $0.isHidden = false }
        window.makeFirstResponder(canvas)
    }

    // MARK: Saving

    private func scheduleSave(board changed: Bool) {
        if changed { boardNeedsSaving = true; boardWasChanged = true } else { cameraNeedsSaving = true }
        guard saveTimer == nil else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in self?.saveNow() }
    }

    private func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        if boardNeedsSaving {
            board.items = canvas.document.nodes.map(\.item)
            board.modified = Date()
            store.save(board)
        }
        if boardNeedsSaving || cameraNeedsSaving { store.saveCamera(canvas.camera, for: board.id) }
        boardNeedsSaving = false
        cameraNeedsSaving = false
    }

    private func savingFailed(_ error: Error, always: Bool = false) {
        boardNeedsSaving = true     // try again with the next change
        guard always || !didWarnAboutSaving else { return }
        didWarnAboutSaving = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your drawing could not be saved."
        alert.informativeText = "\(error.localizedDescription)\n\nSprawl will keep trying while you draw."
        alert.runModal()
    }

    // MARK: Window

    private func makeWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        updateTitle()
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 900, height: 480)
        window.tabbingMode = .disallowed
        window.center()
        if AppDelegate.staysInBackground {
            window.alphaValue = 0           // see-through, and the mouse goes past it
            window.ignoresMouseEvents = true
        } else {
            window.setFrameAutosaveName("Main")
        }

        let actions = CanvasActions(
            undo: { [canvas] in canvas.undo(nil) }, redo: { [canvas] in canvas.redo(nil) },
            zoomIn: { [canvas] in canvas.zoomIn(nil) }, zoomOut: { [canvas] in canvas.zoomOut(nil) },
            resetView: { [canvas] in canvas.resetView(nil) },
            bringToFront: { [canvas] in canvas.bringToFront(nil) }, sendToBack: { [canvas] in canvas.sendToBack(nil) },
            duplicate: { [canvas] in canvas.duplicate(nil) }, delete: { [canvas] in canvas.delete(nil) })
        let toolBar = NSHostingView(rootView: ToolBar(state: state, actions: actions))
        let optionBar = NSHostingView(rootView: OptionBar(state: state, actions: actions))
        let zoomBar = NSHostingView(rootView: ZoomBar(state: state, zoom: state.zoom, actions: actions))
        let boardBar = NSHostingView(rootView: BoardBar(showBoards: { [weak self] in self?.showBoards(nil) }, newBoard: { [weak self] in self?.newBoard(nil) }))
        let messageBar = NSHostingView(rootView: MessageBar(state: state))

        let content = ContentView()
        content.canvas = canvas
        canvas.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(canvas)
        for bar in [toolBar, optionBar, zoomBar, boardBar, messageBar] as [NSView] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(bar)
        }
        window.contentView = content
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            toolBar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toolBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            optionBar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            optionBar.bottomAnchor.constraint(equalTo: toolBar.topAnchor),
            zoomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            zoomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            boardBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            boardBar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: -12),
            messageBar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            messageBar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 32),
        ])
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        /// One item per entry of a list, with its position as the tag.
        func list(_ title: String, _ entries: [String], _ action: Selector, more: [NSMenuItem] = []) -> NSMenuItem {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for (i, entry) in entries.enumerated() {
                let choice = item(entry, action)
                choice.tag = i
                submenu.addItem(choice)
            }
            more.forEach(submenu.addItem)
            holder.submenu = submenu
            return holder
        }
        // ⌘= is where "+" sits on US keyboards.
        let zoomInAlternative = item("Zoom In", #selector(CanvasView.zoomIn(_:)), "=")
        zoomInAlternative.isHidden = true
        zoomInAlternative.allowsKeyEquivalentWhenHidden = true

        menu("Sprawl", [
            item("About Sprawl", #selector(showAbout(_:))),
            item("Check for Updates…", #selector(checkForUpdates(_:))),
            item("Check for Updates Automatically", #selector(toggleAutomaticUpdates(_:))),
            .separator(),
            list("Open From Anywhere", GlobalShortcut.Choice.allCases.map(\.title), #selector(pickShortcut(_:))),
            .separator(),
            item("Hide Sprawl", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Sprawl", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("New Board", #selector(newBoard(_:)), "n"),
            list("New Page", Page.presets.map(\.title), #selector(newPage(_:)),
                 more: [.separator(), item("Custom Size…", #selector(newCustomPage(_:)))]),
            item("All Boards", #selector(showBoards(_:)), "o"),
            .separator(),
            item("Save As PNG or PDF…", #selector(CanvasView.saveAs(_:)), "s"),
            item("Copy as Image", #selector(CanvasView.copyAsImage(_:)), "c", [.command, .shift]),
        ])
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        menu("Edit", [
            item("Undo", #selector(CanvasView.undo(_:)), "z"),
            item("Redo", #selector(CanvasView.redo(_:)), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(CanvasView.cut(_:)), "x"),
            item("Copy", #selector(CanvasView.copy(_:)), "c"),
            item("Paste", #selector(CanvasView.paste(_:)), "v"),
            item("Duplicate", #selector(CanvasView.duplicate(_:)), "d"),
            item("Delete", #selector(CanvasView.delete(_:))),
            item("Select All", #selector(CanvasView.selectAll(_:)), "a"),
            item("Select Area", #selector(CanvasView.selectArea(_:)), "a", [.command, .shift]),
            .separator(),
            item("Bring to Front", #selector(CanvasView.bringToFront(_:)), up, [.command, .shift]),
            item("Send to Back", #selector(CanvasView.sendToBack(_:)), down, [.command, .shift]),
            .separator(),
            item("Smooth Lines", #selector(CanvasView.toggleSmoothing(_:))),
        ])
        menu("Tools", Tool.allCases.enumerated().map { i, tool in
            let choice = item("\(tool.title) (\(tool.key))", #selector(CanvasView.pickTool(_:)))
            choice.tag = i
            return choice
        })
        menu("View", [
            list("Paper", Paper.allCases.map(\.rawValue.capitalized), #selector(CanvasView.pickPaper(_:))),
            list("Grid", Grid.allCases.map(\.rawValue.capitalized), #selector(CanvasView.pickGrid(_:))),
            .separator(),
            item("Zoom In", #selector(CanvasView.zoomIn(_:)), "+"),
            zoomInAlternative,
            item("Zoom Out", #selector(CanvasView.zoomOut(_:)), "-"),
            item("Reset Zoom", #selector(CanvasView.resetView(_:)), "0"),
            item("Show Everything", #selector(CanvasView.showEverything(_:)), "9"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }
}
