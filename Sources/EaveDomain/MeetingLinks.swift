import Foundation

/// A video meeting link on a calendar event, for one-click Join (Eave 2.6).
///
/// Google's conference data (`meetingLink`) wins, and any `https` link there is accepted, as the Calendar page does.
/// Otherwise the event's location is searched for a Zoom, Google Meet or Microsoft Teams link, since invitations from
/// those services often carry the link only there. Only `https` URLs on known hosts are taken from free text.
public struct MeetingLink: Equatable, Sendable {
    public enum Provider: String, Equatable, Sendable {
        case zoom = "Zoom"
        case meet = "Google Meet"
        case teams = "Teams"
        case other = "Meeting"
    }

    public let url: URL
    public let provider: Provider

    public init(url: URL, provider: Provider) {
        self.url = url
        self.provider = provider
    }

    /// The meeting link of an event with Google's `meetingLink` and free-text `location`, or nil.
    public static func detect(meetingLink: String?, location: String?) -> MeetingLink? {
        if let meetingLink, let url = secure(meetingLink.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return MeetingLink(url: url, provider: provider(for: url) ?? .other)
        }
        guard let location, !location.isEmpty else { return nil }
        return links(in: location).first
    }

    public static func detect(_ event: GoogleSnapshot.Event) -> MeetingLink? {
        detect(meetingLink: event.meetingLink, location: event.location)
    }

    /// Recognized meeting links in free text, in order of appearance.
    public static func links(in text: String) -> [MeetingLink] {
        // Free text is untrusted: bound the work.
        let text = String(text.prefix(4096))
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard var string = match.url?.absoluteString else { return nil }
            // A bare "zoom.us/j/…" is detected as http; known meeting hosts all serve https.
            if string.lowercased().hasPrefix("http://") { string = "https://" + string.dropFirst("http://".count) }
            guard let url = secure(string), let provider = provider(for: url) else { return nil }
            return MeetingLink(url: url, provider: provider)
        }
    }

    /// The provider for a known meeting host, or nil.
    public static func provider(for url: URL) -> Provider? {
        guard let host = url.host?.lowercased() else { return nil }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if matches("zoom.us") || matches("zoomgov.com") { return .zoom }
        if host == "meet.google.com" { return .meet }
        if matches("teams.microsoft.com") || matches("teams.live.com") { return .teams }
        return nil
    }

    /// An `https` URL with a host and no embedded credentials, or nil. Trailing sentence punctuation is dropped.
    static func secure(_ string: String) -> URL? {
        var string = string
        while let last = string.last, ".,;:)]>\"'".contains(last) { string.removeLast() }
        guard let url = URL(string: string), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
