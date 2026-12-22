import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Every enabled module's global shortcuts, each of which can be recorded
/// again, cleared or put back to its default.
struct ShortcutsPane: View {
    @ObservedObject var hotkeys: HotkeyCenter
    @ObservedObject var modules: ModuleStore
    @StateObject private var recorder = ShortcutRecorder()

    private var moduleIDs: [String] {
        (modules.enabledOrder + [CheatSheet.shellID]).filter { id in hotkeys.entries.contains { $0.moduleID == id } }
    }

    var body: some View {
        Form {
            if moduleIDs.isEmpty {
                Text("None of the modules that are on have shortcuts.")
                    .foregroundStyle(.secondary)
            }
            ForEach(moduleIDs, id: \.self) { id in
                Section(id == CheatSheet.shellID ? PerchInfo.name : modules.descriptor(for: id)?.title ?? id) {
                    ForEach(hotkeys.entries.filter { $0.moduleID == id }) { entry in
                        row(entry)
                    }
                }
            }
            Text("Click a shortcut, then press the new keys. Esc cancels. Shortcuts work in every app and take priority over the app's own.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onDisappear { recorder.stop() }
        // Shortcuts are off while recording, so never leave a recording running.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.stop()
        }
    }

    private func row(_ entry: HotkeyCenter.Entry) -> some View {
        let recording = recorder.recordingID == entry.id
        return VStack(alignment: .leading, spacing: 3) {
            LabeledContent(entry.action.title) {
                HStack(spacing: 6) {
                    Button(recording ? "Press keys…" : entry.combo?.display ?? "Not set") {
                        recording ? recorder.stop() : recorder.start(entry.id, hotkeys: hotkeys)
                    }
                    .frame(minWidth: 96, alignment: .trailing)
                    .accessibilityLabel("Shortcut for \(entry.action.title)")

                    Button { hotkeys.setCombo(nil, for: entry.id) } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .disabled(entry.combo == nil)
                    .help("Clear")

                    Button { hotkeys.resetToDefault(entry.id) } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .disabled(entry.combo == entry.action.defaultCombo)
                    .help("Restore the default")
                }
                .buttonStyle(.borderless)
            }
            if let note = note(for: entry, recording: recording) {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func note(for entry: HotkeyCenter.Entry, recording: Bool) -> String? {
        if recording { return recorder.message }
        switch entry.status {
        case .active, .unset: return nil
        case .conflict(let title): return "Already used by \(title)."
        case .unavailable: return "macOS did not accept this shortcut. Try another."
        }
    }
}

/// Listens for the next key press in the Settings window.
@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published private(set) var recordingID: String?
    @Published private(set) var message: String?

    private var monitor: Any?
    private weak var hotkeys: HotkeyCenter?

    func start(_ id: String, hotkeys: HotkeyCenter) {
        stop()
        self.hotkeys = hotkeys
        recordingID = id
        hotkeys.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.record(event) }
            return nil
        }
    }

    func stop() {
        guard recordingID != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hotkeys?.resume()
        recordingID = nil
        message = nil
    }

    private func record(_ event: NSEvent) {
        guard let id = recordingID, let hotkeys else { return }
        let combo = KeyCombo(event: event)
        if combo.modifiers.isEmpty, Int(combo.keyCode) == kVK_Escape {
            stop()
        } else if !combo.isUsable {
            message = "Include ⌘, ⌃ or ⌥."
        } else if let owner = hotkeys.owner(of: combo, excluding: id) {
            message = "\(combo.display) is already used by \(owner)."
        } else {
            hotkeys.setCombo(combo, for: id)
            stop()
        }
    }
}
