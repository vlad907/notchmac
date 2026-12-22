import AppKit
import Carbon.HIToolbox
import Combine

/// A key plus modifiers, for example ⌃⌥←.
public struct KeyCombo: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        // The raw values are Carbon's, which is what registration takes.
        public static let command = Modifiers(rawValue: UInt32(cmdKey))
        public static let shift = Modifiers(rawValue: UInt32(shiftKey))
        public static let option = Modifiers(rawValue: UInt32(optionKey))
        public static let control = Modifiers(rawValue: UInt32(controlKey))
    }

    public var keyCode: UInt32
    public var modifiers: Modifiers

    public init(_ keyCode: Int, _ modifiers: Modifiers) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = modifiers
    }

    /// The combination a key press represents.
    public init(event: NSEvent) {
        var modifiers: Modifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        self.init(Int(event.keyCode), modifiers)
    }

    /// Shortcuts work in every app, so one without ⌘, ⌃ or ⌥ would swallow
    /// ordinary typing. Function keys are the exception.
    public var isUsable: Bool {
        !modifiers.isDisjoint(with: [.command, .control, .option]) || Self.functionKeys[Int(keyCode)] != nil
    }

    // MARK: - Storage

    public var storageValue: String { "\(keyCode):\(modifiers.rawValue)" }

    public init?(storageValue: String) {
        let parts = storageValue.split(separator: ":")
        guard parts.count == 2, let code = UInt32(parts[0]), let raw = UInt32(parts[1]) else { return nil }
        keyCode = code
        modifiers = Modifiers(rawValue: raw)
    }

    // MARK: - Display

    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + keyName
    }

    private var keyName: String {
        let code = Int(keyCode)
        return Self.namedKeys[code]
            ?? Self.functionKeys[code]
            ?? Self.layoutCharacter(for: UInt16(truncatingIfNeeded: keyCode))
            ?? "Key \(code)"
    }

    private static let namedKeys: [Int: String] = [
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// What the key types on the user's current keyboard layout.
    private static func layoutCharacter(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}

/// Something a module lets the user trigger from the keyboard in any app.
public struct HotkeyAction: Equatable, Sendable {
    public let id: String
    public let title: String
    public let defaultCombo: KeyCombo?

    public init(id: String, title: String, defaultCombo: KeyCombo?) {
        self.id = id
        self.title = title
        self.defaultCombo = defaultCombo
    }
}

/// Registers one combination with the system. A protocol so the bookkeeping
/// can be tested without grabbing real keys.
@MainActor
public protocol HotkeyRegistering: AnyObject {
    /// Returns a token that releases the combination when cancelled, or `nil`
    /// if the system refused it.
    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) -> ScheduledTask?
}

/// Every module's global shortcuts: which are set, whether they are in effect,
/// and the user's changes to them.
@MainActor
public final class HotkeyCenter: ObservableObject {
    public enum Status: Equatable {
        case active
        /// No combination is set.
        case unset
        /// Another action, named here, already has this combination.
        case conflict(with: String)
        /// The system would not register it.
        case unavailable
    }

    public struct Entry: Identifiable {
        /// "module.action"
        public let id: String
        public let moduleID: String
        public let action: HotkeyAction
        public fileprivate(set) var combo: KeyCombo?
        public fileprivate(set) var status: Status
        fileprivate let handler: @MainActor () -> Void
    }

    @Published public private(set) var entries: [Entry] = []

    private let registrar: HotkeyRegistering
    private let defaults: UserDefaults
    private var registered: [String: (combo: KeyCombo, token: ScheduledTask)] = [:]
    private var suspensions = 0

    private static let cleared = "none"

    public init(registrar: HotkeyRegistering? = nil, defaults: UserDefaults = .standard) {
        self.registrar = registrar ?? CarbonHotkeyRegistrar()
        self.defaults = defaults
    }

    // MARK: - Modules

    public func add(_ action: HotkeyAction, moduleID: String, handler: @escaping @MainActor () -> Void) {
        let id = "\(moduleID).\(action.id)"
        guard !entries.contains(where: { $0.id == id }) else { return }
        entries.append(Entry(
            id: id, moduleID: moduleID, action: action,
            combo: savedCombo(id: id, fallback: action.defaultCombo),
            status: .unset, handler: handler
        ))
        reconcile()
    }

    /// Releases everything a module registered.
    public func removeAll(moduleID: String) {
        guard entries.contains(where: { $0.moduleID == moduleID }) else { return }
        entries.removeAll { $0.moduleID == moduleID }
        reconcile()
    }

    /// Takes a key for a short while, such as Esc while something is showing.
    /// Not listed or saved; cancel the token to give it back.
    func borrow(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) -> ScheduledTask? {
        registrar.register(combo, handler: handler)
    }

    // MARK: - Changing shortcuts

    /// The title of the action already using `combo`, other than `id`.
    public func owner(of combo: KeyCombo, excluding id: String) -> String? {
        entries.first { $0.id != id && $0.combo == combo }?.action.title
    }

    /// Sets a shortcut, or clears it with `nil`.
    public func setCombo(_ combo: KeyCombo?, for id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].combo = combo
        defaults.set(combo?.storageValue ?? Self.cleared, forKey: key(id))
        reconcile()
    }

    public func resetToDefault(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        defaults.removeObject(forKey: key(id))
        entries[index].combo = entries[index].action.defaultCombo
        reconcile()
    }

    // MARK: - Suspension

    /// Releases every shortcut while the user records a new one, so that keys
    /// already in use reach the recorder. Balance with `resume()`.
    public func suspend() {
        suspensions += 1
        reconcile()
    }

    public func resume() {
        suspensions = max(0, suspensions - 1)
        reconcile()
    }

    // MARK: - Private

    private func key(_ id: String) -> String { "hotkeys.\(id)" }

    private func savedCombo(id: String, fallback: KeyCombo?) -> KeyCombo? {
        guard let saved = defaults.string(forKey: key(id)) else { return fallback }
        return saved == Self.cleared ? nil : KeyCombo(storageValue: saved) ?? fallback
    }

    /// Brings the system registrations in line with `entries`. Where two
    /// actions share a combination, the first one listed keeps it.
    private func reconcile() {
        var owners: [KeyCombo: Entry] = [:]
        for entry in entries {
            if let combo = entry.combo, owners[combo] == nil { owners[combo] = entry }
        }

        // Release first, so a combination can move from one action to another.
        for (id, current) in registered where suspensions > 0 || owners[current.combo]?.id != id {
            current.token.cancel()
            registered[id] = nil
        }
        guard suspensions == 0 else { return }

        for index in entries.indices {
            let entry = entries[index]
            let status: Status
            if let combo = entry.combo {
                if let owner = owners[combo], owner.id != entry.id {
                    status = .conflict(with: owner.action.title)
                } else if registered[entry.id] != nil {
                    status = .active
                } else if let token = registrar.register(combo, handler: entry.handler) {
                    registered[entry.id] = (combo, token)
                    status = .active
                } else {
                    status = .unavailable
                }
            } else {
                status = .unset
            }
            if entries[index].status != status { entries[index].status = status }
        }
    }
}

/// Global shortcuts through the system's hot key API. It delivers only the
/// registered combinations, so Perch never sees anything else that is typed,
/// and it needs no permission.
@MainActor
final class CarbonHotkeyRegistrar: HotkeyRegistering {
    private final class Token: ScheduledTask {
        private var reference: EventHotKeyRef?
        private let onCancel: () -> Void

        init(reference: EventHotKeyRef, onCancel: @escaping () -> Void) {
            self.reference = reference
            self.onCancel = onCancel
        }

        func cancel() {
            guard let reference else { return }
            UnregisterEventHotKey(reference)
            self.reference = nil
            onCancel()
        }
    }

    private static let signature: OSType = 0x50524348 // "PRCH"
    /// The system calls a C function, which can only find handlers through a static.
    private static var handlers: [UInt32: @MainActor () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var isInstalled = false

    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) -> ScheduledTask? {
        Self.installIfNeeded()
        let id = Self.nextID
        Self.nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.modifiers.rawValue,
            EventHotKeyID(signature: Self.signature, id: id),
            GetEventDispatcherTarget(), 0, &reference
        )
        guard status == noErr, let reference else { return nil }
        Self.handlers[id] = handler
        return Token(reference: reference) {
            MainActor.assumeIsolated { Self.handlers[id] = nil }
        }
    }

    private static func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hotkey = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkey
            )
            guard status == noErr else { return status }
            let id = hotkey.id
            MainActor.assumeIsolated { CarbonHotkeyRegistrar.handlers[id]?() }
            return noErr
        }, 1, &type, nil, nil)
    }
}
