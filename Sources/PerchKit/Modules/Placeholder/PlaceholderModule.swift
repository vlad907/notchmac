import Combine
import SwiftUI

/// A stand-in module that exercises every part of the contract: an expanded
/// view, a live activity, a settings view and namespaced storage. It does no
/// background work. It will be removed once real modules exist.
@MainActor
final class PlaceholderModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "welcome",
        title: "Welcome",
        systemImage: "sparkles",
        summary: "A placeholder that proves the module system works.",
        enabledByDefault: false
    )

    private let model: PlaceholderViewModel

    init(context: ModuleContext) {
        model = PlaceholderViewModel(context: context)
    }

    func activate() { model.start() }
    func deactivate() { model.stop() }

    func makeExpandedView() -> AnyView {
        AnyView(PlaceholderView(model: model))
    }

    func makeSettingsView() -> AnyView? {
        AnyView(PlaceholderSettingsView(model: model))
    }
}

/// State and logic for the placeholder, separate from its views.
@MainActor
final class PlaceholderViewModel: ObservableObject {
    static let defaultLabel = "Hello"

    @Published var showsInStrip: Bool {
        didSet {
            context.defaults.set(showsInStrip, for: "showsInStrip")
            publishLiveActivity()
        }
    }
    @Published var label: String {
        didSet {
            context.defaults.set(label, for: "label")
            publishLiveActivity()
        }
    }

    private let context: ModuleContext
    private var isActive = false

    init(context: ModuleContext) {
        self.context = context
        showsInStrip = context.defaults.bool("showsInStrip", default: true)
        label = context.defaults.string("label", default: Self.defaultLabel)
    }

    func start() {
        isActive = true
        publishLiveActivity()
    }

    func stop() {
        isActive = false
        context.setLiveActivity(nil)
    }

    private func publishLiveActivity() {
        guard isActive else { return }
        guard showsInStrip else {
            context.setLiveActivity(nil)
            return
        }
        let text = label.isEmpty ? Self.defaultLabel : label
        context.setLiveActivity(
            LiveActivity(id: context.moduleID) {
                Image(systemName: "bird.fill")
            } trailing: {
                Text(text).lineLimit(1)
            }
        )
    }
}

struct PlaceholderView: View {
    @ObservedObject var model: PlaceholderViewModel
    @Environment(\.perchAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bird.fill")
                    .foregroundStyle(accent)
                Text("\(PerchInfo.name) is running")
                    .font(DesignTokens.titleFont)
                    .foregroundStyle(DesignTokens.textPrimary)
            }
            Text("Modules will appear here as they are built. Right-click the notch or use the menu bar icon to open Settings.")
                .font(DesignTokens.bodyFont)
                .foregroundStyle(DesignTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Toggle("Show in the collapsed strip", isOn: $model.showsInStrip)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(DesignTokens.bodyFont)
                .foregroundStyle(DesignTokens.textPrimary)
                .tint(accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct PlaceholderSettingsView: View {
    @ObservedObject var model: PlaceholderViewModel

    var body: some View {
        Form {
            Toggle("Show in the collapsed strip", isOn: $model.showsInStrip)
            TextField("Strip label", text: $model.label)
        }
        .formStyle(.grouped)
    }
}
