import Foundation
import EaveDomain

// One-click Google sign-in (ADR 0028): the bundled default client, client precedence, one combined Tasks and
// Calendar consent, and the friendly state the setup UI shows. Everything here is pure or takes its transport and
// browser step as parameters, so tests drive it with synthetic fixtures and no Keychain or network.

/// Where the client used for a new consent comes from.
public enum GoogleClientOrigin: String, Sendable, Equatable {
    /// A Desktop client the person imported in Settings. Used only by builds without a bundled client.
    case imported
    /// The maintainer's Desktop client, injected into Info.plist at build time and never committed.
    case bundled
}

/// The Desktop client a new consent uses, and where it came from.
public struct GoogleClientChoice: Sendable {
    public let client: GoogleCredentials.DesktopClient
    public let origin: GoogleClientOrigin

    public init(client: GoogleCredentials.DesktopClient, origin: GoogleClientOrigin) {
        self.client = client
        self.origin = origin
    }

    /// Bundled first, then imported, else nothing (the import flow). A release build always signs in with
    /// Eave's own client (ADR 0031); an imported client only serves builds that don't carry one.
    public static func resolve(imported: GoogleCredentials.DesktopClient?,
                               bundled: GoogleCredentials.DesktopClient?) -> GoogleClientChoice? {
        if let bundled { return .init(client: bundled, origin: .bundled) }
        if let imported { return .init(client: imported, origin: .imported) }
        return nil
    }
}

/// The optional Desktop client a release build carries in Info.plist.
///
/// `config/Info.plist` has `EaveGoogleClientID` and `EaveGoogleClientSecret` set to `$(EAVE_GOOGLE_CLIENT_ID)` and
/// `$(EAVE_GOOGLE_CLIENT_SECRET)`. Xcode fills them from `config/GoogleClient.local.xcconfig` (ignored by git) or
/// from the command line in `scripts/release.sh`. Builds without them carry empty strings, which read as absent.
/// A Desktop client's secret isn't confidential (Google's installed-app guidance), so shipping it is expected.
public enum GoogleBundledClient {
    public static let idKey = "EaveGoogleClientID"
    public static let secretKey = "EaveGoogleClientSecret"

    public enum Status: Sendable, Equatable {
        /// No bundled client: both keys are missing, empty or unexpanded.
        case absent
        /// Something was set but it isn't a usable Desktop client, such as an ID without the Google suffix or an
        /// ID without a secret. Treated as absent at runtime.
        case invalid
        case valid(id: String)
    }

    /// Reads and validates the bundled client from an Info.plist dictionary.
    public static func status(in info: [String: Any]?) -> Status {
        let id = value(info?[idKey])
        let secret = value(info?[secretKey])
        if id == nil && secret == nil { return .absent }
        guard let id, let secret, let client = GoogleCredentials.DesktopClient.validated(id: id, secret: secret) else {
            return .invalid
        }
        return .valid(id: client.id)
    }

    /// The usable bundled client, or nil when it's absent or invalid.
    public static func client(in info: [String: Any]?) -> GoogleCredentials.DesktopClient? {
        guard case .valid = status(in: info), let id = value(info?[idKey]), let secret = value(info?[secretKey]) else {
            return nil
        }
        return GoogleCredentials.DesktopClient.validated(id: id, secret: secret)
    }

    /// The running app's bundled client.
    public static var main: GoogleCredentials.DesktopClient? { client(in: Bundle.main.infoDictionary) }

    /// A trimmed, non-empty string that isn't an unexpanded `$(…)` build setting.
    private static func value(_ raw: Any?) -> String? {
        guard let string = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty, !string.contains("$(") else { return nil }
        return string
    }
}

/// One consent for Google Tasks and Google Calendar: reading both, and editing tasks and owned calendars.
public enum GoogleCombinedConsent {
    /// The sources one sign-in connects, in display order.
    public static let sources: [GoogleSource] = [.tasks, .calendar]

    /// The union of the sources' read scopes, without duplicates, in a stable order:
    /// `tasks.readonly`, `calendar.calendarlist.readonly` and `calendar.events.readonly`.
    public static var readScopes: [String] {
        var seen = Set<String>()
        return sources.flatMap(\.productReadScopes).filter { seen.insert($0).inserted }
    }

    /// What editing needs (ADR 0031): the account's identity, `tasks` and `calendar.events.owned`.
    public static var editScopes: [String] { GoogleSource.testWriteScopes }

    /// Everything one sign-in requests: the read scopes, then the edit scopes not already listed.
    public static var scopes: [String] {
        var seen = Set<String>()
        return (readScopes + editScopes).filter { seen.insert($0).inserted }
    }

    /// The sources that can be read with what was granted. Google's granular consent can grant only some.
    /// Full `tasks` access also reads tasks, so a person who keeps editing but unticks viewing still connects.
    public static func connectedSources(granted: Set<String>) -> [GoogleSource] {
        sources.filter { source in
            if source == .tasks, granted.contains(fullTasksScope) { return true }
            return Set(source.productReadScopes).isSubset(of: granted)
        }
    }

    /// Whether every edit scope was granted, so the same token can also change Google.
    public static func editsGranted(_ granted: Set<String>) -> Bool {
        Set(editScopes).isSubset(of: granted)
    }

    static let fullTasksScope = "https://www.googleapis.com/auth/tasks"

    /// One grant per connected source, sharing the client and refresh token, each with its own new connection UUID
    /// (a new consent always gets a new cache binding) and the granted scopes recorded for refresh checks.
    public static func grants(
        client: GoogleCredentials.DesktopClient, refreshToken: String, granted: Set<String>,
        connection: (GoogleSource) -> UUID = { _ in UUID() }
    ) -> [GoogleSource: GoogleCredentials.Grant] {
        let scopes = granted.sorted()
        var grants: [GoogleSource: GoogleCredentials.Grant] = [:]
        for source in connectedSources(granted: granted) {
            grants[source] = .init(connection: connection(source), client: client, refreshToken: refreshToken,
                                   scopes: scopes)
        }
        return grants
    }

    /// The grants that held `old`, updated to `new`. Others are left out, so callers save only what changed.
    public static func rotating(
        _ grants: [GoogleSource: GoogleCredentials.Grant], from old: String, to new: String
    ) -> [GoogleSource: GoogleCredentials.Grant] {
        guard !new.isEmpty, old != new else { return [:] }
        return grants.filter { $0.value.refreshToken == old }.mapValues { grant in
            var updated = grant
            updated.refreshToken = new
            return updated
        }
    }
}

/// The token side of a one-click sign-in: one browser consent for the combined scopes, a code exchange that
/// accepts a partial grant, and a verifying refresh. Saving grants and pulling data stay with the caller.
public struct GoogleOneClickSignIn: Sendable {
    /// Opens the browser and waits for the loopback callback. The app passes ``LoopbackOAuth/receive``.
    public typealias Authorize = @Sendable (_ clientID: String, _ scopes: [String]) async throws -> (OAuthAuthorization, String)

    public struct Outcome: Sendable {
        public let refreshToken: String
        public let accessToken: String
        public let expiresIn: TimeInterval?
        public let granted: Set<String>
        public let sources: [GoogleSource]

        /// Whether the person also allowed editing.
        public var editsGranted: Bool { GoogleCombinedConsent.editsGranted(granted) }

        /// When the access token should be treated as expired, a minute early, measured from `now`.
        public func accessExpiry(now: Date) -> Date { now.addingTimeInterval(max(0, (expiresIn ?? 0) - 60)) }

        public func grants(client: GoogleCredentials.DesktopClient,
                           connection: (GoogleSource) -> UUID = { _ in UUID() }) -> [GoogleSource: GoogleCredentials.Grant] {
            GoogleCombinedConsent.grants(client: client, refreshToken: refreshToken, granted: granted,
                                         connection: connection)
        }
    }

    public enum Failure: Error, Equatable {
        /// Google granted neither source's read scopes.
        case nothingGranted
    }

    private let authorize: Authorize
    private let transport: OAuthAuthorization.Transport

    public init(authorize: @escaping Authorize, transport: @escaping OAuthAuthorization.Transport) {
        self.authorize = authorize
        self.transport = transport
    }

    public func run(client: GoogleCredentials.DesktopClient) async throws -> Outcome {
        let (flow, code) = try await authorize(client.id, GoogleCombinedConsent.scopes)
        let (tokens, granted) = try await flow.exchangeGranted(code, desktopSecret: client.secret, using: transport)
        let sources = GoogleCombinedConsent.connectedSources(granted: granted)
        guard !sources.isEmpty, let refresh = tokens.refreshToken else { throw Failure.nothingGranted }
        // Prove the refresh token works, for exactly the granted scopes, before anything is saved, as the
        // per-source connect does.
        let check = try OAuthAuthorization(clientID: client.id, scopes: granted.sorted(), port: 0)
        let refreshed = try await check.refresh(refresh, desktopSecret: client.secret, using: transport)
        return Outcome(refreshToken: refreshed.refreshToken ?? refresh, accessToken: refreshed.accessToken,
                       expiresIn: refreshed.expiresIn, granted: granted, sources: sources)
    }
}

/// What the one-click sign-in is doing, for the setup UI and Settings.
public enum GoogleSignInState: Sendable, Equatable {
    case idle
    /// The browser is open on Google's consent screen.
    case waitingForBrowser
    /// Consent came back. Eave is checking the grant and syncing for the first time.
    case finishing
    /// Every listed source connected. `missing` lists sources the person didn't grant.
    case connected(sources: [GoogleSource], missing: [GoogleSource])
    case failed(GoogleSignInFailure)

    public var isInProgress: Bool { self == .waitingForBrowser || self == .finishing }
}

/// Why a one-click sign-in stopped, with a message written for the person.
public enum GoogleSignInFailure: Sendable, Equatable {
    case cancelled
    /// The person chose Cancel or Back to safety on Google's screen.
    case declined
    /// Google redirected back with a policy error such as `admin_policy_enforced` or `org_internal`.
    case blocked
    /// No callback arrived. Google shows "Access blocked" without redirecting, so this covers it too.
    case timedOut
    /// Google refused the client itself, for example because it was deleted or isn't a Desktop client.
    case clientRejected
    /// Neither source's full read access was granted.
    case nothingGranted
    case browserUnavailable
    case keychainUnavailable
    case offline
    case other

    public init(_ error: any Error) {
        switch error {
        case is CancellationError: self = .cancelled
        case let error as URLError where error.code == .cancelled: self = .cancelled
        case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                                          .cannotFindHost, .cannotConnectToHost, .timedOut].contains(error.code):
            self = .offline
        case OAuthAuthorization.Failure.denied: self = .declined
        case OAuthAuthorization.Failure.blocked: self = .blocked
        case OAuthAuthorization.Failure.timeout: self = .timedOut
        case OAuthAuthorization.Failure.rejected(let status) where status == 400 || status == 401: self = .clientRejected
        case OAuthAuthorization.Failure.unexpectedScope, GoogleOneClickSignIn.Failure.nothingGranted:
            self = .nothingGranted
        case OAuthAuthorization.Failure.unavailable: self = .other
        case is KeychainStore.Failure: self = .keychainUnavailable
        default: self = .other
        }
    }

    public var message: String {
        switch self {
        case .cancelled: "Sign-in was cancelled."
        case .declined: "Google access wasn’t allowed. Choose Continue with Google to try again."
        case .blocked: "Your Google account or organization doesn’t allow Eave. Try a personal Google account."
        case .timedOut: "Sign-in didn’t finish. If Google said “Access blocked”, Eave isn’t open to your account yet. Try again later."
        case .clientRejected: "Google didn’t accept this copy of Eave’s sign-in. Update Eave and try again."
        case .nothingGranted: "Eave needs read access to Tasks or Calendar. Try again and leave the boxes checked."
        case .browserUnavailable: "Eave couldn’t open your browser."
        case .keychainUnavailable: "Eave couldn’t save your sign-in to Keychain. Unlock your Mac and try again."
        case .offline: "Google couldn’t be reached. Check your connection and try again."
        case .other: "Google sign-in couldn’t finish. Try again."
        }
    }
}
