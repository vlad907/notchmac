import AppKit
import Testing
@testable import PerchKit

private func makeItem(_ text: String, pinned: Bool = false) -> ClipboardItem {
    ClipboardItem(
        id: UUID(), kind: .text, text: text, fingerprint: text,
        date: Date(timeIntervalSinceReferenceDate: 0), sourceName: "Notes", pinned: pinned
    )
}

@Suite struct ClipboardHistoryTests {
    @Test func newestComesFirstAndTheOldestFallsOff() {
        var history = ClipboardHistory(limit: 2)
        for text in ["a", "b", "c"] { history.insert(makeItem(text)) }
        #expect(history.items.map(\.text) == ["c", "b"])
    }

    @Test func copyingTheSameThingAgainMovesItUp() {
        var history = ClipboardHistory(limit: 10)
        let first = history.insert(makeItem("a"))
        history.togglePin(first)
        history.insert(makeItem("b"))
        let again = history.insert(makeItem("a"))
        #expect(again == first)
        #expect(history.items.map(\.text) == ["a", "b"])
        #expect(history.items[0].pinned)
    }

    @Test func pinnedItemsStayOnTopAndSurviveTheLimitAndClearing() {
        var history = ClipboardHistory(limit: 2)
        let kept = history.insert(makeItem("keep"))
        history.togglePin(kept)
        for text in ["a", "b", "c"] { history.insert(makeItem(text)) }
        #expect(history.ordered.map(\.text) == ["keep", "c", "b"])
        history.clearUnpinned()
        #expect(history.items.map(\.text) == ["keep"])
    }

    @Test func searchIgnoresCaseAndAccents() {
        var history = ClipboardHistory(limit: 10)
        history.insert(makeItem("Café menu"))
        history.insert(makeItem("Invoice"))
        #expect(history.search("cafe").map(\.text) == ["Café menu"])
        #expect(history.search("  ").count == 2)
        #expect(history.search("notes").count == 2)
    }

    @Test func titles() {
        #expect(makeItem("\n\n  first line \nsecond").title == "first line")
        var files = makeItem("")
        files.kind = .files
        files.files = ["/tmp/a.txt", "/tmp/b.txt", "/tmp/c.txt"]
        #expect(files.title == "a.txt and 2 more")
    }
}

@Suite struct ClipboardRulesTests {
    @Test func passwordsAreRecognisedByTheirMarker() {
        #expect(ClipboardRules.isPrivate(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        #expect(ClipboardRules.isPrivate(types: ["org.nspasteboard.TransientType"]))
        #expect(!ClipboardRules.isPrivate(types: ["public.utf8-plain-text"]))
    }

    @Test func links() {
        #expect(ClipboardRules.isLink("https://example.com/a?b=c"))
        #expect(ClipboardRules.isLink(" mailto:someone@example.com\n"))
        #expect(!ClipboardRules.isLink("see https://example.com"))
        #expect(!ClipboardRules.isLink("note: hello"))
        #expect(!ClipboardRules.isLink("https://"))
    }

    @Test func blankAndEnormousContentsAreRefused() {
        #expect(ClipboardRules.accepts(.text("hi")))
        #expect(!ClipboardRules.accepts(.text(" \n ")))
        #expect(!ClipboardRules.accepts(.text(String(repeating: "x", count: ClipboardRules.maxTextLength + 1))))
        #expect(!ClipboardRules.accepts(.image(Data())))
        #expect(!ClipboardRules.accepts(.files([])))
    }
}

@MainActor
final class FakeClipboard: ClipboardAccess {
    var changeCount = 5
    var isBlocked = false
    var content: ClipboardContent?
    var markers: [String] = []
    var reads = 0
    var written: [ClipboardContent] = []

    func copy(_ content: ClipboardContent, markers: [String] = []) {
        self.content = content
        self.markers = markers
        changeCount += 1
    }

    func types() -> [String] { markers }

    func read() -> ClipboardContent? {
        reads += 1
        return content
    }

    func write(_ content: ClipboardContent) -> Bool {
        written.append(content)
        copy(content)
        return true
    }
}

@MainActor
final class FakePaster: PasteSending {
    var isAllowed = true
    var pastes = 0
    func paste() { pastes += 1 }
}

@MainActor
@Suite struct ClipboardViewModelTests {
    @MainActor
    final class Front {
        var app = ClipboardSource(bundleID: "com.apple.Notes", name: "Notes")
    }

    private let defaults: UserDefaults
    private let directory: URL
    private let scheduler = ManualScheduler()
    private let clipboard = FakeClipboard()
    private let paster = FakePaster()
    private let overlays = FakeOverlays()
    private let keys = FakeHotkeys()
    private let front = Front()

    init() {
        let name = "perch.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    private func makeModel(active: Bool = true) -> ClipboardViewModel {
        let front = front
        let context = ModuleContext(
            moduleID: "clipboard",
            defaults: defaults,
            storageDirectory: directory,
            scheduler: scheduler,
            overlays: overlays,
            hotkeys: HotkeyCenter(registrar: keys, defaults: defaults),
            liveActivitySink: { _ in }
        )
        let model = ClipboardViewModel(
            context: context, clipboard: clipboard, paster: paster,
            source: { front.app }, displays: { [.zero] }
        )
        if active { model.activate() }
        return model
    }

    private func copy(_ text: String, markers: [String] = []) {
        clipboard.copy(.text(text), markers: markers)
        scheduler.advance(by: 0.6)
    }

    private func texts(_ model: ClipboardViewModel) -> [String?] { model.history.items.map(\.text) }

    private func image() -> Data {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return bitmap.tiffRepresentation!
    }

    // MARK: - Recording

    @Test func recordsCopiesButNotWhatWasThereBefore() {
        clipboard.content = .text("before")
        let model = makeModel()
        scheduler.advance(by: 2)
        #expect(model.history.items.isEmpty)
        #expect(clipboard.reads == 0)

        copy("one")
        copy("https://example.com")
        #expect(texts(model) == ["https://example.com", "one"])
        #expect(model.history.items.map(\.kind) == [.link, .text])
        #expect(model.history.items[0].sourceName == "Notes")
    }

    @Test func readsTheClipboardOnlyWhenItChanged() {
        let model = makeModel()
        copy("one")
        scheduler.advance(by: 30)
        #expect(clipboard.reads == 1)
        #expect(model.history.items.count == 1)
    }

    @Test func passwordsAndExcludedAppsAreNeverEvenRead() {
        let model = makeModel()
        copy("hunter2", markers: ["org.nspasteboard.ConcealedType"])
        front.app = ClipboardSource(bundleID: "com.apple.Passwords", name: "Passwords")
        copy("hunter3")
        #expect(model.history.items.isEmpty)
        #expect(clipboard.reads == 0)

        front.app = ClipboardSource(bundleID: "com.example.secret", name: "Secret")
        model.setExcluded("com.example.secret", true)
        copy("hunter4")
        #expect(clipboard.reads == 0)
        #expect(makeModel(active: false).excludedApps.contains("com.example.secret"))
    }

    @Test func imagesAreConvertedMeasuredAndCanBeTurnedOff() async {
        let model = makeModel()
        clipboard.copy(.image(image()))
        scheduler.advance(by: 0.6)
        await model.imageTask?.value
        #expect(model.history.items.map(\.title) == ["Image 4 × 3"])
        #expect(model.thumbnail(for: model.history.items[0]) != nil)

        model.choose(model.history.items[0])
        guard case .image(let png)? = clipboard.written.last else { Issue.record("no image written"); return }
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))

        model.recordsImages = false
        model.clear()
        clipboard.copy(.image(image()))
        scheduler.advance(by: 0.6)
        await model.imageTask?.value
        #expect(model.history.items.isEmpty)
    }

    // MARK: - Pasting

    @Test func choosingAnItemCopiesPastesAndMovesItUpWithoutRecordingItTwice() {
        let model = makeModel()
        copy("one")
        copy("two")
        model.togglePicker()
        model.choose(model.history.items[1])
        #expect(!overlays.isShowing)
        #expect(clipboard.written == [.text("one")])
        #expect(paster.pastes == 0)
        scheduler.advance(by: 2)
        #expect(paster.pastes == 1)
        #expect(texts(model) == ["one", "two"])
        #expect(clipboard.reads == 2)
    }

    @Test func withoutPermissionItStopsAtTheClipboard() {
        paster.isAllowed = false
        let model = makeModel()
        copy("one")
        model.choose(model.history.items[0])
        scheduler.advance(by: 2)
        #expect(clipboard.written == [.text("one")])
        #expect(paster.pastes == 0)
        #expect(!model.canPaste)
    }

    // MARK: - Picker

    @Test func theShortcutOpensAndClosesThePicker() {
        let model = makeModel()
        copy("one")
        let combo = ClipboardViewModel.openAction.defaultCombo!
        keys.press(combo)
        #expect(model.isPickerOpen && overlays.isShowing)
        #expect(model.selectedID == model.history.items[0].id)
        keys.press(combo)
        #expect(!model.isPickerOpen && !overlays.isShowing)
    }

    @Test func arrowsMoveTheSelectionAndReturnPastesIt() {
        let model = makeModel()
        ["one", "two", "three"].forEach { copy($0) }
        model.togglePicker()
        model.handle(.up)
        model.handle(.down)
        model.handle(.down)
        model.handle(.down)
        model.handle(.up)
        model.handle(.choose)
        #expect(clipboard.written == [.text("two")])
    }

    @Test func typingSearchesAndNumbersPickFromWhatIsShown() {
        let model = makeModel()
        ["apple", "banana", "apricot"].forEach { copy($0) }
        model.togglePicker()
        model.handle(.text("a"))
        model.handle(.text("p"))
        #expect(model.visible.map(\.text) == ["apricot", "apple"])
        model.handle(.text("x"))
        #expect(model.visible.isEmpty)
        model.handle(.choose)
        #expect(model.isPickerOpen)
        model.handle(.backspace)
        model.handle(.number(7))
        #expect(clipboard.written.isEmpty)
        model.handle(.number(2))
        #expect(clipboard.written == [.text("apple")])

        // The next time it opens, the search is empty again and the latest
        // copy is selected, even below a pinned one.
        model.togglePin(model.history.items[2].id)
        model.togglePicker()
        #expect(model.query.isEmpty)
        #expect(model.visible[0].pinned)
        #expect(model.selectedID == model.visible[1].id)
    }

    @Test func deletingKeepsTheSelectionInPlace() {
        let model = makeModel()
        ["one", "two", "three"].forEach { copy($0) }
        model.togglePicker()
        model.handle(.down)
        model.handle(.delete)
        #expect(texts(model) == ["three", "one"])
        #expect(model.selectedID == model.history.items[1].id)
        model.handle(.togglePin)
        #expect(model.visible.map(\.text) == ["one", "three"])
    }

    @Test func aDisplayWithoutANotchDoesNotLeaveThePickerHalfOpen() {
        overlays.contentRect = nil
        let model = makeModel()
        model.togglePicker()
        #expect(!model.isPickerOpen)
    }

    // MARK: - Storage

    @Test func theHistoryComesBackAfterARestart() async {
        let model = makeModel()
        copy("one")
        clipboard.copy(.image(image()))
        scheduler.advance(by: 0.6)
        await model.imageTask?.value
        model.togglePin(model.history.items[1].id)
        model.deactivate()

        let reopened = makeModel(active: false)
        #expect(reopened.history.items.map(\.kind) == [.image, .text])
        #expect(reopened.history.items[1].pinned)
        #expect(reopened.thumbnail(for: reopened.history.items[0]) != nil)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func filesAreReadableByThisUserOnly() throws {
        let model = makeModel()
        copy("one")
        model.deactivate()
        let file = directory.appendingPathComponent("history.json").path
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(folder == 0o700)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func memoryOnlyDeletesTheFilesAndKeepsWorking() async {
        let model = makeModel()
        copy("one")
        clipboard.copy(.image(image()))
        scheduler.advance(by: 2)
        await model.imageTask?.value
        model.keepsOnDisk = false
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(model.history.items.count == 2)
        model.choose(model.history.items[0])
        guard case .image? = clipboard.written.last else { Issue.record("image lost"); return }
        copy("three")
        model.deactivate()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(makeModel(active: false).history.items.isEmpty)
    }

    @Test func clearingRemovesDeletedItemsFromDisk() async {
        let model = makeModel()
        clipboard.copy(.image(image()))
        scheduler.advance(by: 0.6)
        await model.imageTask?.value
        model.clear()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        #expect(files == ["history.json"])
        #expect(makeModel(active: false).history.items.isEmpty)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func turningTheModuleOffStopsEverything() {
        let model = makeModel()
        copy("one")
        model.togglePicker()
        model.deactivate()
        #expect(scheduler.pendingCount == 0)
        #expect(keys.handlers.isEmpty)
        #expect(!overlays.isShowing)
        copy("two")
        #expect(texts(model) == ["one"])
        try? FileManager.default.removeItem(at: directory)
    }
}
