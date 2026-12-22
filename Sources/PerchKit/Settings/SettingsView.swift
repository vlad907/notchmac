import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var modules: ModuleStore
    let hotkeys: HotkeyCenter

    var body: some View {
        TabView {
            GeneralPane(settings: settings)
                .tabItem { Label("General", systemImage: "gearshape") }
            ModulesPane(modules: modules)
                .tabItem { Label("Modules", systemImage: "square.grid.2x2") }
            ShortcutsPane(hotkeys: hotkeys, modules: modules)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            AppearancePane(settings: settings)
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            DisplaysPane(settings: settings)
                .tabItem { Label("Displays", systemImage: "display.2") }
        }
        .frame(width: 540, height: 420)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var settings: SettingsStore
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, wanted in
                        applyLaunchAtLogin(wanted)
                    }
                if let loginError {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Expand when the pointer hovers over the notch", isOn: $settings.expandOnHover)
                Text("When off, click the notch to expand it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Hide from screenshots and recordings", isOn: $settings.hideFromCapture)
                Text("Best effort: some system capture tools may still show the notch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Rotate the collapsed strip every") {
                    HStack {
                        Slider(value: $settings.rotationInterval, in: 3...20, step: 1)
                            .frame(width: 160)
                        Text("\(Int(settings.rotationInterval)) s")
                            .monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func applyLaunchAtLogin(_ wanted: Bool) {
        guard wanted != LoginItem.isEnabled else { return }
        do {
            try LoginItem.setEnabled(wanted)
            loginError = nil
        } catch {
            loginError = "Could not change Launch at Login: \(error.localizedDescription)"
            launchAtLogin = LoginItem.isEnabled
        }
    }
}

// MARK: - Modules

private struct ModulesPane: View {
    @ObservedObject var modules: ModuleStore
    @State private var settingsModuleID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List {
                ForEach(modules.order, id: \.self) { id in
                    if let descriptor = modules.descriptor(for: id) {
                        row(descriptor)
                    }
                }
                .onMove { source, destination in
                    modules.move(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            Text("Drag to reorder. The starred module opens first when the notch expands.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 10)
        }
    }

    private func row(_ descriptor: ModuleDescriptor) -> some View {
        let id = descriptor.id
        let enabled = modules.isEnabled(id)
        let isDefault = modules.defaultModuleID == id
        let moduleSettings = modules.instance(for: id)?.makeSettingsView()

        return HStack(spacing: 10) {
            Toggle(
                descriptor.title,
                isOn: Binding(
                    get: { modules.isEnabled(id) },
                    set: { modules.setEnabled(id, $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            Image(systemName: descriptor.systemImage)
                .frame(width: 20)
                .foregroundStyle(enabled ? .primary : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.title)
                Text(detail(for: descriptor))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if moduleSettings != nil {
                Button {
                    settingsModuleID = id
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("\(descriptor.title) options")
                .popover(
                    isPresented: Binding(
                        get: { settingsModuleID == id },
                        set: { if !$0 { settingsModuleID = nil } }
                    )
                ) {
                    if let view = modules.instance(for: id)?.makeSettingsView() {
                        view.frame(width: 320)
                    }
                }
            }

            Button {
                modules.setDefault(id)
            } label: {
                Image(systemName: isDefault ? "star.fill" : "star")
                    .foregroundStyle(isDefault ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!enabled)
            .help(isDefault ? "Opens by default" : "Open this module by default")
        }
        .padding(.vertical, 4)
    }

    private func detail(for descriptor: ModuleDescriptor) -> String {
        var parts = [descriptor.summary]
        if !descriptor.permissions.isEmpty {
            parts.append("Needs: " + descriptor.permissions.map(\.title).joined(separator: ", "))
        }
        if descriptor.usesNetwork {
            parts.append("Uses the network")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Appearance

private struct AppearancePane: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Form {
            Section("Accent colour") {
                HStack(spacing: 12) {
                    ForEach(AccentChoice.allCases) { choice in
                        Button {
                            settings.accent = choice
                        } label: {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary, lineWidth: settings.accent == choice ? 2 : 0)
                                        .padding(-4)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(choice.title)
                        .accessibilityLabel(choice.title)
                    }
                }
                .padding(.vertical, 6)
            }

            Section {
                Toggle("Use the simulated notch on displays that have a real one", isOn: $settings.forceSimulatedNotch)
                Text("Shows what Perch looks like on a display without a notch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Displays

private struct DisplaysPane: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("Show Perch on", selection: $settings.displayMode) {
                    ForEach(SettingsStore.DisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Connected displays") {
                ForEach(NSScreen.screens, id: \.displayID) { screen in
                    LabeledContent(screen.localizedName) {
                        Text(screen.safeAreaInsets.top > 0 ? "Has a notch" : "No notch (simulated)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
