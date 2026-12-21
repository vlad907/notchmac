import SwiftUI

/// Shared controls for module views, so modules look like one app.

/// A ring that fills clockwise from the top as `progress` goes from 0 to 1.
public struct ProgressRing: View {
    public var progress: Double
    public var lineWidth: CGFloat
    @Environment(\.perchAccent) private var accent

    public init(progress: Double, lineWidth: CGFloat = 4) {
        self.progress = progress
        self.lineWidth = lineWidth
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(DesignTokens.surfaceStrong, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(1, max(0, progress)))
                .stroke(accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }
}

/// Capsule button used inside the notch.
public struct PerchButtonStyle: ButtonStyle {
    public var prominent: Bool

    public init(prominent: Bool = false) {
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        PerchButtonLabel(configuration: configuration, prominent: prominent)
    }

    private struct PerchButtonLabel: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.perchAccent) private var accent
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(prominent ? Color.black : DesignTokens.textPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(prominent ? accent : DesignTokens.surfaceStrong)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
                .contentShape(Capsule())
        }
    }
}
