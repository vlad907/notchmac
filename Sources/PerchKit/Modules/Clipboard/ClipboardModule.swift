import AppKit
import SwiftUI

/// Clipboard history: remembers what is copied and pastes it again from a
/// picker under the notch. Everything stays on this Mac.
@MainActor
final class ClipboardModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "clipboard",
        title: "Clipboard",
        systemImage: "list.clipboard",
        summary: "Remembers what you copy, so you can paste it again from the keyboard.",
        permissions: [.accessibility]
    )

    private let model: ClipboardViewModel

    init(context: ModuleContext) {
        model = ClipboardViewModel(context: context)
    }

    func activate() { model.activate() }
    func deactivate() { model.deactivate() }

    func makeExpandedView() -> AnyView {
        AnyView(ClipboardPanelView(model: model))
    }

    func makeSettingsView() -> AnyView? {
        AnyView(ClipboardSettingsView(model: model))
    }
}

/// One remembered copy in a list.
private struct ClipboardRow: View {
    @ObservedObject var model: ClipboardViewModel
    let item: ClipboardItem
    /// Shown as ⌘1 to ⌘9 in the picker.
    var number: Int?
    var isSelected = false
    @State private var isHovered = false
    @Environment(\.perchAccent) private var accent

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(DesignTokens.bodyFont)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(item.kind == .files ? .middle : .tail)
                Text(detail)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if isHovered || item.pinned {
                rowButton(item.pinned ? "pin.fill" : "pin", label: item.pinned ? "Unpin" : "Pin") {
                    model.togglePin(item.id)
                }
                .foregroundStyle(item.pinned ? accent : DesignTokens.textSecondary)
            }
            if isHovered {
                rowButton("trash", label: "Delete") { model.delete(item.id) }
                    .foregroundStyle(DesignTokens.textSecondary)
            } else if let number, number <= 9 {
                Text("⌘\(number)")
                    .font(DesignTokens.stripFont)
                    .foregroundStyle(DesignTokens.textSecondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(background)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.choose(item) }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var background: Color {
        if isSelected { return accent.opacity(0.25) }
        return isHovered ? DesignTokens.surfaceStrong : .clear
    }

    private var detail: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        let age = -item.date.timeIntervalSinceNow
        let when = age < 60 ? "Just now" : formatter.localizedString(for: item.date, relativeTo: Date())
        return [item.sourceName, when].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var icon: some View {
        if let thumbnail = model.thumbnail(for: item) {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DesignTokens.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DesignTokens.surface)
                )
        }
    }

    private var symbol: String {
        switch item.kind {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .files: return "doc"
        }
    }

    private func rowButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// What to say when there is nothing to list.
private struct ClipboardEmptyView: View {
    @ObservedObject var model: ClipboardViewModel

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "list.clipboard")
                .font(.system(size: 22))
            Text(message)
                .font(DesignTokens.bodyFont)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(DesignTokens.textSecondary)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var message: String {
        if model.isBlocked {
            return "macOS is blocking Perch from the clipboard. Allow it in System Settings → Privacy & Security → Paste from Other Apps."
        }
        if !model.query.isEmpty { return "Nothing matches “\(model.query)”." }
        return "Copy something and it appears here."
    }
}

/// The picker opened with the shortcut: type to search, arrows to move, Return to paste.
struct ClipboardPickerView: View {
    @ObservedObject var model: ClipboardViewModel
    @Environment(\.perchAccent) private var accent

    var body: some View {
        let items = model.visible
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(DesignTokens.textSecondary)
                if model.query.isEmpty {
                    Text("Type to search")
                        .foregroundStyle(DesignTokens.textSecondary)
                } else {
                    Text(model.query)
                        .foregroundStyle(DesignTokens.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, design: .rounded))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DesignTokens.surface)
            )

            if items.isEmpty {
                ClipboardEmptyView(model: model)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                ClipboardRow(
                                    model: model, item: item, number: index + 1,
                                    isSelected: item.id == model.selectedID
                                )
                            }
                        }
                    }
                    .onAppear {
                        if let id = model.selectedID { proxy.scrollTo(id) }
                    }
                    .onChange(of: model.selectedID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }

            HStack(spacing: 14) {
                Text(model.canPaste ? "↩ Paste" : "↩ Copy")
                Text("⌘P Pin")
                Text("⌘⌫ Delete")
                Text("esc Close")
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(DesignTokens.textSecondary)
        }
    }
}

/// The Clipboard tab in the expanded notch.
private struct ClipboardPanelView: View {
    @ObservedObject var model: ClipboardViewModel

    var body: some View {
        let items = model.history.ordered
        VStack(spacing: 6) {
            if items.isEmpty {
                ClipboardEmptyView(model: model)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { ClipboardRow(model: model, item: $0) }
                    }
                }
                HStack {
                    Text(hint)
                    Spacer(minLength: 0)
                    Button("Clear") { model.clear() }
                        .buttonStyle(.plain)
                        .help("Forget everything that is not pinned")
                }
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(DesignTokens.textSecondary)
            }
        }
        .onAppear { model.refreshAccess() }
    }

    private var hint: String {
        let click = model.canPaste ? "Click to paste" : "Click to copy"
        return model.shortcut.map { "\(click) · \($0) opens the picker" } ?? click
    }
}

private struct ClipboardSettingsView: View {
    @ObservedObject var model: ClipboardViewModel

    var body: some View {
        Form {
            Section {
                Picker("Remember", selection: $model.limit) {
                    ForEach([25, 50, 100, 200, 500], id: \.self) { Text("\($0) items").tag($0) }
                }
                Toggle("Remember images", isOn: $model.recordsImages)
                Toggle("Keep after Perch quits", isOn: $model.keepsOnDisk)
                Text("When off, the history lives only in memory and the saved copy is deleted. When on, it is stored unencrypted in your user folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Never record from") {
                ForEach(installedExclusions, id: \.id) { app in
                    LabeledContent(app.name) {
                        Button("Remove") { model.setExcluded(app.id, false) }
                    }
                }
                Menu("Add an app that is running") {
                    ForEach(runningApps, id: \.id) { app in
                        Button(app.name) { model.setExcluded(app.id, true) }
                    }
                }
                Text("Anything an app marks as a password is never recorded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Clear history", role: .destructive) { model.clear() }
            }
        }
        .formStyle(.grouped)
        .frame(height: 420)
    }

    private struct AppEntry {
        let id: String
        let name: String
    }

    /// Password managers that are excluded but not installed are left out of the list.
    private var installedExclusions: [AppEntry] {
        model.excludedApps.compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                AppEntry(id: id, name: FileManager.default.displayName(atPath: $0.path))
            }
        }
    }

    private var runningApps: [AppEntry] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let id = app.bundleIdentifier, !model.excludedApps.contains(id) else { return nil }
                return AppEntry(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
