import SwiftUI

/// Draws one notch: the collapsed strip or the expanded panel.
struct NotchRootView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var modules: ModuleStore
    @ObservedObject var rotator: LiveActivityRotator
    @ObservedObject var settings: SettingsStore
    let openSettings: () -> Void

    var body: some View {
        let metrics = viewModel.metrics
        let overlay = viewModel.overlay
        let expanded = viewModel.isExpanded
        let large = expanded || overlay != nil
        let size = overlay != nil ? metrics.overlaySize : (expanded ? metrics.expandedSize : metrics.collapsedSize)
        let outline = NotchShape(
            topRadius: large ? DesignTokens.expandedTopRadius : DesignTokens.collapsedTopRadius,
            bottomRadius: large ? DesignTokens.expandedBottomRadius : DesignTokens.collapsedBottomRadius
        )

        ZStack(alignment: .top) {
            outline.fill(DesignTokens.body)

            if let overlay {
                overlay.view
                    .frame(width: overlay.contentSize.width, height: overlay.contentSize.height)
                    .padding(.top, metrics.notchSize.height + NotchGeometry.overlayTopGap)
                    .transition(.opacity)
            } else if expanded {
                ExpandedPanel(
                    viewModel: viewModel,
                    modules: modules,
                    openSettings: openSettings
                )
                // Laid out at full size so content does not reflow mid-animation.
                .frame(width: metrics.expandedSize.width, height: metrics.expandedSize.height)
                .transition(.opacity)
            } else if let activity = rotator.current {
                CollapsedStrip(activity: activity, metrics: metrics)
                    .id(activity.id)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(outline)
        .contentShape(Rectangle())
        .onTapGesture {
            if !expanded, overlay == nil { viewModel.activate() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.perchAccent, settings.accent.color)
        .environment(\.colorScheme, .dark)
    }
}

/// The slim strip: one small view either side of the notch.
private struct CollapsedStrip: View {
    let activity: LiveActivity
    let metrics: NotchMetrics
    @Environment(\.perchAccent) private var accent

    var body: some View {
        HStack(spacing: 0) {
            activity.leading
                .foregroundStyle(accent)
                .frame(width: DesignTokens.earWidth)
            Color.clear
                .frame(width: metrics.notchSize.width)
            activity.trailing
                .foregroundStyle(DesignTokens.textPrimary)
                .frame(width: DesignTokens.earWidth)
        }
        .font(DesignTokens.stripFont)
        .frame(height: metrics.notchSize.height)
    }
}

/// The expanded panel: a header band beside the notch, a rail of module tabs,
/// and the selected module's view.
private struct ExpandedPanel: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var modules: ModuleStore
    let openSettings: () -> Void
    @Environment(\.perchAccent) private var accent

    private var selectedID: String? {
        if let id = viewModel.selectedModuleID, modules.isEnabled(id) { return id }
        return modules.defaultModuleID
    }

    var body: some View {
        let selected = selectedID
        let descriptor = selected.flatMap(modules.descriptor)

        VStack(spacing: 0) {
            header(descriptor: descriptor)
                .frame(height: viewModel.metrics.notchSize.height)

            HStack(alignment: .top, spacing: DesignTokens.padding) {
                rail(selected: selected)
                content(selected: selected)
            }
            .padding(.horizontal, DesignTokens.expandedTopRadius + DesignTokens.padding)
            .padding(.top, 6)
            .padding(.bottom, DesignTokens.padding + 2)
        }
    }

    private func header(descriptor: ModuleDescriptor?) -> some View {
        HStack(spacing: 6) {
            if let descriptor {
                Image(systemName: descriptor.systemImage)
                    .foregroundStyle(accent)
                Text(descriptor.title)
                    .foregroundStyle(DesignTokens.textPrimary)
            } else {
                Text(PerchInfo.name)
                    .foregroundStyle(DesignTokens.textSecondary)
            }
            Spacer(minLength: 0)
            Button(action: openSettings) {
                Image(systemName: "gearshape.fill")
                    .foregroundStyle(DesignTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .font(DesignTokens.titleFont)
        .padding(.horizontal, DesignTokens.expandedTopRadius + DesignTokens.padding + 4)
    }

    private func rail(selected: String?) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                ForEach(modules.enabledOrder, id: \.self) { id in
                    if let descriptor = modules.descriptor(for: id) {
                        RailButton(descriptor: descriptor, isSelected: id == selected) {
                            withAnimation(DesignTokens.quick) {
                                viewModel.selectedModuleID = id
                            }
                        }
                    }
                }
            }
        }
        .frame(width: DesignTokens.railWidth - 8)
    }

    @ViewBuilder
    private func content(selected: String?) -> some View {
        Group {
            if let selected, let module = modules.instance(for: selected) {
                module.makeExpandedView()
                    .id(selected)
            } else {
                VStack(spacing: 8) {
                    Text("No modules enabled")
                        .font(DesignTokens.titleFont)
                        .foregroundStyle(DesignTokens.textPrimary)
                    Button("Open Settings", action: openSettings)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(DesignTokens.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DesignTokens.surface)
        )
    }
}

private struct RailButton: View {
    let descriptor: ModuleDescriptor
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.perchAccent) private var accent
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: descriptor.systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? accent : DesignTokens.textSecondary)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(background)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(descriptor.title)
        .accessibilityLabel(descriptor.title)
    }

    private var background: Color {
        if isSelected { return accent.opacity(0.2) }
        return isHovered ? DesignTokens.surfaceStrong : DesignTokens.surface
    }
}
