import Foundation
import EaveDomain
import EavePlatform
import Testing

// Synthetic fixtures only: made-up client IDs that end in the Google suffix without looking like a real client.
private let importedClient = GoogleCredentials.DesktopClient.validated(
    id: "imported-example.apps.googleusercontent.com", secret: "imported-example-secret")!
private let bundledClient = GoogleCredentials.DesktopClient.validated(
    id: "bundled-example.apps.googleusercontent.com", secret: "bundled-example-secret")!

private let tasksScope = "https://www.googleapis.com/auth/tasks.readonly"
private let calendarListScope = "https://www.googleapis.com/auth/calendar.calendarlist.readonly"
private let calendarEventsScope = "https://www.googleapis.com/auth/calendar.events.readonly"
private let fullTasksScope = "https://www.googleapis.com/auth/tasks"
private let ownedEventsScope = "https://www.googleapis.com/auth/calendar.events.owned"
private let emailScope = "https://www.googleapis.com/auth/userinfo.email"

private func query(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private func form(_ request: URLRequest) -> [String: String] {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
        if parts.count == 2 { fields[parts[0]] = parts[1] }
    }
    return fields
}

/// Records token requests and answers the code exchange and the verifying refresh with fixed replies.
private final class TokenEndpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String: String]] = []
    let exchangeScope: String
    let refreshScope: String?
    let rotatedRefresh: String?

    init(exchangeScope: String, refreshScope: String? = nil, rotatedRefresh: String? = nil) {
        self.exchangeScope = exchangeScope
        self.refreshScope = refreshScope
        self.rotatedRefresh = rotatedRefresh
    }

    var requests: [[String: String]] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let fields = form(request)
        lock.withLock { recorded.append(fields) }
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
        if fields["grant_type"] == "authorization_code" {
            let reply = #"{"access_token":"exchange-access","refresh_token":"refresh-fixture","token_type":"Bearer","expires_in":3600,"scope":"\#(exchangeScope)"}"#
            return (Data(reply.utf8), 200)
        }
        var reply = #"{"access_token":"verified-access","token_type":"Bearer","expires_in":3600"#
        if let refreshScope { reply += #","scope":"\#(refreshScope)""# }
        if let rotatedRefresh { reply += #","refresh_token":"\#(rotatedRefresh)""# }
        return (Data((reply + "}").utf8), 200)
    }
}

/// Plays the browser: approves the consent by building the loopback callback from the authorization URL.
private func approvingBrowser(port: UInt16 = 49152, error: String? = nil,
                              seen: @escaping @Sendable (URL) -> Void = { _ in }) -> GoogleOneClickSignIn.Authorize {
    { clientID, scopes in
        let flow = try OAuthAuthorization(clientID: clientID, scopes: scopes, port: port)
        let browser = flow.browserURL()
        seen(browser)
        var components = URLComponents(string: "http://127.0.0.1:\(port)/oauth/callback")!
        components.queryItems = [.init(name: "state", value: query(browser, "state"))]
            + (error.map { [.init(name: "error", value: $0)] } ?? [.init(name: "code", value: "code-fixture")])
        return (flow, try flow.code(from: components.url!))
    }
}

@Suite("Google one-click sign-in")
struct GoogleOneClickTests {
    // MARK: Client selection

    @Test func bundledClientOverridesImportedWhichOverridesNothing() throws {
        // A release build always signs in with Eave's own client (ADR 0031).
        let both = try #require(GoogleClientChoice.resolve(imported: importedClient, bundled: bundledClient))
        #expect(both.origin == .bundled)
        #expect(both.client.id == bundledClient.id)
        let bundledOnly = try #require(GoogleClientChoice.resolve(imported: nil, bundled: bundledClient))
        #expect(bundledOnly.origin == .bundled)
        #expect(bundledOnly.client.secret == bundledClient.secret)
        let importedOnly = try #require(GoogleClientChoice.resolve(imported: importedClient, bundled: nil))
        #expect(importedOnly.origin == .imported)
        #expect(GoogleClientChoice.resolve(imported: nil, bundled: nil) == nil)
    }

    // MARK: Info.plist

    @Test func bundledClientReadsAndTrimsAValidPair() throws {
        let info: [String: Any] = [
            "EaveGoogleClientID": "  bundled-example.apps.googleusercontent.com\n",
            "EaveGoogleClientSecret": " bundled-example-secret ",
        ]
        #expect(GoogleBundledClient.status(in: info) == .valid(id: "bundled-example.apps.googleusercontent.com"))
        let client = try #require(GoogleBundledClient.client(in: info))
        #expect(client.id == "bundled-example.apps.googleusercontent.com")
        #expect(client.secret == "bundled-example-secret")
    }

    @Test(arguments: [
        [:],
        ["EaveGoogleClientID": "", "EaveGoogleClientSecret": ""],
        ["EaveGoogleClientID": "  ", "EaveGoogleClientSecret": "\n"],
        // An unexpanded build setting, as a SwiftPM bundle copied without substitution would carry.
        ["EaveGoogleClientID": "$(EAVE_GOOGLE_CLIENT_ID)", "EaveGoogleClientSecret": "$(EAVE_GOOGLE_CLIENT_SECRET)"],
    ] as [[String: String]])
    func missingOrUnexpandedKeysAreAbsent(info: [String: String]) {
        #expect(GoogleBundledClient.status(in: info) == .absent)
        #expect(GoogleBundledClient.client(in: info) == nil)
    }

    @Test func absentWithoutAnInfoDictionary() {
        #expect(GoogleBundledClient.status(in: nil) == .absent)
    }

    @Test(arguments: [
        ["EaveGoogleClientID": "bundled-example.apps.googleusercontent.com"],
        ["EaveGoogleClientSecret": "bundled-example-secret"],
        ["EaveGoogleClientID": "bundled-example.example.com", "EaveGoogleClientSecret": "secret"],
        ["EaveGoogleClientID": ".apps.googleusercontent.com", "EaveGoogleClientSecret": "secret"],
        ["EaveGoogleClientID": "YOUR_CLIENT_ID.apps.googleusercontent.com", "EaveGoogleClientSecret": "YOUR_CLIENT_SECRET"],
        ["EaveGoogleClientID": "bundled example.apps.googleusercontent.com", "EaveGoogleClientSecret": "secret"],
        ["EaveGoogleClientID": "bundled-example.apps.googleusercontent.com", "EaveGoogleClientSecret": "has space"],
    ] as [[String: String]])
    func malformedOrHalfConfiguredClientsAreInvalid(info: [String: String]) {
        #expect(GoogleBundledClient.status(in: info) == .invalid)
        #expect(GoogleBundledClient.client(in: info) == nil)
    }

    @Test func nonStringValuesAreIgnored() {
        let info: [String: Any] = ["EaveGoogleClientID": 42, "EaveGoogleClientSecret": true]
        #expect(GoogleBundledClient.status(in: info) == .absent)
    }

    // MARK: Combined consent

    @Test func combinedScopesAreTheReadScopesThenTheEditScopesOnce() {
        #expect(GoogleCombinedConsent.readScopes == [tasksScope, calendarListScope, calendarEventsScope])
        #expect(GoogleCombinedConsent.scopes == [tasksScope, calendarListScope, calendarEventsScope,
                                                 "openid", emailScope, fullTasksScope, ownedEventsScope])
        #expect(Set(GoogleCombinedConsent.scopes) == Set(GoogleCombinedConsent.readScopes + GoogleSource.testWriteScopes))
        #expect(GoogleCombinedConsent.scopes.count == Set(GoogleCombinedConsent.scopes).count)
        // Least privilege: never full Calendar access, which would reach calendars the person doesn't own.
        #expect(!GoogleCombinedConsent.scopes.contains { $0.hasSuffix("/calendar") || $0.hasSuffix("/calendar.events") })
    }

    @Test func editsNeedEveryEditScope() {
        #expect(GoogleCombinedConsent.editsGranted(Set(GoogleCombinedConsent.scopes)))
        #expect(!GoogleCombinedConsent.editsGranted(Set(GoogleCombinedConsent.readScopes)))
        #expect(!GoogleCombinedConsent.editsGranted(Set(GoogleCombinedConsent.scopes).subtracting(["openid"])))
        #expect(!GoogleCombinedConsent.editsGranted(Set(GoogleCombinedConsent.scopes).subtracting([ownedEventsScope])))
    }

    @Test func fullTasksAccessAlsoConnectsTasks() {
        #expect(GoogleCombinedConsent.connectedSources(granted: [fullTasksScope]) == [.tasks])
        #expect(GoogleCombinedConsent.connectedSources(granted: [ownedEventsScope, calendarListScope]).isEmpty)
        #expect(GoogleCombinedConsent.connectedSources(granted: Set(GoogleCombinedConsent.scopes)) == [.tasks, .calendar])
    }

    @Test func fullSignInGrantsEditing() async throws {
        let all = GoogleCombinedConsent.scopes.joined(separator: " ")
        let endpoint = TokenEndpoint(exchangeScope: all)
        let outcome = try await GoogleOneClickSignIn(authorize: approvingBrowser(), transport: endpoint.send)
            .run(client: bundledClient)
        #expect(outcome.sources == [.tasks, .calendar])
        #expect(outcome.editsGranted)
        #expect(outcome.grants(client: bundledClient)[.tasks]?.scopes == GoogleCombinedConsent.scopes.sorted())
    }

    @Test func editGrantRefreshesWithItsRecordedScopes() throws {
        let legacy = GoogleCredentials.WriteGrant(subject: "subject-fixture", email: "person@example.com",
                                                  client: bundledClient, refreshToken: "refresh-fixture")
        let decoded = try JSONDecoder().decode(GoogleCredentials.WriteGrant.self, from: JSONEncoder().encode(legacy))
        #expect(decoded.scopes == nil)
        #expect(decoded.refreshScopes == GoogleSource.testWriteScopes)
        let shared = GoogleCredentials.WriteGrant(subject: "subject-fixture", email: "person@example.com",
                                                  client: bundledClient, refreshToken: "refresh-fixture",
                                                  scopes: GoogleCombinedConsent.scopes.sorted())
        let round = try JSONDecoder().decode(GoogleCredentials.WriteGrant.self, from: JSONEncoder().encode(shared))
        #expect(round.refreshScopes == GoogleCombinedConsent.scopes.sorted())
    }

    @Test func oneSignInConnectsBothSourcesWithOneBrowserConsent() async throws {
        let endpoint = TokenEndpoint(exchangeScope: "\(calendarEventsScope) \(tasksScope) \(calendarListScope)")
        let browsers = Browsers()
        let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(seen: browsers.append), transport: endpoint.send)
        let outcome = try await signIn.run(client: bundledClient)

        #expect(browsers.urls.count == 1)
        let browser = try #require(browsers.urls.first)
        #expect(query(browser, "client_id") == bundledClient.id)
        #expect(query(browser, "scope") == GoogleCombinedConsent.scopes.joined(separator: " "))
        #expect(query(browser, "code_challenge_method") == "S256")
        #expect(query(browser, "redirect_uri") == "http://127.0.0.1:49152/oauth/callback")
        #expect(query(browser, "access_type") == "offline")

        #expect(outcome.sources == [.tasks, .calendar])
        // Granular consent: the person allowed viewing only.
        #expect(outcome.granted == Set(GoogleCombinedConsent.readScopes))
        #expect(!outcome.editsGranted)
        #expect(outcome.accessToken == "verified-access")
        #expect(outcome.refreshToken == "refresh-fixture")
        let requests = endpoint.requests
        #expect(requests.map { $0["grant_type"] } == ["authorization_code", "refresh_token"])
        #expect(requests.allSatisfy { $0["client_id"] == bundledClient.id && $0["client_secret"] == bundledClient.secret })
        #expect(requests[0]["code"] == "code-fixture")
        #expect(requests[0]["code_verifier"]?.count == 43)
        #expect(requests[1]["refresh_token"] == "refresh-fixture")

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(outcome.accessExpiry(now: now) == now.addingTimeInterval(3540))

        var next = 0
        let ids = [UUID(), UUID()]
        let grants = outcome.grants(client: bundledClient) { _ in defer { next += 1 }; return ids[next] }
        let tasks = try #require(grants[.tasks])
        let calendar = try #require(grants[.calendar])
        #expect(tasks.refreshToken == calendar.refreshToken)
        #expect(tasks.client.id == bundledClient.id && calendar.client.id == bundledClient.id)
        #expect(Set([tasks.connection, calendar.connection]) == Set(ids))
        #expect(tasks.scopes == GoogleCombinedConsent.readScopes.sorted())
        #expect(tasks.subject == nil && tasks.email == nil)
    }

    @Test func partialGrantConnectsOnlyFullyGrantedSources() async throws {
        let endpoint = TokenEndpoint(exchangeScope: "\(tasksScope) \(calendarListScope)",
                                     refreshScope: "\(calendarListScope) \(tasksScope)")
        let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(), transport: endpoint.send)
        let outcome = try await signIn.run(client: importedClient)
        #expect(outcome.sources == [.tasks])
        let grants = outcome.grants(client: importedClient)
        #expect(grants.keys.sorted { $0.rawValue < $1.rawValue } == [.tasks])
        #expect(grants[.tasks]?.scopes == [calendarListScope, tasksScope].sorted())
    }

    @Test func nothingUsableGrantedFails() async {
        let endpoint = TokenEndpoint(exchangeScope: calendarListScope)
        let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(), transport: endpoint.send)
        await #expect(throws: GoogleOneClickSignIn.Failure.nothingGranted) { try await signIn.run(client: bundledClient) }
        #expect(endpoint.requests.count == 1, "Nothing is refreshed or saved without a usable grant")
    }

    @Test func scopesBeyondTheRequestAreRejected() async {
        let endpoint = TokenEndpoint(exchangeScope: "\(tasksScope) https://www.googleapis.com/auth/calendar")
        let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(), transport: endpoint.send)
        await #expect(throws: OAuthAuthorization.Failure.unexpectedScope) { try await signIn.run(client: bundledClient) }
    }

    @Test func aVerifyingRefreshWithDifferentScopesIsRejected() async {
        let endpoint = TokenEndpoint(exchangeScope: GoogleCombinedConsent.scopes.joined(separator: " "),
                                     refreshScope: tasksScope)
        let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(), transport: endpoint.send)
        await #expect(throws: OAuthAuthorization.Failure.unexpectedScope) { try await signIn.run(client: bundledClient) }
    }

    @Test func declinedAndBlockedConsentsMapToFriendlyFailures() async throws {
        for (error, expected) in [("access_denied", GoogleSignInFailure.declined),
                                  ("admin_policy_enforced", .blocked), ("org_internal", .blocked)] {
            let signIn = GoogleOneClickSignIn(authorize: approvingBrowser(error: error),
                                              transport: TokenEndpoint(exchangeScope: tasksScope).send)
            do {
                _ = try await signIn.run(client: bundledClient)
                Issue.record("Expected \(error) to fail")
            } catch {
                #expect(GoogleSignInFailure(error) == expected)
            }
        }
    }

    @Test func blockedReasonsAreSanitized() throws {
        let flow = try OAuthAuthorization(clientID: bundledClient.id, scopes: GoogleCombinedConsent.scopes, port: 49152)
        let state = try #require(query(flow.browserURL(), "state"))
        var components = URLComponents(string: "http://127.0.0.1:49152/oauth/callback")!
        components.queryItems = [.init(name: "state", value: state), .init(name: "error", value: "<script>")]
        #expect(throws: OAuthAuthorization.Failure.blocked("unknown")) { try flow.code(from: components.url!) }
        components.queryItems = [.init(name: "state", value: state), .init(name: "error", value: "org_internal")]
        #expect(throws: OAuthAuthorization.Failure.blocked("org_internal")) { try flow.code(from: components.url!) }
    }

    @Test func failuresHaveMessagesForEveryCase() {
        let cases: [(any Error, GoogleSignInFailure)] = [
            (CancellationError(), .cancelled),
            (URLError(.cancelled), .cancelled),
            (URLError(.notConnectedToInternet), .offline),
            (OAuthAuthorization.Failure.timeout, .timedOut),
            (OAuthAuthorization.Failure.rejected(401), .clientRejected),
            (OAuthAuthorization.Failure.rejected(400), .clientRejected),
            (OAuthAuthorization.Failure.rejected(503), .other),
            (OAuthAuthorization.Failure.unexpectedScope, .nothingGranted),
        ]
        for (error, expected) in cases { #expect(GoogleSignInFailure(error) == expected) }
        let all: [GoogleSignInFailure] = [.cancelled, .declined, .blocked, .timedOut, .clientRejected, .nothingGranted,
                                          .browserUnavailable, .keychainUnavailable, .offline, .other]
        for failure in all { #expect(!failure.message.isEmpty) }
        #expect(GoogleSignInFailure.timedOut.message.contains("Access blocked"))
    }

    @Test func stateReportsProgress() {
        #expect(GoogleSignInState.waitingForBrowser.isInProgress)
        #expect(GoogleSignInState.finishing.isInProgress)
        #expect(!GoogleSignInState.idle.isInProgress)
        #expect(!GoogleSignInState.connected(sources: [.tasks], missing: [.calendar]).isInProgress)
        #expect(!GoogleSignInState.failed(.declined).isInProgress)
    }

    // MARK: Stored grants and migration

    @Test func legacyPerSourceGrantsDecodeAndKeepTheirScopes() throws {
        let connection = UUID()
        let legacy = #"{"connection":"\#(connection.uuidString)","client":{"id":"imported-example.apps.googleusercontent.com","secret":"imported-example-secret"},"refreshToken":"legacy-refresh"}"#
        let grant = try JSONDecoder().decode(GoogleCredentials.Grant.self, from: Data(legacy.utf8))
        #expect(grant.connection == connection)
        #expect(grant.refreshToken == "legacy-refresh")
        #expect(grant.scopes == nil)
        #expect(grant.scopes(defaultingTo: GoogleSource.calendar.productReadScopes) == GoogleSource.calendar.productReadScopes)
        #expect(GoogleCredentials.Grant(client: importedClient, refreshToken: "r", scopes: [])
            .scopes(defaultingTo: [tasksScope]) == [tasksScope])
    }

    @Test func combinedGrantsRoundTripAndRefreshAgainstTheirStoredScopes() async throws {
        let original = try #require(GoogleCombinedConsent.grants(
            client: bundledClient, refreshToken: "shared-refresh", granted: Set(GoogleCombinedConsent.scopes))[.calendar])
        let decoded = try JSONDecoder().decode(GoogleCredentials.Grant.self, from: JSONEncoder().encode(original))
        #expect(decoded.scopes == GoogleCombinedConsent.scopes.sorted())
        #expect(decoded.connection == original.connection)

        let combinedReply = GoogleCombinedConsent.scopes.reversed().joined(separator: " ")
        let reply: OAuthAuthorization.Transport = { _ in
            (Data(#"{"access_token":"a","token_type":"Bearer","expires_in":3600,"scope":"\#(combinedReply)"}"#.utf8), 200)
        }
        let scopes = decoded.scopes(defaultingTo: GoogleSource.calendar.productReadScopes)
        let flow = try OAuthAuthorization(clientID: decoded.client.id, scopes: scopes, port: 0)
        let tokens = try await flow.refresh(decoded.refreshToken, desktopSecret: decoded.client.secret, using: reply)
        #expect(tokens.grantedScopes == Set(GoogleCombinedConsent.scopes))
        // The per-source check alone would treat the combined token as unexpected, which is why grants store scopes.
        let perSource = try OAuthAuthorization(clientID: decoded.client.id,
                                               scopes: GoogleSource.calendar.productReadScopes, port: 0)
        await #expect(throws: OAuthAuthorization.Failure.unexpectedScope) {
            try await perSource.refresh(decoded.refreshToken, desktopSecret: nil, using: reply)
        }
    }

    @Test func rotatedRefreshTokensUpdateEverySharingGrant() {
        let shared = GoogleCombinedConsent.grants(client: bundledClient, refreshToken: "old",
                                                  granted: Set(GoogleCombinedConsent.scopes))
        let rotated = GoogleCombinedConsent.rotating(shared, from: "old", to: "new")
        #expect(Set(rotated.keys) == [.tasks, .calendar])
        #expect(rotated.values.allSatisfy { $0.refreshToken == "new" })
        #expect(rotated[.tasks]?.connection == shared[.tasks]?.connection)

        var mixed = shared
        mixed[.calendar] = GoogleCredentials.Grant(client: importedClient, refreshToken: "separate")
        #expect(Set(GoogleCombinedConsent.rotating(mixed, from: "old", to: "new").keys) == [.tasks])
        #expect(GoogleCombinedConsent.rotating(shared, from: "old", to: "old").isEmpty)
        #expect(GoogleCombinedConsent.rotating(shared, from: "old", to: "").isEmpty)
    }
}

private final class Browsers: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [URL] = []
    var urls: [URL] { lock.withLock { opened } }
    func append(_ url: URL) { lock.withLock { opened.append(url) } }
}
