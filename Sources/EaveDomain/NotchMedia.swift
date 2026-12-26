import Foundation

// Media and system stream (Eave 2.6 · Notch Platform). Pure logic for the Music and Camera modules: the artwork
// accent and its contrast, the player option values that AppleEvents return, and the pre-meeting footer.

/// An sRGB color with components in 0...1.
public struct AccentRGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
    }

    public static let black = AccentRGB(red: 0, green: 0, blue: 0)
    public static let white = AccentRGB(red: 1, green: 1, blue: 1)

    /// WCAG 2 relative luminance.
    public var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// HSB saturation, 0 for greys.
    public var saturation: Double {
        let high = max(red, green, blue)
        guard high > 0 else { return 0 }
        return (high - min(red, green, blue)) / high
    }

    /// The WCAG contrast ratio between two colors, 1...21.
    public func contrast(with other: AccentRGB) -> Double {
        let (light, dark) = luminance >= other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (light + 0.05) / (dark + 0.05)
    }

    /// A straight blend toward `other` by `amount` (0 keeps self, 1 is `other`).
    public func mixed(with other: AccentRGB, by amount: Double) -> AccentRGB {
        let t = Self.clamp(amount)
        return AccentRGB(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
                        blue: blue + (other.blue - blue) * t)
    }

    private static func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
}

public enum ArtworkAccent {
    /// WCAG 1.4.11 asks 3:1 for controls and focus indicators against their background.
    public static let minimumContrast = 3.0
    /// Increase Contrast asks for text-level contrast.
    public static let increasedContrast = 4.5
    /// Below this saturation the average is a muddy grey; the default accent reads better.
    public static let minimumSaturation = 0.12

    /// The tint for the Music module's controls, from the artwork's average color, against `background`. The color
    /// is blended toward white on dark backgrounds (toward black on light ones) only as far as it takes to reach
    /// `minimumContrast`, so it keeps as much of the artwork's hue as it can. Nil for near-grey artwork: use the
    /// default accent.
    public static func tint(from average: AccentRGB, background: AccentRGB,
                            minimumContrast: Double = minimumContrast) -> AccentRGB? {
        guard average.saturation >= minimumSaturation else { return nil }
        return adjusted(average, against: background, minimumContrast: minimumContrast)
    }

    /// The least blend of `color` toward the far end of the luminance scale that meets `minimumContrast` against
    /// `background`. Returns `color` unchanged when it already passes.
    public static func adjusted(_ color: AccentRGB, against background: AccentRGB, minimumContrast: Double) -> AccentRGB {
        guard color.contrast(with: background) < minimumContrast else { return color }
        let target: AccentRGB = background.luminance < 0.18 ? .white : .black
        // Contrast grows monotonically along the blend, so a short bisection finds the least amount that passes.
        var low = 0.0
        var high = 1.0
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if color.mixed(with: target, by: middle).contrast(with: background) >= minimumContrast { high = middle }
            else { low = middle }
        }
        return color.mixed(with: target, by: high)
    }

    /// Black or white, whichever reads better on `fill`, for a glyph drawn on a tinted control.
    public static func foreground(on fill: AccentRGB) -> AccentRGB {
        fill.contrast(with: .black) >= fill.contrast(with: .white) ? .black : .white
    }
}

/// The repeat modes Music and Spotify expose.
public enum PlayerRepeat: String, Sendable, CaseIterable {
    case off, all, one

    /// Music's `song repeat` enumeration (`eRpt`): `kRpO`, `kAll`, `kRp1`.
    public init?(musicCode: String) {
        switch musicCode {
        case "kRpO": self = .off
        case "kAll": self = .all
        case "kRp1": self = .one
        default: return nil
        }
    }

    public var musicCode: String {
        switch self {
        case .off: "kRpO"
        case .all: "kAll"
        case .one: "kRp1"
        }
    }

    /// Spotify's `repeating` is a boolean, so it has no "repeat one".
    public init(spotifyRepeating: Bool) { self = spotifyRepeating ? .all : .off }

    /// The next mode a click chooses. Music cycles off, all, one; Spotify toggles off and all.
    public func next(supportsOne: Bool) -> PlayerRepeat {
        switch self {
        case .off: .all
        case .all: supportsOne ? .one : .off
        case .one: .off
        }
    }

    public var symbol: String { self == .one ? "repeat.1" : "repeat" }

    public var title: String {
        switch self {
        case .off: "Repeat off"
        case .all: "Repeat all"
        case .one: "Repeat one"
        }
    }
}

/// Converts four-character codes, the way AppleEvent descriptors carry them, to and from text.
public enum AppleEventCode {
    public static func code(_ text: String) -> UInt32 {
        text.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// The four characters of `value`, or nil when one isn't printable ASCII.
    public static func text(_ value: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// The Camera module's pre-meeting footer: a timed event with a meeting link that starts soon.
public enum MeetingSoon {
    public struct Meeting: Equatable, Sendable {
        public let id: String
        public let title: String
        public let start: Date
        public let link: URL

        public init(id: String, title: String, start: Date, link: URL) {
            self.id = id
            self.title = title
            self.start = start
            self.link = link
        }

        /// Whole minutes until the start, rounded up so "in 1 min" shows until the moment it starts. Zero or less
        /// once it has started.
        public func minutes(from now: Date) -> Int {
            Int((start.timeIntervalSince(now) / 60).rounded(.up))
        }

        /// "Next meeting in 12 min", "Next meeting now", "Meeting started 3 min ago".
        public func headline(at now: Date) -> String {
            let minutes = minutes(from: now)
            if minutes > 0 { return "Next meeting in \(minutes) min" }
            let ago = Int((now.timeIntervalSince(start) / 60).rounded(.down))
            return ago < 1 ? "Next meeting now" : "Meeting started \(ago) min ago"
        }
    }

    public static let lookAhead: TimeInterval = 15 * 60
    /// A meeting that started moments ago still offers Join, for someone checking their camera a little late.
    public static let grace: TimeInterval = 5 * 60

    /// A meeting link Join may open: https with a host, and no credentials.
    public static func joinURL(_ link: String?) -> URL? {
        guard let link, let url = URL(string: link), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// The soonest timed event with a valid meeting link that starts within `lookAhead` of `now`, or started within
    /// `grace` and hasn't ended. All-day events never qualify. Ties go to the earlier start, then the title.
    public static func next(in calendars: [GoogleSnapshot.CalendarList], now: Date,
                            lookAhead: TimeInterval = lookAhead, grace: TimeInterval = grace) -> Meeting? {
        GoogleSnapshot.CalendarList.deduplicated(calendars)
            .flatMap(\.events)
            .compactMap { event -> Meeting? in
                guard case .timed(let start, let end, _) = event.timing, let link = joinURL(event.meetingLink),
                      start <= now.addingTimeInterval(lookAhead), start >= now.addingTimeInterval(-grace),
                      end > now else { return nil }
                return Meeting(id: event.id, title: event.title, start: start, link: link)
            }
            .min { ($0.start, $0.title) < ($1.start, $1.title) }
    }
}

/// The shuffle, repeat, favorite and volume state a player reports beside its track. A nil field is one the player
/// doesn't support or didn't answer, and the Music module hides its control.
public struct PlayerOptions: Equatable, Sendable {
    public var shuffle: Bool?
    public var repeatMode: PlayerRepeat?
    /// Music's `favorited` (formerly `loved`). Spotify's `starred` is read-only, so it's never offered there.
    public var favorited: Bool?
    /// The player's own volume, 0...100.
    public var volume: Int?
    /// Whether the player has a "repeat one" mode.
    public var supportsRepeatOne: Bool

    public init(shuffle: Bool? = nil, repeatMode: PlayerRepeat? = nil, favorited: Bool? = nil, volume: Int? = nil,
                supportsRepeatOne: Bool = false) {
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.favorited = favorited
        self.volume = volume
        self.supportsRepeatOne = supportsRepeatOne
    }

    public static let none = PlayerOptions()

    /// Music: `shuffle enabled` (`pShE`), `song repeat` (`pRpt`, an `eRpt` code such as "kAll"), `favorited`
    /// (`pLov`) of the current track and `sound volume` (`pVol`).
    public static func music(shuffle: Bool?, repeatCode: String?, favorited: Bool?, volume: Int?) -> PlayerOptions {
        PlayerOptions(shuffle: shuffle, repeatMode: repeatCode.flatMap(PlayerRepeat.init(musicCode:)),
                      favorited: favorited, volume: volume.map(clampVolume), supportsRepeatOne: true)
    }

    /// Spotify: `shuffling` (`pShu`), `repeating` (`pRep`) and `sound volume` (`pVol`). Spotify's dictionary gives
    /// "shuffling enabled" the same code as "repeating enabled" (`pReE`), so neither is read.
    public static func spotify(shuffling: Bool?, repeating: Bool?, volume: Int?) -> PlayerOptions {
        PlayerOptions(shuffle: shuffling, repeatMode: repeating.map(PlayerRepeat.init(spotifyRepeating:)),
                      favorited: nil, volume: volume.map(clampVolume), supportsRepeatOne: false)
    }

    static func clampVolume(_ value: Int) -> Int { min(100, max(0, value)) }
}
