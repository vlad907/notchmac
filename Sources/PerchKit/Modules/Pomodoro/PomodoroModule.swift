import SwiftUI

/// A focus timer: work and break phases, a progress ring, a completion sound,
/// and the remaining time in the collapsed strip while it runs.
@MainActor
final class PomodoroModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "pomodoro",
        title: "Pomodoro",
        systemImage: "timer",
        summary: "Focus timer with work and break cycles.",
        enabledByDefault: false
    )

    private let model: PomodoroViewModel

    init(context: ModuleContext) {
        model = PomodoroViewModel(context: context)
    }

    func activate() { model.activate() }
    func deactivate() { model.deactivate() }

    func makeExpandedView() -> AnyView {
        AnyView(PomodoroView(model: model))
    }

    func makeSettingsView() -> AnyView? {
        AnyView(PomodoroSettingsView(model: model))
    }
}

/// The time shown in the collapsed strip.
struct PomodoroStripLabel: View {
    let text: String
    let dimmed: Bool

    var body: some View {
        Text(text)
            .lineLimit(1)
            .opacity(dimmed ? 0.5 : 1)
    }
}

struct PomodoroView: View {
    @ObservedObject var model: PomodoroViewModel
    @Environment(\.perchAccent) private var accent

    var body: some View {
        let engine = model.engine

        HStack(spacing: 22) {
            ZStack {
                ProgressRing(progress: model.progress, lineWidth: 7)
                VStack(spacing: 1) {
                    Text(model.timeText)
                        .font(.system(size: 25, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DesignTokens.textPrimary)
                    Text(statusText(engine))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(DesignTokens.textSecondary)
                }
            }
            .frame(width: 124, height: 124)

            VStack(alignment: .leading, spacing: 10) {
                Text(engine.phase.title)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(DesignTokens.textPrimary)

                HStack(spacing: 6) {
                    ForEach(0..<max(1, engine.config.cyclesBeforeLongBreak), id: \.self) { index in
                        Circle()
                            .fill(index < engine.sessionsInCycle ? accent : DesignTokens.surfaceStrong)
                            .frame(width: 8, height: 8)
                    }
                    Text("\(engine.completedFocusSessions) done")
                        .font(DesignTokens.bodyFont)
                        .foregroundStyle(DesignTokens.textSecondary)
                        .padding(.leading, 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(engine.completedFocusSessions) focus sessions completed")

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button(action: model.toggle) {
                        Label(primaryTitle(engine), systemImage: engine.isRunning ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(PerchButtonStyle(prominent: true))

                    Button(action: model.reset) {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(PerchButtonStyle())
                    .disabled(engine.isIdle)

                    Button(action: model.skip) {
                        Label("Skip", systemImage: "forward.end.fill")
                    }
                    .buttonStyle(PerchButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 6)
    }

    private func statusText(_ engine: PomodoroEngine) -> String {
        switch engine.status {
        case .idle: return "Ready"
        case .running: return "Running"
        case .paused: return "Paused"
        }
    }

    private func primaryTitle(_ engine: PomodoroEngine) -> String {
        switch engine.status {
        case .idle: return "Start"
        case .running: return "Pause"
        case .paused: return "Resume"
        }
    }
}

struct PomodoroSettingsView: View {
    @ObservedObject var model: PomodoroViewModel

    var body: some View {
        Form {
            Section("Lengths") {
                Stepper("Focus: \(model.config.workMinutes) min", value: binding(\.workMinutes), in: 1...120)
                Stepper("Short break: \(model.config.shortBreakMinutes) min", value: binding(\.shortBreakMinutes), in: 1...60)
                Stepper("Long break: \(model.config.longBreakMinutes) min", value: binding(\.longBreakMinutes), in: 1...90)
                Stepper(
                    "Long break after \(model.config.cyclesBeforeLongBreak) focus sessions",
                    value: binding(\.cyclesBeforeLongBreak),
                    in: 2...8
                )
            }
            Section {
                Toggle("Start the next phase automatically", isOn: binding(\.autoStartNext))
                Toggle("Play a sound when a phase ends", isOn: $model.soundEnabled)
                Picker("Sound", selection: $model.soundName) {
                    ForEach(PomodoroViewModel.soundNames, id: \.self) { Text($0).tag($0) }
                }
                .disabled(!model.soundEnabled)
            }
        }
        .formStyle(.grouped)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<PomodoroConfig, Value>) -> Binding<Value> {
        Binding(
            get: { model.config[keyPath: keyPath] },
            set: { newValue in
                var config = model.config
                config[keyPath: keyPath] = newValue
                model.config = config
            }
        )
    }
}
