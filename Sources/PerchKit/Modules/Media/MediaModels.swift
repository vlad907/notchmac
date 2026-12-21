import Foundation

/// The players Perch can show and control through public interfaces.
public enum MediaPlayer: String, CaseIterable, Sendable {
    case spotify, music

    public var appName: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Music"
        }
    }

    public var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Apple Music"
        }
    }

    public var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .music: return "com.apple.Music"
        }
    }

    /// The distributed notification each player posts when playback changes.
    public var notificationName: String {
        switch self {
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        case .music: return "com.apple.Music.playerInfo"
        }
    }
}

public enum MediaCommand: String, Sendable {
    case playPause, next, previous, toggleShuffle, toggleRepeat
}

public struct MediaTrack: Equatable, Sendable {
    public var player: MediaPlayer
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    /// Length in seconds, when the player reports it.
    public var duration: TimeInterval? = nil

    /// Identifies a track regardless of where the information came from.
    public var key: String {
        [player.rawValue, title, artist, album].joined(separator: "\u{1F}")
    }
}

/// Everything a player says about itself when asked directly.
public struct ScriptState: Equatable, Sendable {
    public var track: MediaTrack
    public var artworkURL: String?
    public var position: TimeInterval?
    public var shuffle: Bool?
    public var repeating: Bool?
}

/// Turns what the players report into `MediaTrack` values. Pure, so it is tested directly.
public enum MediaParsing {
    static let separator = "\u{1F}"

    /// Parses a playback-changed notification. Returns `nil` when playback has stopped.
    public static func track(fromNotification info: [AnyHashable: Any], player: MediaPlayer) -> MediaTrack? {
        guard let state = (info["Player State"] as? String)?.lowercased(), state != "stopped" else { return nil }
        guard let title = info["Name"] as? String, !title.isEmpty else { return nil }
        return MediaTrack(
            player: player,
            title: title,
            artist: info["Artist"] as? String ?? "",
            album: info["Album"] as? String ?? "",
            isPlaying: state == "playing",
            duration: milliseconds(info[player == .spotify ? "Duration" : "Total Time"])
        )
    }

    /// Where playback is, in seconds. Only Spotify includes this in its notifications.
    public static func position(fromNotification info: [AnyHashable: Any]) -> TimeInterval? {
        guard let value = info["Playback Position"] as? NSNumber else { return nil }
        return max(0, value.doubleValue)
    }

    private static func milliseconds(_ value: Any?) -> TimeInterval? {
        guard let number = value as? NSNumber, number.doubleValue > 0 else { return nil }
        return number.doubleValue / 1000
    }

    /// AppleScript writes numbers the way the user's region does, so "12,5" is possible.
    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    /// Parses the reply of `MediaScripts.state`. Returns `nil` when playback has stopped.
    public static func track(fromScript reply: String, player: MediaPlayer) -> ScriptState? {
        let fields = reply.components(separatedBy: separator)
        guard fields.count >= 4, !fields[1].isEmpty else { return nil }
        let state = fields[0].lowercased()
        guard state == "playing" || state == "paused" else { return nil }
        func field(_ index: Int) -> String? {
            fields.count > index && !fields[index].isEmpty ? fields[index] : nil
        }
        // Spotify reports a track's length in milliseconds, Music in seconds.
        var duration = field(6).flatMap(number)
        if player == .spotify, let value = duration { duration = value / 1000 }
        let track = MediaTrack(
            player: player,
            title: fields[1],
            artist: fields[2],
            album: fields[3],
            isPlaying: state == "playing",
            duration: duration.flatMap { $0 > 0 ? $0 : nil }
        )
        return ScriptState(
            track: track,
            artworkURL: field(4),
            position: field(5).flatMap(number).map { max(0, $0) },
            shuffle: field(7).map { $0.lowercased() == "true" },
            repeating: field(8).map { $0.lowercased() == "true" }
        )
    }

    /// Accepts only HTTPS artwork addresses on Spotify's own image hosts.
    public static func allowedArtworkURL(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        let allowed = ["scdn.co", "spotifycdn.com"]
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) } ? url : nil
    }
}

/// AppleScript sources. Only ever run against a player that is already running,
/// so Perch never launches a player by itself.
public enum MediaScripts {
    public static func state(_ player: MediaPlayer) -> String {
        let artwork = player == .spotify ? "(artwork url of t)" : "\"\""
        let shuffle = player == .spotify ? "shuffling" : "shuffle enabled"
        let repeating = player == .spotify ? "repeating" : "(song repeat is not off)"
        return """
        tell application "\(player.appName)"
            if player state is stopped then return "stopped"
            set sep to (ASCII character 31)
            set t to current track
            return (player state as text) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & \(artwork) & sep & (player position as text) & sep & (duration of t as text) & sep & (\(shuffle) as text) & sep & (\(repeating) as text)
        end tell
        """
    }

    public static func command(_ command: MediaCommand, _ player: MediaPlayer) -> String {
        let app = "tell application \"\(player.appName)\" to "
        switch command {
        case .playPause: return app + "playpause"
        case .next: return app + "next track"
        case .previous: return app + "previous track"
        case .toggleShuffle:
            return app + (player == .spotify ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled")
        case .toggleRepeat:
            return player == .spotify
                ? app + "set repeating to not repeating"
                : """
                tell application "Music"
                    if song repeat is off then
                        set song repeat to all
                    else
                        set song repeat to off
                    end if
                end tell
                """
        }
    }

    /// Jumps to `seconds` into the current track.
    public static func seek(_ player: MediaPlayer, to seconds: TimeInterval) -> String {
        // A fixed format: AppleScript source always uses "." for decimals.
        let value = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds))
        return "tell application \"\(player.appName)\" to set player position to \(value)"
    }

    /// Apple Music hands artwork over as image data, with no network involved.
    public static let musicArtwork = """
    tell application "Music"
        return data of artwork 1 of current track
    end tell
    """
}
