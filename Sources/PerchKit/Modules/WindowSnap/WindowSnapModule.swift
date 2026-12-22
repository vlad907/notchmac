import SwiftUI

/// Window snapping: drag a window toward the notch and drop it on a layout
/// tile, or pick a layout for the front window from the panel. Uses the public
/// Accessibility API, which needs the Accessibility permission.
@MainActor
final class WindowSnapModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "windows",
        title: "Windows",
        systemImage: "rectangle.split.2x1",
        summary: "Snap windows to halves, thirds and corners from the keyboard or by dragging them to the notch.",
        permissions: [.accessibility]
    )

    private let model: WindowSnapViewModel

    init(context: ModuleContext) {
        model = WindowSnapViewModel(context: context)
    }

    func activate() { model.activate() }
    func deactivate() { model.deactivate() }

    func makeExpandedView() -> AnyView {
        AnyView(WindowSnapView(model: model))
    }
}

/// A miniature screen with the layout's area filled in.
struct SnapTileIcon: View {
    let layout: SnapLayout
    let highlighted: Bool
    @Environment(\.perchAccent) private var accent

    var body: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 7
            let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: inset, dy: inset)
            let region = CGRect(
                x: area.minX + layout.unit.minX * area.width,
                y: area.minY + layout.unit.minY * area.height,
                width: layout.unit.width * area.width,
                height: layout.unit.height * area.height
            ).insetBy(dx: 1, dy: 1)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(highlighted ? accent.opacity(0.28) : DesignTokens.surfaceStrong)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(DesignTokens.textSecondary.opacity(0.45), lineWidth: 1)
                    .frame(width: area.width, height: area.height)
                    .offset(x: area.minX, y: area.minY)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(highlighted ? accent : DesignTokens.textSecondary)
                    .frame(width: region.width, height: region.height)
                    .offset(x: region.minX, y: region.minY)
            }
        }
        .frame(width: SnapGeometry.tileSize.width, height: SnapGeometry.tileSize.height)
        .scaleEffect(highlighted ? 1.06 : 1)
        .animation(.easeOut(duration: 0.12), value: highlighted)
        .accessibilityLabel(layout.title)
    }
}

/// Lays tiles out exactly where `SnapGeometry.tileFrames` says they are, so the
/// tile drawn under the pointer is the one the drag logic picks.
struct SnapTileGrid<Tile: View>: View {
    let layouts: [SnapLayout]
    @ViewBuilder let tile: (SnapLayout) -> Tile

    var body: some View {
        let frames = SnapGeometry.tileFrames(count: layouts.count)
        let size = SnapGeometry.contentSize(count: layouts.count)
        ZStack(alignment: .topLeading) {
            ForEach(Array(layouts.enumerated()), id: \.element.id) { index, layout in
                tile(layout)
                    .offset(x: frames[index].minX, y: frames[index].minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// The tiles shown under the notch while a window is being dragged.
struct SnapTilesView: View {
    @ObservedObject var model: WindowSnapViewModel

    var body: some View {
        SnapTileGrid(layouts: model.layouts) { layout in
            SnapTileIcon(layout: layout, highlighted: model.hoveredLayoutID == layout.id)
        }
    }
}

struct WindowSnapView: View {
    @ObservedObject var model: WindowSnapViewModel
    @State private var pressedID: String?

    var body: some View {
        Group {
            if model.isTrusted {
                layouts
            } else {
                permission
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.refreshTrust() }
    }

    private var layouts: some View {
        VStack(spacing: 10) {
            Text("Drag a window toward the notch and drop it on a layout, or click one to place the front window.")
                .font(DesignTokens.bodyFont)
                .foregroundStyle(DesignTokens.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SnapTileGrid(layouts: model.layouts) { layout in
                Button {
                    model.apply(layout)
                } label: {
                    SnapTileIcon(layout: layout, highlighted: pressedID == layout.id)
                }
                .buttonStyle(.plain)
                .onHover { pressedID = $0 ? layout.id : (pressedID == layout.id ? nil : pressedID) }
                .help(layout.title)
            }
        }
    }

    private var permission: some View {
        VStack(spacing: 8) {
            Text("Perch needs Accessibility access")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(DesignTokens.textPrimary)
            Text("macOS only lets an app move other apps' windows with the Accessibility permission. Perch uses it to move, switch and group windows, and nothing else.")
                .font(DesignTokens.bodyFont)
                .foregroundStyle(DesignTokens.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Open Accessibility settings") { model.requestAccess() }
                    .buttonStyle(PerchButtonStyle(prominent: true))
                Button("Check again") { model.refreshTrust() }
                    .buttonStyle(PerchButtonStyle())
            }
        }
        .padding(.horizontal, 12)
    }
}

/// The row of icons shown while choosing a window with the keyboard.
struct WindowSwitcherView: View {
    @ObservedObject var model: WindowSnapViewModel
    @Environment(\.perchAccent) private var accent

    private static let cell: CGFloat = 46
    static let maxShown = 11

    static func size(count: Int) -> CGSize {
        CGSize(width: max(300, CGFloat(min(count, maxShown)) * cell), height: cell + 42)
    }

    /// With many windows, only those around the current one.
    static func shown(count: Int, index: Int) -> Range<Int> {
        let start = min(max(0, index - maxShown / 2), max(0, count - maxShown))
        return start..<min(count, start + maxShown)
    }

    var body: some View {
        let list = model.switchList
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(Self.shown(count: list.count, index: model.switchIndex), id: \.self) { index in
                    icon(list[index].icon)
                        .frame(width: 32, height: 32)
                        .padding(5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(index == model.switchIndex ? accent.opacity(0.35) : .clear)
                        )
                        .opacity(index == model.switchIndex ? 1 : 0.55)
                        .frame(width: Self.cell, height: Self.cell)
                }
            }
            if list.indices.contains(model.switchIndex) {
                let window = list[model.switchIndex]
                Text(window.title.isEmpty ? window.appName : "\(window.appName) — \(window.title)")
                    .font(DesignTokens.bodyFont)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(note)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(DesignTokens.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var note: String {
        switch model.grouping {
        case .adding: return "Adding…"
        case .added: return "Added to this group"
        case .alreadyHere: return "Already in this group"
        case .failed: return "Couldn't add it to this group"
        case nil: return model.canGroup ? "↩ Add to this group    esc Cancel" : "esc Cancel"
        }
    }

    @ViewBuilder
    private func icon(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable()
        } else {
            Image(systemName: "macwindow").foregroundStyle(DesignTokens.textSecondary)
        }
    }
}
