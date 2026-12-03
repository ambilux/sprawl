import AppKit
import Carbon.HIToolbox

/// A key combination that works in every app. Uses the Mac's hot keys, which need no special permission
/// and only ever tell us about this one combination.
final class GlobalShortcut {
    enum Choice: String, CaseIterable {
        case optionSpace, shiftOptionSpace, off

        var title: String {
            switch self {
            case .optionSpace: "⌥ Space"
            case .shiftOptionSpace: "⇧⌥ Space"
            case .off: "Off"
            }
        }
        fileprivate var modifiers: Int {
            switch self {
            case .optionSpace: optionKey
            case .shiftOptionSpace: optionKey | shiftKey
            case .off: 0
            }
        }
    }

    private static let defaultsKey = "globalShortcut"
    private let action: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private(set) var choice: Choice

    init(action: @escaping () -> Void) {
        self.action = action
        choice = Choice(rawValue: UserDefaults.standard.string(forKey: GlobalShortcut.defaultsKey) ?? "") ?? .optionSpace
    }

    deinit { stop() }

    /// Remembers the choice and uses it right away. Returns false if the Mac refuses the combination.
    @discardableResult
    func use(_ new: Choice) -> Bool {
        choice = new
        UserDefaults.standard.set(new.rawValue, forKey: GlobalShortcut.defaultsKey)
        return start()
    }

    @discardableResult
    func start() -> Bool {
        stop()
        guard choice != .off else { return true }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            guard let me else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalShortcut>.fromOpaque(me).takeUnretainedValue().action()
            return noErr
        }, 1, &event, me, &handler)
        guard installed == noErr else { return false }
        let id = EventHotKeyID(signature: OSType(0x5350_524C), id: 1)       // "SPRL"
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(choice.modifiers), id, GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { stop() }
        return status == noErr
    }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
