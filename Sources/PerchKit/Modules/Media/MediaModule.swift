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
///
/// They are on screen for as long as music plays, so the movement is handed to
/// Core Animation: the system runs it and Perch does no work per frame.
struct EqualizerBars: View {
    let isPlaying: Bool
    @Environment(\.perchAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        EqualizerLayers(color: NSColor(accent), isAnimating: isPlaying && !reduceMotion)
            .frame(width: EqualizerLayerView.size.width, height: EqualizerLayerView.size.height)
            .opacity(isPlaying ? 1 : 0.45)
            .accessibilityElement()
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}

private struct EqualizerLayers: NSViewRepresentable {
    let color: NSColor
    let isAnimating: Bool

    func makeNSView(context: Context) -> EqualizerLayerView { EqualizerLayerView() }

    func updateNSView(_ view: EqualizerLayerView, context: Context) {
        view.update(color: color, isAnimating: isAnimating)
    }
}

final class EqualizerLayerView: NSView {
    static let size = CGSize(width: 16, height: 13)
    private static let barWidth: CGFloat = 2.5
    private static let animationKey = "bounce"
    /// Heights each bar passes through, as a share of the full height, and the
    /// seconds it takes. Different lengths keep the bars from moving in step.
    private static let patterns: [(heights: [CGFloat], duration: CFTimeInterval)] = [
        ([0.35, 0.9, 0.5, 1.0, 0.35], 1.10),
        ([0.80, 0.4, 1.0, 0.55, 0.80], 0.90),
        ([0.50, 1.0, 0.35, 0.75, 0.50], 1.25),
        ([1.00, 0.5, 0.8, 0.35, 1.00], 1.00),
    ]

    private let bars: [CALayer] = patterns.map { _ in CALayer() }
    private(set) var isAnimating = false

    /// How many bars are moving at the moment.
    var animatedBarCount: Int { bars.filter { $0.animation(forKey: Self.animationKey) != nil }.count }

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.position = CGPoint(x: Self.barWidth / 2 + CGFloat(index) * (Self.barWidth + 2), y: 0)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.size.height * 0.3)
            bar.cornerRadius = Self.barWidth / 2
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { Self.size }
    /// Clicks belong to whatever the bars are drawn on.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Core Animation drops animations from layers that leave the screen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAnimation()
    }

    func update(color: NSColor, isAnimating: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
        guard isAnimating != self.isAnimating else { return }
        self.isAnimating = isAnimating
        applyAnimation()
    }

    private func applyAnimation() {
        for (bar, pattern) in zip(bars, Self.patterns) {
            guard isAnimating, window != nil else {
                bar.removeAnimation(forKey: Self.animationKey)
                continue
            }
            guard bar.animation(forKey: Self.animationKey) == nil else { continue }
            let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = pattern.heights.map { $0 * Self.size.height }
            animation.duration = pattern.duration
            animation.calculationMode = .cubic
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            // The bars are tiny; a full-rate display would be wasted on them.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 15)
            bar.add(animation, forKey: Self.animationKey)
        }
    }
}

struct MediaView: View {
    @ObservedObject var model: MediaViewModel
    @Environment(\.perchAccent) private var accent

    private var tint: Color {
        model.tint.map(Color.init(nsColor:)) ?? accent
    }

    var body: some View {
        HStack(spacing: 16) {
            artwork

            VStack(alignment: .leading, spacing: 0) {
                if let track = model.track {
                    nowPlaying(track)
                    Spacer(minLength: 4)
                    if model.access != .denied {
                        MediaProgressBar(model: model, tint: tint)
                            .padding(.bottom, 6)
                    }
                } else {
                    idle
                    Spacer(minLength: 4)
                }
                footer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backdrop)
        .animation(.easeInOut(duration: 0.35), value: model.tint)
    }

    /// A wash of the artwork's colour behind the whole panel.
    @ViewBuilder
    private var backdrop: some View {
        if model.track != nil, model.tint != nil {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.5), tint.opacity(0.12), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .padding(-DesignTokens.padding)
        }
    }

    private var artwork: some View {
        Button {
            model.dockPlayerWindow()
        } label: {
            MediaArtwork(image: model.artworkImage, size: 122, cornerRadius: 16)
                .shadow(color: (model.tint == nil ? Color.clear : tint).opacity(0.55), radius: 14, y: 5)
        }
        .buttonStyle(.plain)
        .help("Show \(model.dockablePlayer.displayName) under the notch")
        .accessibilityLabel("Show player window")
    }

    private func nowPlaying(_ track: MediaTrack) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                EqualizerBars(isPlaying: track.isPlaying)
                    .scaleEffect(0.75, anchor: .leading)
                    .frame(width: 14, alignment: .leading)
                Text(track.player.displayName.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .kerning(0.6)
                    .foregroundStyle(DesignTokens.textSecondary)
                Spacer(minLength: 0)
                dockButton
            }
            Text(track.title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(DesignTokens.textPrimary)
                .lineLimit(1)
            Text(track.album.isEmpty ? track.artist : "\(track.artist) — \(track.album)")
                .font(.system(size: 12, weight: .regular, design: .rounded))
                .foregroundStyle(DesignTokens.textSecondary)
                .lineLimit(1)
        }
    }

    /// Opens the player's own window under the notch, for browsing playlists and albums.
    private var dockButton: some View {
        Button {
            model.dockPlayerWindow()
        } label: {
            Label("Browse", systemImage: "rectangle.topthird.inset.filled")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(DesignTokens.textPrimary.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(DesignTokens.surfaceStrong))
                .contentShape(Capsule())
        }
        .buttonStyle(MediaPressStyle())
        .help("Show \(model.dockablePlayer.displayName) under the notch to browse playlists and albums")
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Nothing playing")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(DesignTokens.textPrimary)
                Spacer(minLength: 0)
                dockButton
            }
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
            HStack(spacing: 10) {
                transport(full: false)
                Spacer(minLength: 0)
                Button("Connect") {
                    Task { await model.refresh() }
                }
                .buttonStyle(PerchButtonStyle(prominent: true))
                .help("macOS will ask you to let Perch control the player")
            }
        case .granted:
            transport(full: true)
        }
    }

    private func transport(full: Bool) -> some View {
        HStack(spacing: 4) {
            if full {
                iconButton("shuffle", label: "Shuffle", command: .toggleShuffle, active: model.shuffle == true)
                Spacer(minLength: 0)
            }
            iconButton("backward.fill", label: "Previous", command: .previous)
            Button {
                Task { await model.send(.playPause) }
            } label: {
                Image(systemName: model.track?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(DesignTokens.textPrimary))
                    .contentShape(Circle())
            }
            .buttonStyle(MediaPressStyle())
            .padding(.horizontal, 6)
            .help(model.track?.isPlaying == true ? "Pause" : "Play")
            .accessibilityLabel(model.track?.isPlaying == true ? "Pause" : "Play")
            iconButton("forward.fill", label: "Next", command: .next)
            if full {
                Spacer(minLength: 0)
                iconButton("repeat", label: "Repeat", command: .toggleRepeat, active: model.repeating == true)
            }
        }
    }

    private func iconButton(_ systemImage: String, label: String, command: MediaCommand, active: Bool = false) -> some View {
        Button {
            Task { await model.send(command) }
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? tint : DesignTokens.textPrimary.opacity(0.85))
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct MediaPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Elapsed time, a bar that can be dragged to seek, and time remaining.
struct MediaProgressBar: View {
    @ObservedObject var model: MediaViewModel
    let tint: Color
    /// While dragging, the bar follows the pointer rather than playback.
    @State private var dragFraction: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: model.track?.isPlaying != true)) { timeline in
            let duration = model.track?.duration
            let position = model.position(at: timeline.date)
            let fraction = dragFraction ?? Self.fraction(position: position, duration: duration)
            let shown = dragFraction.flatMap { drag in duration.map { $0 * drag } } ?? position

            HStack(spacing: 8) {
                Text(Self.clock(shown))
                    .frame(width: 34, alignment: .leading)
                bar(fraction: fraction, canSeek: duration != nil)
                Text(Self.clock(duration.flatMap { total in shown.map { max(0, total - $0) } }, prefix: "-"))
                    .frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(DesignTokens.textSecondary)
        }
    }

    private func bar(fraction: Double, canSeek: Bool) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(DesignTokens.surfaceStrong)
                Capsule().fill(tint).frame(width: max(0, width * fraction))
            }
            .frame(height: dragFraction == nil ? 4 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard canSeek, width > 0 else { return }
                        dragFraction = min(1, max(0, value.location.x / width))
                    }
                    .onEnded { _ in
                        guard let target = dragFraction else { return }
                        Task {
                            await model.seek(toFraction: target)
                            dragFraction = nil
                        }
                    }
            )
            .animation(.easeOut(duration: 0.12), value: dragFraction == nil)
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }

    static func fraction(position: TimeInterval?, duration: TimeInterval?) -> Double {
        guard let position, let duration, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    /// "3:07", or "--:--" when the time is not known.
    static func clock(_ seconds: TimeInterval?, prefix: String = "") -> String {
        guard let seconds, seconds.isFinite else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%@%d:%02d", prefix, total / 60, total % 60)
    }
}

struct MediaSettingsView: View {
    @ObservedObject var model: MediaViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Show Spotify album artwork", isOn: $model.loadsRemoteArtwork)
                Text("Spotify only provides artwork as a web address, so this downloads the cover image from Spotify's servers. Turn it off to keep Perch fully offline. Apple Music artwork never uses the network.")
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
