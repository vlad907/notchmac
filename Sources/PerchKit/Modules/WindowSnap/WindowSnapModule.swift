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
            Text("macOS only lets an app move other apps' windows with the Accessibility permission. Perch uses it for snapping and nothing else.")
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
