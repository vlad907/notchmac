import AppKit
import Carbon.HIToolbox
import Combine

/// A key press in the picker, reduced to what the picker cares about.
enum PickerKey: Equatable {
    case up, down, choose, close, backspace, togglePin, delete
    /// ⌘1 to ⌘9.
    case number(Int)
    case text(String)

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case kVK_UpArrow: self = .up
        case kVK_DownArrow: self = .down
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .choose
        case kVK_Escape: self = .close
        case kVK_Delete: self = flags == .command ? .delete : .backspace
        default:
            if flags == .command {
                let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if key == "p" {
                    self = .togglePin
                } else if let number = Int(key), (1...9).contains(number) {
                    self = .number(number)
                } else {
                    return nil
                }
            } else if !flags.contains(.command), !flags.contains(.control),
                      let text = event.characters, !text.isEmpty,
                      // Function and navigation keys report private-use characters.
                      text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
                self = .text(text)
            } else {
                return nil
            }
        }
    }
}

/// Remembers what is copied, and pastes from that history.
///
/// macOS does not announce clipboard changes, so this compares a counter twice
/// a second. The contents are read only when the counter has moved, and not at
/// all if they are marked private or come from an excluded app.
@MainActor
final class ClipboardViewModel: ObservableObject {
    @Published private(set) var history: ClipboardHistory
    @Published private(set) var query = ""
    @Published private(set) var selectedID: UUID?
    @Published private(set) var isPickerOpen = false
    /// Whether choosing an item can paste it, rather than only copy it.
    @Published private(set) var canPaste = false
    @Published private(set) var isBlocked = false

    @Published var limit: Int {
        didSet {
            guard limit != oldValue else { return }
            context.defaults.set(Double(limit), for: "limit")
            change { $0.setLimit(limit) }
        }
    }
    @Published var keepsOnDisk: Bool {
        didSet {
            guard keepsOnDisk != oldValue else { return }
            context.defaults.set(keepsOnDisk, for: "keepsOnDisk")
            storage.setPersistent(keepsOnDisk, items: history.items)
        }
    }
    @Published var recordsImages: Bool {
        didSet { context.defaults.set(recordsImages, for: "recordsImages") }
    }
    @Published private(set) var excludedApps: [String]

    static let pollInterval: TimeInterval = 0.5
    /// Lets the picker close and the app in front take the keyboard back.
    static let pasteDelay: TimeInterval = 0.12
    static let saveDelay: TimeInterval = 1
    static let pickerSize = CGSize(width: 480, height: 330)
    static let openAction = HotkeyAction(
        id: "open",
        title: "Show clipboard history",
        defaultCombo: KeyCombo(kVK_ANSI_V, [.command, .shift])
    )

    private let context: ModuleContext
    private let clipboard: ClipboardAccess
    private let paster: PasteSending
    private let source: @MainActor () -> ClipboardSource
    private let displays: @MainActor () -> [CGPoint]
    private let storage: ClipboardStorage

    private var lastChange = 0
    private var poll: ScheduledTask?
    private var pendingPaste: ScheduledTask?
    private var pendingSave: ScheduledTask?
    /// The image being converted, if any. Exposed so tests can wait for it.
    private(set) var imageTask: Task<Void, Never>?
    private var thumbnails: [UUID: NSImage] = [:]
    private var isActive = false

    init(
        context: ModuleContext,
        clipboard: ClipboardAccess? = nil,
        paster: PasteSending? = nil,
        source: @escaping @MainActor () -> ClipboardSource = ClipboardSource.frontmost,
        displays: @escaping @MainActor () -> [CGPoint] = ClipboardViewModel.systemDisplays
    ) {
        self.context = context
        self.clipboard = clipboard ?? SystemClipboard()
        self.paster = paster ?? SystemPaster()
        self.source = source
        self.displays = displays
        let defaults = context.defaults
        let limit = Int(defaults.double("limit", default: 100))
        let keepsOnDisk = defaults.bool("keepsOnDisk", default: true)
        self.limit = limit
        self.keepsOnDisk = keepsOnDisk
        recordsImages = defaults.bool("recordsImages", default: true)
        excludedApps = defaults.data("excludedApps")
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? ClipboardRules.defaultExcludedApps
        storage = ClipboardStorage(directory: context.storageDirectory, isPersistent: keepsOnDisk)
        history = ClipboardHistory(items: storage.load(), limit: limit)
    }

    /// Where to try to show the picker: the display with the pointer, then the others.
    static func systemDisplays() -> [CGPoint] {
        [NSEvent.mouseLocation] + NSScreen.screens.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
    }

    // MARK: - Module lifecycle

    func activate() {
        guard !isActive else { return }
        isActive = true
        // Whatever was copied before Perch started is not recorded.
        lastChange = clipboard.changeCount
        refreshAccess()
        context.addHotkey(Self.openAction) { [weak self] in self?.togglePicker() }
        schedulePoll()
    }

    func deactivate() {
        guard isActive else { return }
        closePicker()
        isActive = false
        context.removeHotkeys()
        poll?.cancel()
        poll = nil
        pendingPaste?.cancel()
        pendingPaste = nil
        imageTask?.cancel()
        imageTask = nil
        if pendingSave != nil { saveNow() }
    }

    func refreshAccess() {
        if canPaste != paster.isAllowed { canPaste = paster.isAllowed }
        if isBlocked != clipboard.isBlocked { isBlocked = clipboard.isBlocked }
    }

    // MARK: - Recording

    private func schedulePoll() {
        poll = context.scheduler.schedule(after: Self.pollInterval) { [weak self] in
            guard let self, self.isActive else { return }
            self.checkClipboard()
            self.schedulePoll()
        }
    }

    private func checkClipboard() {
        let change = clipboard.changeCount
        guard change != lastChange else { return }
        lastChange = change

        let source = source()
        if let id = source.bundleID, excludedApps.contains(id) { return }
        guard !clipboard.isBlocked, !ClipboardRules.isPrivate(types: clipboard.types()),
              let content = clipboard.read(), ClipboardRules.accepts(content) else { return }

        switch content {
        case .text(let text):
            var item = makeItem(ClipboardRules.isLink(text) ? .link : .text, source: source)
            item.text = text
            item.fingerprint = ClipboardImage.fingerprint("text", Data(text.utf8))
            self.change { $0.insert(item) }
        case .files(let paths):
            var item = makeItem(.files, source: source)
            item.files = paths
            item.fingerprint = ClipboardImage.fingerprint("files", Data(paths.joined(separator: "\n").utf8))
            self.change { $0.insert(item) }
        case .image(let data):
            if recordsImages { recordImage(data, source: source) }
        }
    }

    private func recordImage(_ data: Data, source: ClipboardSource) {
        var item = makeItem(.image, source: source)
        let previous = imageTask
        imageTask = Task { [weak self] in
            // One at a time, so images copied in a row stay in order.
            await previous?.value
            let prepared = await Task.detached(priority: .utility) { () -> (ClipboardImage.Prepared, String)? in
                ClipboardImage.prepare(data).map { ($0, ClipboardImage.fingerprint("image", $0.png)) }
            }.value
            guard !Task.isCancelled, let self, self.isActive, let (image, fingerprint) = prepared else { return }
            item.imageWidth = image.width
            item.imageHeight = image.height
            item.fingerprint = fingerprint
            var updated = self.history
            // Save the data first, so an item is never listed without it.
            if updated.insert(item) == item.id { self.storage.setImage(image.png, for: item.id) }
            self.change { $0 = updated }
        }
    }

    private func makeItem(_ kind: ClipboardItem.Kind, source: ClipboardSource) -> ClipboardItem {
        ClipboardItem(
            id: UUID(), kind: kind, fingerprint: "", date: context.now(), sourceName: source.name, pinned: false
        )
    }

    // MARK: - Changing the history

    private func change(_ edit: (inout ClipboardHistory) -> Void) {
        var updated = history
        edit(&updated)
        guard updated != history else { return }
        history = updated
        let ids = Set(updated.items.map(\.id))
        thumbnails = thumbnails.filter { ids.contains($0.key) }
        guard pendingSave == nil else { return }
        pendingSave = context.scheduler.schedule(after: Self.saveDelay) { [weak self] in self?.saveNow() }
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        storage.save(history.items)
    }

    func togglePin(_ id: UUID) {
        change { $0.togglePin(id) }
    }

    func delete(_ id: UUID) {
        let index = visible.firstIndex { $0.id == id }
        change { $0.remove(id) }
        // Keep the selection where it was in the list.
        if selectedID == id, let index {
            let rest = visible
            selectedID = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
        }
        saveNow()
    }

    /// Forgets everything that is not pinned, on disk too.
    func clear() {
        change { $0.clearUnpinned() }
        saveNow()
    }

    func setExcluded(_ bundleID: String, _ excluded: Bool) {
        if excluded {
            guard !excludedApps.contains(bundleID) else { return }
            excludedApps.append(bundleID)
        } else {
            excludedApps.removeAll { $0 == bundleID }
        }
        context.defaults.set(try? JSONEncoder().encode(excludedApps), for: "excludedApps")
    }

    func thumbnail(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .image else { return nil }
        if let cached = thumbnails[item.id] { return cached }
        let image = storage.image(for: item.id).flatMap { ClipboardImage.thumbnail($0) }
        thumbnails[item.id] = image
        return image
    }

    // MARK: - Pasting

    /// Puts an item back on the clipboard and pastes it into the app in front.
    /// Without the Accessibility permission it stops at the clipboard.
    func choose(_ item: ClipboardItem) {
        guard isActive else { return }
        let content: ClipboardContent?
        switch item.kind {
        case .text, .link: content = item.text.map(ClipboardContent.text)
        case .files: content = item.files.map(ClipboardContent.files)
        case .image: content = storage.image(for: item.id).map(ClipboardContent.image)
        }
        let written = content.map(clipboard.write) ?? false
        // Perch's own change is not a new copy.
        lastChange = clipboard.changeCount
        closePicker()
        guard written else {
            NSSound.beep()
            return
        }
        change { history in
            var moved = item
            moved.date = context.now()
            history.insert(moved)
        }
        refreshAccess()
        guard canPaste else { return }
        pendingPaste?.cancel()
        pendingPaste = context.scheduler.schedule(after: Self.pasteDelay) { [weak self] in
            self?.pendingPaste = nil
            self?.paster.paste()
        }
    }

    // MARK: - Picker

    var visible: [ClipboardItem] { history.search(query) }

    var shortcut: String? { context.hotkeyDisplay(Self.openAction.id) }

    func togglePicker() {
        isPickerOpen ? closePicker() : openPicker()
    }

    private func openPicker() {
        guard isActive else { return }
        refreshAccess()
        query = ""
        // The latest copy, even when pinned items are listed above it.
        selectedID = history.items.first?.id
        let overlay = NotchOverlay(
            id: context.moduleID,
            contentSize: Self.pickerSize,
            keyboard: .init(
                onKey: { [weak self] event in
                    if let key = PickerKey(event: event) { self?.handle(key) }
                    // Unused keys are swallowed too, rather than beeping.
                    return true
                },
                onFocusLost: { [weak self] in self?.closePicker() }
            )
        ) {
            ClipboardPickerView(model: self)
        }
        isPickerOpen = displays().contains { context.overlays?.presentOverlay(overlay, at: $0) != nil }
    }

    func closePicker() {
        guard isPickerOpen else { return }
        isPickerOpen = false
        context.overlays?.dismissOverlay(id: context.moduleID)
    }

    func handle(_ key: PickerKey) {
        guard isPickerOpen else { return }
        let items = visible
        let selected = items.first { $0.id == selectedID }
        switch key {
        case .up: moveSelection(-1, in: items)
        case .down: moveSelection(1, in: items)
        case .choose: if let selected { choose(selected) }
        case .number(let number): if items.indices.contains(number - 1) { choose(items[number - 1]) }
        case .close: closePicker()
        case .togglePin: if let selected { togglePin(selected.id) }
        case .delete: if let selected { delete(selected.id) }
        case .backspace: if !query.isEmpty { setQuery(String(query.dropLast())) }
        case .text(let text): setQuery(query + text)
        }
    }

    private func setQuery(_ text: String) {
        query = text
        selectedID = visible.first?.id
    }

    private func moveSelection(_ offset: Int, in items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selectedID } ?? 0
        selectedID = items[min(max(0, current + offset), items.count - 1)].id
    }
}
