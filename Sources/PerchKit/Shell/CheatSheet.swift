import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the cheat sheet lists. Built from the shortcuts in effect right now, so
/// it always matches the user's own changes and the modules that are on.
struct CheatSheet: Equatable {
    struct Row: Equatable, Identifiable {
        var keys: String
        var title: String
        var id: String { keys + title }
    }

    struct Section: Equatable, Identifiable {
        var title: String
        var rows: [Row]
        var id: String { title }
    }

    var columns: [[Section]]

    static let columnWidth: CGFloat = 300
    static let columnGap: CGFloat = 28
    static let rowHeight: CGFloat = 23
    static let headerHeight: CGFloat = 24
    static let sectionGap: CGFloat = 12
    static let footerHeight: CGFloat = 32

    /// The shell's own shortcuts are filed under this in place of a module id.
    static let shellID = "perch"

    /// Keys that work inside the clipboard picker. They are not global, so they
    /// cannot be changed and are not in the shortcut list.
    private static let pickerSection = Section(title: "In clipboard history", rows: [
        Row(keys: "↑ ↓ ↩", title: "Choose and paste"),
        Row(keys: "⌘1–9", title: "Paste by number"),
        Row(keys: "⌘P", title: "Pin"),
        Row(keys: "⌘⌫", title: "Delete"),
    ])

    private static let switcherSection = Section(title: "While switching windows", rows: [
        Row(keys: "↩", title: "Add to this group (Stage Manager)"),
        Row(keys: "esc", title: "Cancel"),
    ])

    @MainActor
    init(entries: [HotkeyCenter.Entry], order: [String], title: (String) -> String?) {
        var sections: [Section] = []
        for id in order + [Self.shellID] {
            let rows = entries
                .filter { $0.moduleID == id && $0.status == .active }
                .compactMap { entry in entry.combo.map { Row(keys: $0.display, title: entry.action.title) } }
            guard !rows.isEmpty else { continue }
            sections.append(Section(title: id == Self.shellID ? PerchInfo.name : title(id) ?? id, rows: rows))
            if entries.contains(where: { $0.id == "\(WindowSnapModule.descriptor.id).nextWindow" && $0.status == .active }),
               id == WindowSnapModule.descriptor.id { sections.append(Self.switcherSection) }
            if id == ClipboardModule.descriptor.id { sections.append(Self.pickerSection) }
        }
        // Each section goes in whichever column is shorter so far.
        var columns: [[Section]] = [[], []]
        for section in sections {
            columns[Self.height(of: columns[1]) < Self.height(of: columns[0]) ? 1 : 0].append(section)
        }
        self.columns = columns.filter { !$0.isEmpty }
    }

    var size: CGSize {
        let count = CGFloat(max(1, columns.count))
        return CGSize(
            width: count * Self.columnWidth + (count - 1) * Self.columnGap,
            height: (columns.map(Self.height(of:)).max() ?? 0) + Self.footerHeight
        )
    }

    private static func height(of column: [Section]) -> CGFloat {
        column.reduce(0) { $0 + headerHeight + CGFloat($1.rows.count) * rowHeight }
            + CGFloat(max(0, column.count - 1)) * sectionGap
    }
}

/// Shows and hides the cheat sheet under the notch.
@MainActor
final class CheatSheetController {
    static let action = HotkeyAction(
        id: "cheatsheet", title: "Show this cheat sheet", defaultCombo: KeyCombo(kVK_ANSI_Slash, [.control, .option])
    )
    private static let overlayID = "perch.cheatsheet"

    private let hotkeys: HotkeyCenter
    private let modules: ModuleStore
    private weak var overlays: NotchOverlayPresenting?
    private let openSettings: () -> Void
    private let displays: @MainActor () -> [CGPoint]
    private(set) var isOpen = false

    init(
        hotkeys: HotkeyCenter, modules: ModuleStore, overlays: NotchOverlayPresenting,
        displays: @escaping @MainActor () -> [CGPoint] = ClipboardViewModel.systemDisplays,
        openSettings: @escaping () -> Void
    ) {
        self.hotkeys = hotkeys
        self.modules = modules
        self.overlays = overlays
        self.displays = displays
        self.openSettings = openSettings
        hotkeys.add(Self.action, moduleID: CheatSheet.shellID) { [weak self] in self?.toggle() }
    }

    func toggle() {
        isOpen ? close() : open()
    }

    private func open() {
        let sheet = CheatSheet(entries: hotkeys.entries, order: modules.enabledOrder) { [modules] in
            modules.descriptor(for: $0)?.title
        }
        let overlay = NotchOverlay(
            id: Self.overlayID,
            contentSize: sheet.size,
            keyboard: .init(
                onKey: { [weak self] event in
                    if Int(event.keyCode) == kVK_Escape { self?.close() }
                    return true
                },
                onFocusLost: { [weak self] in self?.close() }
            )
        ) {
            CheatSheetView(sheet: sheet) { [weak self] in
                self?.close()
                self?.openSettings()
            }
        }
        isOpen = displays().contains { overlays?.presentOverlay(overlay, at: $0) != nil }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        overlays?.dismissOverlay(id: Self.overlayID)
    }
}

struct CheatSheetView: View {
    let sheet: CheatSheet
    let change: () -> Void
    @Environment(\.perchAccent) private var accent

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: CheatSheet.columnGap) {
                ForEach(sheet.columns.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: CheatSheet.sectionGap) {
                        ForEach(sheet.columns[index]) { section($0) }
                    }
                    .frame(width: CheatSheet.columnWidth, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text("esc Close")
                Spacer(minLength: 0)
                Button("Change shortcuts…", action: change).buttonStyle(.plain)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(DesignTokens.textSecondary)
        }
    }

    private func section(_ section: CheatSheet.Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.title)
                .font(DesignTokens.titleFont)
                .foregroundStyle(accent)
                .frame(height: CheatSheet.headerHeight, alignment: .top)
            ForEach(section.rows) { row in
                HStack(spacing: 10) {
                    Text(row.title)
                        .font(DesignTokens.bodyFont)
                        .foregroundStyle(DesignTokens.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(row.keys)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(DesignTokens.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DesignTokens.surfaceStrong))
                }
                .frame(height: CheatSheet.rowHeight)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
