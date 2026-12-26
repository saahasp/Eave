import CoreGraphics
import Foundation

// Media and system stream (Eave 2.6 · Notch Platform). Pure presentation math for the Music module's player: the
// timeline's clock text and fill, the marquee's timing and the artwork's hover tilt. The views are in the app target
// (NotchMusicModule.swift, NotchMusicStyle.swift).

/// The playback timeline's text and fill.
public enum PlaybackClock {
    /// `1:22`, or `1:02:03` past an hour. `--:--` when unknown.
    public static func elapsed(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let whole = Int(seconds.rounded(.down))
        let (hours, minutes, rest) = (whole / 3_600, whole % 3_600 / 60, whole % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// `-2:12`, the time left. Both sides count whole seconds, so elapsed and remaining add up to the track's length.
    public static func remaining(_ position: Double?, of duration: Double?) -> String {
        guard let position, let duration, position.isFinite, duration.isFinite, position >= 0, duration > 0 else {
            return "--:--"
        }
        return "-" + elapsed(max(0, duration.rounded(.down) - position.rounded(.down)))
    }

    /// The played fraction, 0...1. Zero when either value is unknown.
    public static func fraction(_ position: Double?, of duration: Double?) -> Double {
        guard let position, let duration, position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

/// When and how fast a single-line title scrolls.
public enum MarqueeTiming {
    public static let gap: CGFloat = 20
    /// Points per second.
    public static let speed: Double = 30
    public static let pause: Double = 3

    /// Scrolls only with motion on and only when the text is wider than its line (a half-point tolerance absorbs
    /// rounding).
    public static func scrolls(textWidth: CGFloat, lineWidth: CGFloat, motion: Bool) -> Bool {
        motion && lineWidth > 0 && textWidth > lineWidth + 0.5
    }

    /// The distance of one loop (the text plus the gap before its copy) and how long it takes.
    public static func loop(textWidth: CGFloat) -> (distance: CGFloat, duration: Double) {
        let distance = max(0, textWidth) + gap
        return (distance, Double(distance) / speed)
    }
}

/// The artwork's hover tilt: the pointer's position across the artwork, -1...1 on each axis, scaled to at most
/// `maximum` degrees. Positive `x` turns about the horizontal axis (pointer low), positive `y` about the vertical axis.
public enum ArtworkTilt {
    public static let maximumDegrees = 6.0

    public static func degrees(pointer: CGPoint, in size: CGSize, maximum: Double = maximumDegrees)
        -> (x: Double, y: Double) {
        guard size.width > 0, size.height > 0, pointer.x.isFinite, pointer.y.isFinite else { return (0, 0) }
        func unit(_ value: CGFloat, _ length: CGFloat) -> Double { min(1, max(-1, Double(value / length - 0.5) * 2)) }
        // The corner under the pointer lifts toward the viewer.
        return (unit(pointer.y, size.height) * maximum, -unit(pointer.x, size.width) * maximum)
    }
}

/// How long the closed island keeps a paused track's activity, with its waveform flat and dim, before it leaves.
public enum NowPlayingLinger {
    public static let paused: TimeInterval = 30
}

/// The open Music module's keyboard: ← and → seek 10 seconds (with ⌥, the previous and next track), Space plays or
/// pauses, ↑ and ↓ change the player's volume. Only keys that nothing in the module used reach it, so a focused
/// control or text field keeps its own keys.
public enum NotchMusicKey: Equatable, Sendable {
    /// Seconds relative to the current position.
    case seek(Double)
    case previous, next
    case togglePlayback
    /// Percentage points relative to the current volume.
    case volume(Int)

    public static let seekStep = 10.0
    public static let volumeStep = 5

    /// The virtual key codes AppKit reports.
    public enum KeyCode {
        public static let space: UInt16 = 49
        public static let left: UInt16 = 123
        public static let right: UInt16 = 124
        public static let down: UInt16 = 125
        public static let up: UInt16 = 126
    }

    /// The action for a key, or nil to leave it to the notch (module switching, Esc). `option` is ⌥ alone; any other
    /// modifier (⌘, ⌃, ⇧, or ⌥ with another) leaves every key alone.
    public static func action(keyCode: UInt16, option: Bool, otherModifiers: Bool) -> NotchMusicKey? {
        guard !otherModifiers else { return nil }
        switch keyCode {
        case KeyCode.left: return option ? .previous : .seek(-seekStep)
        case KeyCode.right: return option ? .next : .seek(seekStep)
        case KeyCode.space where !option: return .togglePlayback
        case KeyCode.up where !option: return .volume(volumeStep)
        case KeyCode.down where !option: return .volume(-volumeStep)
        default: return nil
        }
    }

    /// A seek target within the track.
    public static func seekTarget(from position: Double, by delta: Double, duration: Double) -> Double {
        guard position.isFinite, delta.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(duration, max(0, position + delta))
    }

    /// A volume within 0...100.
    public static func volume(from current: Int, by delta: Int) -> Int { min(100, max(0, current + delta)) }
}

/// The second player row: macOS plays Apple Music and Spotify side by side, and the module follows one of them. The
/// other shows on its own row while it has a track, playing or paused, preferring one that plays.
public enum NotchSecondPlayer {
    public static func pick(primary: NotchPlayer?, candidates: [(player: NotchPlayer, playing: Bool)]) -> NotchPlayer? {
        let others = candidates.filter { $0.player != primary }
        return (others.first { $0.playing } ?? others.first)?.player
    }
}

/// An audio output's transport, from CoreAudio's `kAudioDeviceTransportType…` values.
public enum AudioOutputTransport: Sendable {
    case builtIn, bluetooth, airPlay, hdmi, displayPort, usb, thunderbolt, virtual, other
}

/// The SF Symbol for an audio output in the Music module's picker: the device's own shape where its name says what it
/// is (AirPods, Beats, HomePod, headphones, a display), otherwise its transport.
public enum AudioOutputSymbol {
    public static func symbol(name: String, transport: AudioOutputTransport) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpods.pro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        if name.contains("homepod mini") { return "homepodmini.fill" }
        if name.contains("homepod") { return "homepod.fill" }
        if name.contains("headphone") || name.contains("headset") || name.contains("buds") { return "headphones" }
        switch transport {
        case .airPlay: return "airplay.audio"
        case .hdmi: return "tv"
        case .displayPort: return "display"
        case .bluetooth: return "hifispeaker.fill"
        case .usb, .thunderbolt: return name.contains("display") ? "display" : "hifispeaker.fill"
        case .builtIn: return name.contains("macbook") ? "laptopcomputer" : "speaker.wave.2.fill"
        case .virtual: return "waveform"
        case .other: return name.contains("display") ? "display" : "speaker.wave.2.fill"
        }
    }
}
