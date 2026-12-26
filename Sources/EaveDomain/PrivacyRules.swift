import Foundation

// Notch privacy and security (ADR 0024): when privacy mode is on, how long a Touch ID unlock lasts, and which copies
// look too private to keep. Pure values; the app's NotchPrivacy, NotchUnlock and ClipboardHistory apply them.

// MARK: Privacy mode

/// Why privacy mode is on.
public enum NotchPrivacyReason: String, CaseIterable, Comparable, Sendable {
    /// Turned on by hand, for a limited time.
    case manual
    /// A display mirrors the screen.
    case mirroring
    /// A meeting app's screen-sharing helper is running.
    case screenSharing

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// A short phrase for the placeholder and Settings.
    public var phrase: String {
        switch self {
        case .manual: "Turned on by hand"
        case .mirroring: "A display is mirroring this screen"
        case .screenSharing: "A meeting app is sharing the screen"
        }
    }
}

/// Privacy mode's state: a manual hour, what's detected, and detections the person dismissed.
public struct NotchPrivacyState: Equatable, Sendable {
    /// How long turning privacy mode on by hand lasts.
    public static let manualDuration: TimeInterval = 60 * 60

    /// When the manual hour ends, while it runs.
    public private(set) var manualUntil: Date?
    /// The automatic signals seen at the last update.
    public private(set) var detected: Set<NotchPrivacyReason> = []
    /// Signals the person turned privacy mode off during. Each stays dismissed until it ends.
    public private(set) var dismissed: Set<NotchPrivacyReason> = []

    public init() {}

    /// Applies the current automatic signals. A dismissed signal that has ended is forgotten, so the next share or
    /// mirror turns privacy mode on again. An expired manual hour ends.
    public mutating func update(detected signals: Set<NotchPrivacyReason>, now: Date) {
        let signals = signals.subtracting([.manual])
        dismissed.formIntersection(signals)
        detected = signals
        if let until = manualUntil, until <= now { manualUntil = nil }
    }

    /// Turns privacy mode on by hand for `duration`, restarting the time if it's already on.
    public mutating func turnOn(now: Date, duration: TimeInterval = manualDuration) {
        manualUntil = now.addingTimeInterval(max(1, duration))
        dismissed = []
    }

    /// Turns privacy mode off by hand. Anything detected right now stays dismissed until it ends.
    public mutating func turnOff() {
        manualUntil = nil
        dismissed = detected
    }

    /// Why privacy mode is on, in a fixed order. Empty when it's off.
    public func reasons(now: Date) -> [NotchPrivacyReason] {
        var reasons = detected.subtracting(dismissed)
        if let until = manualUntil, until > now { reasons.insert(.manual) }
        return reasons.sorted()
    }

    public func isActive(now: Date) -> Bool { !reasons(now: now).isEmpty }
}

/// Facts about the screen and running apps, gathered by the app with public APIs.
public enum NotchPrivacySignals {
    /// Helper apps that run only while a meeting app shares the screen (ADR 0024). Adapted from Veylit (MIT),
    /// Copyright (c) 2026 Veylit contributors. The Zoom IDs are confirmed; Webex and Teams come from Veylit.
    public static let shareHelpers: Set<String> = [
        "us.zoom.CptHost", "us.zoom.caphost", "com.cisco.webexmeetingsapp.sharing", "com.microsoft.teams2.sharing",
    ]

    /// Whether any running app is a share helper.
    public static func sharing(runningBundleIDs: some Sequence<String?>) -> Bool {
        runningBundleIDs.contains { $0.map(shareHelpers.contains) ?? false }
    }

    /// Whether the screen is being mirrored: at least two online displays and one of them in a mirror set.
    public static func mirroring(onlineDisplays: Int, anyInMirrorSet: Bool) -> Bool {
        onlineDisplays > 1 && anyInMirrorSet
    }

    /// The automatic signals to apply, given the facts and whether automatic privacy is on.
    public static func detected(automatic: Bool, mirroring: Bool, sharing: Bool) -> Set<NotchPrivacyReason> {
        guard automatic else { return [] }
        var reasons: Set<NotchPrivacyReason> = []
        if mirroring { reasons.insert(.mirroring) }
        if sharing { reasons.insert(.screenSharing) }
        return reasons
    }
}

// MARK: Touch ID gate

/// How long one Touch ID or password unlock lasts for the Clipboard and Notes modules (ADR 0024): while a gated module
/// is on screen and for `grace` after it was last shown. Locking, sleeping or switching away ends it at once.
public struct NotchUnlockGrace: Equatable, Sendable {
    public static let standardGrace: TimeInterval = 5 * 60

    public let grace: TimeInterval
    /// When the person last authenticated, until the gate locks again.
    public private(set) var authenticated: Date?
    /// When a gated module was last on screen, or the unlock itself.
    public private(set) var lastUsed: Date?
    /// How many gated modules are on screen now.
    public private(set) var showing = 0

    public init(grace: TimeInterval = standardGrace) {
        self.grace = grace
    }

    public mutating func didAuthenticate(at now: Date) {
        authenticated = now
        lastUsed = now
    }

    public func isUnlocked(now: Date) -> Bool {
        guard authenticated != nil, let lastUsed else { return false }
        if showing > 0 { return true }
        let age = now.timeIntervalSince(lastUsed)
        return age >= 0 && age < grace
    }

    /// A gated module appeared. Only counts while unlocked, so a locked placeholder never extends the grace.
    public mutating func beganShowing(now: Date) {
        guard isUnlocked(now: now) else { return }
        showing += 1
    }

    /// A gated module left the screen; the grace runs from now.
    public mutating func endedShowing(now: Date) {
        guard showing > 0 else { return }
        showing -= 1
        lastUsed = now
    }

    /// When the grace ends if nothing is shown, or nil when locked or a module is on screen.
    public func expiry(now: Date) -> Date? {
        guard isUnlocked(now: now), showing == 0, let lastUsed else { return nil }
        return lastUsed.addingTimeInterval(grace)
    }

    public mutating func lock() {
        authenticated = nil
        lastUsed = nil
        showing = 0
    }
}

// MARK: Private-looking copies

/// Copies that look like a secret, which clipboard history never keeps (ADR 0024).
public enum PrivateContent {
    // Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: `LinkPreview.looksPrivate` in
    // src/ClipPreviews.swift. Changed for storage instead of fetching: only a copy that is wholly a web link is judged,
    // local hosts and ports aren't private on their own, and the long-code rule skips path steps so document links
    // with long IDs are still kept.

    /// Words anywhere in a link's host, path, query or fragment that mark it as signing in, using something up or
    /// carrying a secret.
    static let riskyWords: Set<String> = [
        "token", "auth", "oauth", "oauth2", "apikey", "sig", "signature", "secret", "password", "passwd", "reset",
        "verify", "verification", "confirm", "confirmation", "activate", "invite", "invitation", "magic", "login",
        "signin", "logout", "signout", "pwd", "pass", "meet", "zoom", "sso", "session", "otp", "unsubscribe", "optout",
        "accept", "approve", "decline", "rsvp", "delete", "remove", "cancel", "pay", "payment", "checkout",
        "credential", "credentials", "callback",
    ]
    /// Ordinary words that count only as a whole path step or a query name.
    static let riskyNames: Set<String> = ["code", "access", "share", "join", "key", "k", "id_token", "ticket"]

    /// Prefixes of well-known credential formats, for a copy that is a single token.
    static let secretPrefixes = [
        "ghp_", "gho_", "ghs_", "ghu_", "ghr_", "github_pat_", "xoxa-", "xoxb-", "xoxp-", "xoxr-", "xoxs-",
        "sk-", "sk_live_", "rk_live_", "glpat-",
    ]

    /// True when a copy looks too private to keep.
    public static func looksPrivate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("-----BEGIN"), trimmed.contains("PRIVATE KEY-----") { return true }
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        if let link = link(trimmed) { return linkLooksPrivate(link) }
        return looksLikeCredential(trimmed)
    }

    /// The copy as URL components when it is wholly an http or https link with a host.
    static func link(_ text: String) -> URLComponents? {
        guard text.count <= 4096, let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty else { return nil }
        return parts
    }

    static func linkLooksPrivate(_ parts: URLComponents) -> Bool {
        if parts.user != nil || parts.password != nil { return true }
        let host = parts.host?.lowercased() ?? ""
        let rest = (host + "/" + parts.path + "?" + (parts.query ?? "") + "#" + (parts.fragment ?? "")).lowercased()
        let words = Set(rest.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if !words.isDisjoint(with: riskyWords) { return true }
        let names = Set(parts.path.lowercased().split(separator: "/").map(String.init)
            + (parts.queryItems ?? []).map { $0.name.lowercased() })
        if !names.isDisjoint(with: riskyNames) { return true }
        // A long run of letters and digits in a value is usually a one-of-a-kind code.
        let pieces = (parts.queryItems ?? []).compactMap(\.value) + [parts.fragment ?? ""]
        return pieces.contains { piece in
            piece.split { !$0.isLetter && !$0.isNumber }.contains { $0.count >= 20 && $0.contains(where: \.isNumber) }
        }
    }

    /// A single token in a well-known credential format.
    static func looksLikeCredential(_ token: String) -> Bool {
        let lower = token.lowercased()
        if secretPrefixes.contains(where: { lower.hasPrefix($0) && token.count >= $0.count + 16 }) { return true }
        // AWS access key IDs: AKIA or ASIA and 16 more uppercase letters or digits.
        if token.count == 20, token.hasPrefix("AKIA") || token.hasPrefix("ASIA"),
           token.allSatisfy({ ($0.isUppercase || $0.isNumber) && $0.isASCII }) { return true }
        // Google API keys: AIza and 35 more characters.
        if token.count == 39, token.hasPrefix("AIza") { return true }
        // A JSON Web Token: three base64url parts, the first a JSON object ("eyJ").
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 3, token.hasPrefix("eyJ"), parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }), token.count >= 30 { return true }
        return false
    }
}
