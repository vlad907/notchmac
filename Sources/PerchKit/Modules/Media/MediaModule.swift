import SwiftUI

/// Now playing and transport controls for Spotify and Apple Music, using only
/// public interfaces: the players' own playback notifications and AppleScript.
@MainActor
final class MediaModule: NotchModule {
    static let descriptor = ModuleDescriptor(
        id: "media",
        title: "Media",
        systemImage: "music.note",
        summary: "Now playing and controls for Spotify and Apple Music.",
        permissions: [.automation]
    )

    private let model: MediaViewModel

    init(context: ModuleContext) {
        model = MediaViewModel(context: context)
    }

    func activate() { model.activate() }
    func deactivate() { model.deactivate() }

    func makeExpandedView() -> AnyView {
        AnyView(MediaView(model: model))
    }

    func makeSettingsView() -> AnyView? {
        AnyView(MediaSettingsView(model: model))
    }
}

/// Album artwork, or a placeholder when there is none.
struct MediaArtwork: View {
    let image: NSImage?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    DesignTokens.surfaceStrong
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .medium))
                        .foregroundStyle(DesignTokens.textSecondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Small bars that move while music plays and rest when it is paused.
struct EqualizerBars: View {
    let isPlaying: Bool
    @Environment(\.perchAccent) private var accent

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.16, paused: !isPlaying)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(accent)
                        .frame(width: 2.5, height: 13 * height(index, at: time))
                }
            }
            .frame(height: 13, alignment: .bottom)
            .opacity(isPlaying ? 1 : 0.45)
        }
        .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }

    private func height(_ index: Int, at time: TimeInterval) -> Double {
        guard isPlaying else { return 0.3 }
        let phase = time * (5.5 + Double(index) * 1.7) + Double(index) * 1.3
        return 0.3 + 0.7 * abs(sin(phase))
    }
}

struct MediaView: View {
    @ObservedObject var model: MediaViewModel
    @Environment(\.perchAccent) private var accent

    var body: some View {
        HStack(spacing: 18) {
            MediaArtwork(image: model.artworkImage, size: 118, cornerRadius: 14)

            VStack(alignment: .leading, spacing: 0) {
                if let track = model.track {
                    nowPlaying(track)
                } else {
                    idle
                }
                Spacer(minLength: 6)
                footer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
    }

    private func nowPlaying(_ track: MediaTrack) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.player.displayName.uppercased())
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
            Text(track.title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(DesignTokens.textPrimary)
                .lineLimit(1)
            Text(track.artist)
                .font(.system(size: 13, weight: .regular, design: .rounded))
                .foregroundStyle(DesignTokens.textSecondary)
                .lineLimit(1)
            if !track.album.isEmpty {
                Text(track.album)
                    .font(DesignTokens.bodyFont)
                    .foregroundStyle(DesignTokens.textSecondary.opacity(0.7))
                    .lineLimit(1)
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nothing playing")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(DesignTokens.textPrimary)
            Text("Play something in Spotify or Apple Music and it appears here.")
                .font(DesignTokens.bodyFont)
                .foregroundStyle(DesignTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch model.access {
        case .denied:
            VStack(alignment: .leading, spacing: 6) {
                Text("Perch is not allowed to control the player.")
                    .font(DesignTokens.bodyFont)
                    .foregroundStyle(DesignTokens.textSecondary)
                Button("Open Automation settings") {
                    MediaSystem.openAutomationSettings()
                }
                .buttonStyle(PerchButtonStyle())
            }
        case .notRequested:
            VStack(alignment: .leading, spacing: 6) {
                Text("To use the controls, macOS will ask you to let Perch control the player.")
                    .font(DesignTokens.bodyFont)
                    .foregroundStyle(DesignTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Connect") {
                        Task { await model.refresh() }
                    }
                    .buttonStyle(PerchButtonStyle(prominent: true))
                    transport
                }
            }
        case .granted:
            transport
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            transportButton("backward.fill", label: "Previous", command: .previous)
            transportButton(
                model.track?.isPlaying == true ? "pause.fill" : "play.fill",
                label: model.track?.isPlaying == true ? "Pause" : "Play",
                command: .playPause,
                prominent: true
            )
            transportButton("forward.fill", label: "Next", command: .next)
        }
    }

    private func transportButton(
        _ systemImage: String,
        label: String,
        command: MediaCommand,
        prominent: Bool = false
    ) -> some View {
        Button {
            Task { await model.send(command) }
        } label: {
            Image(systemName: systemImage)
                .frame(width: 18, height: 14)
        }
        .buttonStyle(PerchButtonStyle(prominent: prominent))
        .help(label)
        .accessibilityLabel(label)
    }
}

struct MediaSettingsView: View {
    @ObservedObject var model: MediaViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Show Spotify album artwork", isOn: $model.loadsRemoteArtwork)
                Text("Spotify only provides artwork as a web address, so this downloads the cover image from Spotify's servers. Apple Music artwork never uses the network.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Player control") {
                    Text(accessText)
                        .foregroundStyle(.secondary)
                }
                Button("Open Automation settings") {
                    MediaSystem.openAutomationSettings()
                }
            }
        }
        .formStyle(.grouped)
    }

    private var accessText: String {
        switch model.access {
        case .notRequested: return "Not asked yet"
        case .granted: return "Allowed"
        case .denied: return "Not allowed"
        }
    }
}
