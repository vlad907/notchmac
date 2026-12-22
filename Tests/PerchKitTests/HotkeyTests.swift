import Carbon.HIToolbox
import Foundation
import Testing
@testable import PerchKit

@Suite struct KeyComboTests {
    @Test func displaysModifiersInTheUsualOrder() {
        #expect(KeyCombo(kVK_LeftArrow, [.option, .control]).display == "⌃⌥←")
        #expect(KeyCombo(kVK_F5, [.command, .shift, .option, .control]).display == "⌃⌥⇧⌘F5")
    }

    @Test func survivesStorage() {
        let combo = KeyCombo(kVK_ANSI_V, [.command, .shift])
        #expect(KeyCombo(storageValue: combo.storageValue) == combo)
        #expect(KeyCombo(storageValue: "rubbish") == nil)
        #expect(KeyCombo(storageValue: "1:x") == nil)
    }

    @Test func plainKeysAreNotUsableButFunctionKeysAre() {
        #expect(!KeyCombo(kVK_ANSI_A, []).isUsable)
        #expect(!KeyCombo(kVK_ANSI_A, .shift).isUsable)
        #expect(KeyCombo(kVK_ANSI_A, .control).isUsable)
        #expect(KeyCombo(kVK_F6, []).isUsable)
    }
}

@MainActor
final class FakeHotkeys: HotkeyRegistering {
    final class Token: ScheduledTask {
        private let onCancel: () -> Void
        init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
        func cancel() { onCancel() }
    }

    private(set) var handlers: [KeyCombo: @MainActor () -> Void] = [:]
    var refused: Set<KeyCombo> = []

    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) -> ScheduledTask? {
        guard !refused.contains(combo), handlers[combo] == nil else { return nil }
        handlers[combo] = handler
        return Token { [weak self] in MainActor.assumeIsolated { self?.handlers[combo] = nil } }
    }

    func press(_ combo: KeyCombo) { handlers[combo]?() }
}

@MainActor
@Suite struct HotkeyCenterTests {
    @MainActor
    final class Log {
        var fired: [String] = []
    }

    private let defaults: UserDefaults
    private let keys = FakeHotkeys()
    private let log = Log()
    private let left = KeyCombo(kVK_LeftArrow, [.control, .option])
    private let right = KeyCombo(kVK_RightArrow, [.control, .option])

    init() {
        let suite = "perch.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeCenter() -> HotkeyCenter {
        let center = HotkeyCenter(registrar: keys, defaults: defaults)
        let log = log
        center.add(HotkeyAction(id: "left", title: "Left", defaultCombo: left), moduleID: "windows") { log.fired.append("left") }
        center.add(HotkeyAction(id: "right", title: "Right", defaultCombo: right), moduleID: "windows") { log.fired.append("right") }
        return center
    }

    @Test func aRegisteredShortcutRunsItsAction() {
        let center = makeCenter()
        keys.press(left)
        #expect(log.fired == ["left"])
        #expect(center.entries.map(\.status) == [.active, .active])
    }

    @Test func aChangedShortcutReplacesTheOldOneAndIsRemembered() {
        let new = KeyCombo(kVK_ANSI_H, [.control, .option])
        makeCenter().setCombo(new, for: "windows.left")
        #expect(keys.handlers[left] == nil)
        keys.press(new)
        #expect(log.fired == ["left"])

        let reopened = HotkeyCenter(registrar: FakeHotkeys(), defaults: defaults)
        reopened.add(HotkeyAction(id: "left", title: "Left", defaultCombo: left), moduleID: "windows") {}
        #expect(reopened.entries.first?.combo == new)
    }

    @Test func aClearedShortcutStaysClearedUntilReset() {
        let center = makeCenter()
        center.setCombo(nil, for: "windows.left")
        #expect(center.entries[0].status == .unset)
        #expect(keys.handlers[left] == nil)

        let reopened = HotkeyCenter(registrar: FakeHotkeys(), defaults: defaults)
        reopened.add(HotkeyAction(id: "left", title: "Left", defaultCombo: left), moduleID: "windows") {}
        #expect(reopened.entries[0].combo == nil)

        center.resetToDefault("windows.left")
        #expect(center.entries[0].combo == left)
        #expect(center.entries[0].status == .active)
    }

    @Test func aDuplicateIsReportedAndTheFirstActionKeepsIt() {
        let center = makeCenter()
        #expect(center.owner(of: left, excluding: "windows.right") == "Left")
        #expect(center.owner(of: left, excluding: "windows.left") == nil)
        center.setCombo(left, for: "windows.right")
        #expect(center.entries[1].status == .conflict(with: "Left"))
        keys.press(left)
        #expect(log.fired == ["left"])

        // Once the first lets go, the second takes over.
        center.setCombo(nil, for: "windows.left")
        #expect(center.entries[1].status == .active)
        keys.press(left)
        #expect(log.fired == ["left", "right"])
    }

    @Test func aRefusalFromTheSystemIsReported() {
        keys.refused = [left]
        #expect(makeCenter().entries[0].status == .unavailable)
    }

    @Test func suspendingReleasesEveryKeyAndResumingTakesThemBack() {
        let center = makeCenter()
        center.suspend()
        #expect(keys.handlers.isEmpty)
        center.resume()
        #expect(keys.handlers.count == 2)
    }

    @Test func removingAModuleReleasesOnlyItsKeys() {
        let center = makeCenter()
        let clip = KeyCombo(kVK_ANSI_V, [.command, .shift])
        center.add(HotkeyAction(id: "open", title: "Open", defaultCombo: clip), moduleID: "clipboard") {}
        center.removeAll(moduleID: "windows")
        #expect(Array(keys.handlers.keys) == [clip])
        #expect(center.entries.map(\.id) == ["clipboard.open"])
    }
}

@MainActor
@Suite struct CheatSheetTests {
    private let defaults: UserDefaults
    private let keys = FakeHotkeys()
    private let overlays = FakeOverlays()

    init() {
        let name = "perch.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    private func sheet(_ center: HotkeyCenter, order: [String] = ["windows", "clipboard"]) -> CheatSheet {
        CheatSheet(entries: center.entries, order: order) { $0.capitalized }
    }

    @Test func itListsWhatIsInEffectWithTheUsersOwnKeys() {
        let center = HotkeyCenter(registrar: keys, defaults: defaults)
        for command in SnapCommand.allCases { center.add(command.hotkey, moduleID: "windows") {} }
        center.setCombo(KeyCombo(kVK_F5, []), for: "windows.left")
        center.setCombo(nil, for: "windows.right")
        let sections = sheet(center).columns.flatMap { $0 }
        #expect(sections.map(\.title) == ["Windows", "While switching windows"])
        #expect(sections[0].rows.count == SnapCommand.allCases.count - 1)
        #expect(sections[0].rows[0] == CheatSheet.Row(keys: "F5", title: "Move left"))
    }

    @Test func sectionsShareTwoColumnsAndPickerKeysComeWithTheClipboard() {
        let center = HotkeyCenter(registrar: keys, defaults: defaults)
        for command in SnapCommand.allCases { center.add(command.hotkey, moduleID: "windows") {} }
        center.add(ClipboardViewModel.openAction, moduleID: "clipboard") {}
        center.add(CheatSheetController.action, moduleID: CheatSheet.shellID) {}
        let sheet = sheet(center)
        #expect(sheet.columns.map { $0.map(\.title) } == [["Windows"], ["While switching windows", "Clipboard", "In clipboard history", "Perch"]])
        #expect(sheet.size.width == 628)
        #expect(sheet.size.height < 400)
    }

    @Test func theShortcutOpensAndClosesIt() {
        let center = HotkeyCenter(registrar: keys, defaults: defaults)
        let modules = ModuleStore(
            types: [], defaults: defaults, scheduler: ManualScheduler(), storageRoot: FileManager.default.temporaryDirectory
        )
        let controller = CheatSheetController(
            hotkeys: center, modules: modules, overlays: overlays, displays: { [.zero] }, openSettings: {}
        )
        let combo = CheatSheetController.action.defaultCombo!
        keys.press(combo)
        #expect(controller.isOpen && overlays.isShowing)
        keys.press(combo)
        #expect(!controller.isOpen && !overlays.isShowing)
    }

    @Test func noTwoDefaultShortcutsClash() {
        let combos = SnapCommand.allCases.map(\.hotkey.defaultCombo)
            + [ClipboardViewModel.openAction.defaultCombo, CheatSheetController.action.defaultCombo]
        #expect(Set(combos).count == combos.count)
    }
}
