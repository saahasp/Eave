import AppKit
import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import EaveSync
import Observation

@MainActor
@Observable
final class GoogleConnections: Identifiable {
    let id: UUID?
    struct Status {
        var connected = false
        var connection: UUID?
        var clientID: String?
        var busy = false
        var snapshot: GoogleSnapshot?
        var message: String?
        var requiresConsent = false
        var connectionMessage: String?
        var email: String?
        var subject: String?
    }

    private(set) var ready = false
    private var importedClientID: String?
    /// Whether a client is available for new consents: an imported one, or the one bundled with this build.
    var hasClient: Bool { importedClientID != nil || bundledClient != nil }
    /// Whether the person imported their own Desktop client (the advanced override).
    var hasImportedClient: Bool { importedClientID != nil }
    /// Whether this build carries the maintainer's Desktop client (ADR 0028).
    var hasBundledClient: Bool { bundledClient != nil }
    /// Which client new consents use, or nil when Google needs the import flow first.
    var clientOrigin: GoogleClientOrigin? {
        bundledClient != nil ? .bundled : (importedClientID != nil ? .imported : nil)
    }
    /// The README section that explains bringing your own OAuth client.
    static let setupGuide = URL(string: "https://github.com/saahasp/Eave#set-up-google-tasks-and-calendar")!
    private(set) var importing = false
    private(set) var importMessage: String?
    /// The source a per-source consent is waiting on. A combined consent sets ``signIn`` instead.
    private(set) var authorizing: GoogleSource?
    /// The one-click sign-in for Tasks and Calendar together (``connectAll()``).
    private(set) var signIn: GoogleSignInState = .idle
    private var states: [GoogleSource: Status] = [:]

    @ObservationIgnored private var operations: [GoogleSource: Task<Void, Never>] = [:]
    @ObservationIgnored private let scheduler = RefreshScheduler(policy: .google)
    @ObservationIgnored private var tokens: [GoogleSource: Access] = [:]
    @ObservationIgnored private var refreshes: [GoogleSource: RefreshState] = [:]
    @ObservationIgnored private let cache: GoogleCache
    @ObservationIgnored private let credentials: GoogleCredentials
    @ObservationIgnored private let network = GoogleNetwork()
    @ObservationIgnored private let bundledClient: GoogleCredentials.DesktopClient?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    /// Called after a one-click sign-in that also granted editing, with the shared token (ADR 0031).
    @ObservationIgnored var didGrantEdits: (@MainActor (GoogleCredentials.DesktopClient, GoogleOneClickSignIn.Outcome) async -> Void)?
    /// Set only by ``init(previewSnapshots:connection:email:collections:)``: no Keychain, cache, network or refresh.
    @ObservationIgnored private var previewing = false

    let collections: CollectionSettings

    private static let registryKey = "additional-calendar-accounts.v1"
    private(set) var calendarAccounts: [GoogleConnections] = []
    @ObservationIgnored private weak var parent: GoogleConnections?
    var accountName: String { status(.calendar).email ?? (id == nil ? "Personal Calendar" : "Additional Calendar") }
    var hidden: Bool {
        didSet {
            UserDefaults.standard.set(hidden, forKey: "calendar-account-hidden.\(id?.uuidString ?? "legacy")")
        }
    }
    private var sources: [GoogleSource] { id == nil ? GoogleSource.allCases : [.calendar] }
    var calendarReadScopes: [String] {
        GoogleSource.calendar.productReadScopes + ["openid", "https://www.googleapis.com/auth/userinfo.email"]
    }

    init(collections: CollectionSettings, namespace: UUID? = nil,
         bundledClient: GoogleCredentials.DesktopClient? = GoogleBundledClient.main) {
        self.collections = collections
        self.bundledClient = bundledClient
        self.id = namespace
        self.cache = GoogleCache(namespace: namespace)
        self.credentials = GoogleCredentials(namespace: namespace)
        self.hidden = UserDefaults.standard.bool(forKey: "calendar-account-hidden.\(namespace?.uuidString ?? "legacy")")
        if namespace == nil {
            for uuid in (UserDefaults.standard.stringArray(forKey: Self.registryKey) ?? []).compactMap(UUID.init(uuidString:)) {
                appendCalendarAccount(uuid)
            }
        }
    }

    /// Preview only (`--render-gallery`): connected sources showing fixed snapshots. Never reads Keychain or the
    /// cache, never refreshes and never reads the additional-account registry.
    init(previewSnapshots snapshots: [GoogleSource: GoogleSnapshot], connection: UUID, email: String?,
         collections: CollectionSettings, bundledClient: GoogleCredentials.DesktopClient? = nil) {
        self.collections = collections
        id = nil
        cache = GoogleCache(namespace: nil)
        credentials = GoogleCredentials(namespace: nil)
        self.bundledClient = bundledClient
        hidden = false
        previewing = true
        ready = true
        for (source, snapshot) in snapshots {
            states[source] = Status(connected: true, connection: connection, clientID: "preview", snapshot: snapshot,
                                    email: email)
        }
    }

    private func appendCalendarAccount(_ uuid: UUID) {
        let account = GoogleConnections(collections: CollectionSettings(namespace: uuid), namespace: uuid,
                                        bundledClient: bundledClient)
        account.parent = self
        calendarAccounts.append(account)
    }

    func addCalendarAccount() {
        guard id == nil, !previewing else { return }
        appendCalendarAccount(UUID())
        UserDefaults.standard.set(calendarAccounts.compactMap { $0.id?.uuidString }, forKey: Self.registryKey)
        if let account = calendarAccounts.last { Task { await account.restore() } }
    }

    private var calendarConnections: [GoogleConnections] { [self] + calendarAccounts }

    var visibleCalendarAccounts: [GoogleConnections] { calendarConnections.filter { !$0.hidden } }

    var displayedCalendars: [GoogleSnapshot.CalendarList] {
        let accounts = visibleCalendarAccounts.filter { $0.status(.calendar).snapshot != nil }
        return accounts.flatMap { $0.visibleAccountCalendars(named: accounts.count > 1) }
    }

    private func visibleAccountCalendars(named: Bool) -> [GoogleSnapshot.CalendarList] {
        (status(.calendar).snapshot?.calendars ?? [])
            .filter { reads(.calendar, $0.id) }
            .map { $0.displayed(account: id, name: named ? accountName : nil) }
    }

    /// Whether every visible calendar covers `day` and synced within 30 minutes of `now`, the freshness reference.
    /// A summary planned ahead of its fire time passes the planning time, not the fire time (ADR 0015).
    func calendarAvailabilityIsComplete(on day: GoogleDay, now: Date) -> Bool {
        CalendarAvailability.isComplete(visibleCalendarAccounts.map { account in
            let status = account.status(.calendar)
            return CalendarAvailability.Account(restored: account.ready, connected: status.connected,
                                                hasError: status.message != nil, requiresConsent: status.requiresConsent,
                                                syncedAt: status.snapshot?.syncedAt,
                                                coversDay: status.snapshot?.containsAgendaDay(day) == true)
        }, freshAt: now)
    }

    func calendarProjection(on day: GoogleDay) -> [GoogleSnapshot.CalendarList] {
        let named = visibleCalendarAccounts.filter { $0.status(.calendar).snapshot != nil }.count > 1
        return visibleCalendarAccounts.filter { $0.status(.calendar).snapshot?.containsAgendaDay(day) == true }
            .flatMap { $0.visibleAccountCalendars(named: named) }
    }

    func hasCalendarCoverage(on day: GoogleDay) -> Bool {
        visibleCalendarAccounts.contains { $0.status(.calendar).snapshot?.containsAgendaDay(day) == true }
    }

    func reads(_ source: GoogleSource, _ id: String) -> Bool {
        collections.access.reads(.init(.init(source), id))
    }

    private func excluded(_ source: GoogleSource) -> Set<String> {
        collections.access.excludedIDs(.init(source))
    }

    func setReads(_ enabled: Bool, source: GoogleSource, id: String) {
        guard !previewing else { return }
        collections.setReads(enabled, for: .init(.init(source), id))
        let ids = excluded(source)
        if let snapshot = states[source]?.snapshot {
            states[source]?.snapshot = snapshot.excludingContents(of: ids)
        }
        let connection = status(source).connection
        Task {
            await operations[source]?.value
            guard let connection, status(source).connection == connection else { return }
            if let snapshot = status(source).snapshot {
                do { try await cache.save(snapshot, for: source, connection: connection) }
                catch { report(error, for: source) }
            }
            refresh(source)
        }
    }

    private struct Access {
        let token: String
        let expires: Date

        init(_ response: OAuthAuthorization.Tokens) {
            token = response.accessToken
            expires = Date().addingTimeInterval(max(0, (response.expiresIn ?? 0) - 60))
        }

        init(token: String, expires: Date) {
            self.token = token
            self.expires = expires
        }
    }

    private enum Failure: Error { case browser, reconnect, accountMismatch }

    func status(_ source: GoogleSource) -> Status { states[source] ?? Status() }

    /// A short label for the client a grant was made with, for Advanced settings.
    func clientDescription(_ grantClientID: String?) -> String? {
        guard let grantClientID else { return nil }
        if grantClientID == importedClientID { return "Your OAuth client" }
        if grantClientID == bundledClient?.id { return "Eave’s Google sign-in" }
        return "Previous OAuth client"
    }

    /// Whether any consent, per-source or combined, is waiting on the browser in this account.
    var isAuthorizing: Bool { authorizing != nil || signIn.isInProgress }

    /// Whether `source` is waiting on a browser consent, alone or as part of ``connectAll()``.
    func isAuthorizing(_ source: GoogleSource) -> Bool {
        authorizing == source || (signIn.isInProgress && sources.contains(source))
    }

    /// Whether this build can connect Tasks and Calendar with one Google sign-in: the main account, restored,
    /// with an imported or bundled client. It stays true while a sign-in runs; see ``canStartConnectAll``.
    var canConnectWithOneClick: Bool { ready && !previewing && id == nil && hasClient }

    /// Whether ``connectAll()`` would start now.
    var canStartConnectAll: Bool {
        canConnectWithOneClick && !importing && !isAuthorizing && !calendarAccounts.contains(where: \.isAuthorizing)
            && GoogleCombinedConsent.sources.allSatisfy { operations[$0] == nil }
    }

    /// Whether every source one sign-in covers is connected and doesn't need reconnecting.
    var allConnected: Bool {
        GoogleCombinedConsent.sources.allSatisfy { status($0).connected && !status($0).requiresConsent }
    }

    /// Clears a finished or failed one-click result back to ``GoogleSignInState/idle``.
    func dismissSignInResult() {
        if !signIn.isInProgress { signIn = .idle }
    }

    func restore() async {
        guard !ready, !previewing else { return }
        do { importedClientID = try await credentials.client()?.id }
        catch { importMessage = "Couldn’t read the Google setup from Keychain. Use an Apple Development-signed build." }
        for source in sources {
            do {
                guard let grant = try await credentials.grant(for: source) else { continue }
                states[source] = Status(connected: true, connection: grant.connection, clientID: grant.client.id,
                                        email: grant.email, subject: grant.subject)
                states[source]?.snapshot = try await cache.load(source, connection: grant.connection)?.excludingContents(of: excluded(source))
            } catch {
                states[source, default: Status()].message = "Couldn’t load saved Google data."
            }
        }
        ready = true
        for account in calendarAccounts { Task { await account.restore() } }
        // Refresh at launch either way; the cadence depends on whether Eave is frontmost (ADR 0015).
        if NSApp.isActive { becameActive() } else { refreshDue() }
    }

    func importClient(_ result: Result<URL, any Error>) {
        guard ready, !previewing, !isAuthorizing, !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await credentials.importClient(from: result.get())
                importedClientID = try await credentials.client()?.id
                importMessage = nil
            } catch is KeychainStore.Failure {
                importMessage = "Couldn’t save to Keychain. Use an Apple Development-signed build."
            } catch {
                importMessage = "Choose the OAuth JSON downloaded for a Google Desktop app client."
            }
        }
    }

    /// Stops using the imported client for new consents, falling back to the bundled one. Only offered when this
    /// build has a bundled client, so Google never becomes unconfigured. Existing grants are untouched.
    func removeImportedClient() {
        guard ready, !previewing, hasImportedClient, hasBundledClient, !isAuthorizing, !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await credentials.removeImportedClient()
                importedClientID = nil
                importMessage = nil
            } catch {
                importMessage = "Couldn’t update Keychain. Unlock your Mac and try again."
            }
        }
    }

    func connect(_ source: GoogleSource) {
        guard ready, !previewing, sources.contains(source), hasClient, !importing, !isAuthorizing, operations[source] == nil else { return }
        guard parent?.calendarConnections.contains(where: { $0 !== self && $0.isAuthorizing }) != true,
              !calendarAccounts.contains(where: { $0.isAuthorizing }) else { return }
        authorizing = source
        let previous = status(source)
        states[source]?.connectionMessage = nil
        start(source) {
            defer { self.authorizing = nil }
            do {
                guard let client = try await self.credentials.activeClient(bundled: self.bundledClient)?.client else {
                    throw GoogleCredentials.Failure.invalidClient
                }
                let (flow, code) = try await LoopbackOAuth.receive(clientID: client.id, scopes: self.id == nil ? source.productReadScopes : self.calendarReadScopes) { url in
                    let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                    guard opened else { throw Failure.browser }
                }
                let response = try await flow.exchange(code, desktopSecret: client.secret, using: self.network.token)
                guard let refresh = response.refreshToken else { throw Failure.reconnect }
                let refreshed = try await flow.refresh(refresh, desktopSecret: client.secret, using: self.network.token)
                let access = Access(refreshed)
                let identity: GoogleWriteClient.Identity?
                if self.id != nil {
                    let verified = try await GoogleWriteClient(accessToken: access.token, send: self.network.get).identity()
                    if let subject = previous.subject, subject != verified.sub { throw Failure.accountMismatch }
                    guard verified.email_verified, !verified.sub.isEmpty, !verified.email.isEmpty,
                          self.parent?.calendarConnections.contains(where: {
                              $0 !== self && $0.status(.calendar).subject == verified.sub
                          }) != true else { throw Failure.accountMismatch }
                    identity = verified
                } else { identity = nil }
                let now = Date()
                let snapshot = try await GoogleReadClient(accessToken: access.token, send: self.network.get)
                    .pull(source, previous: nil, now: now, zone: .autoupdatingCurrent, excluded: self.excluded(source))
                if self.id != nil, let primary = snapshot.calendars.first(where: { $0.primary == true }),
                   self.parent?.status(.calendar).snapshot?.calendars.contains(where: {
                       $0.id == primary.id && $0.primary == true
                   }) == true {
                    throw Failure.accountMismatch
                }
                try Task.checkCancellation()
                let grant = GoogleCredentials.Grant(connection: previous.subject == nil ? UUID() : (previous.connection ?? UUID()),
                                                    client: client, refreshToken: refreshed.refreshToken ?? refresh,
                                                    subject: identity?.sub, email: identity?.email)
                try await self.credentials.save(grant, for: source)
                self.tokens[source] = access
                self.refreshes[source, default: RefreshState()].began(at: now)
                self.refreshes[source]?.succeeded()
                let redacted = snapshot.excludingContents(of: self.excluded(source))
                self.states[source] = Status(connected: true, connection: grant.connection, clientID: grant.client.id,
                                             busy: true, snapshot: redacted, email: grant.email, subject: grant.subject)
                try await self.cache.save(redacted, for: source, connection: grant.connection)
            } catch Failure.accountMismatch {
                self.states[source]?.connectionMessage = "Choose the original verified Google account when reconnecting. An account can only be added once."
            } catch {
                guard self.status(source).connection == previous.connection else { throw error }
                if !previous.connected { throw error }
                self.states[source]?.message = previous.message
                if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                    self.states[source]?.connectionMessage = "Reconnect couldn’t finish. The existing connection was kept. Check your Google Cloud setup and try again."
                }
            }
        }
    }

    /// Cancels a sign-in that's waiting on the browser and starts a fresh one, for when Google shows an error
    /// page or the tab was closed. The new attempt gets a new port, state and PKCE verifier.
    func restartConnectAll() {
        guard signIn == .waitingForBrowser, let previous = signInTask else {
            connectAll()
            return
        }
        previous.cancel()
        Task { [weak self] in
            await previous.value
            self?.connectAll()
        }
    }

    func cancelAuthorization() {
        if let authorizing { operations[authorizing]?.cancel() }
        if signIn.isInProgress { signInTask?.cancel() }
    }

    /// Connects Google Tasks and Google Calendar with one browser consent (ADR 0028).
    ///
    /// Uses the imported client when there is one, else the bundled client. Requests the combined read scopes,
    /// accepts a partial grant from Google's granular consent, syncs each granted source once, and only then saves
    /// one Keychain grant per source sharing the refresh token. A failure or cancellation keeps any existing
    /// connections, caches and the write queue as they were. Progress and the result are in ``signIn``.
    func connectAll() {
        guard canStartConnectAll else { return }
        let covered = GoogleCombinedConsent.sources
        signIn = .waitingForBrowser
        for source in covered {
            states[source, default: Status()].busy = true
            states[source]?.message = nil
            states[source]?.connectionMessage = nil
        }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                for source in covered {
                    self.states[source]?.busy = false
                    self.operations[source] = nil
                }
                self.signInTask = nil
                self.scheduleAutomaticRefresh()
            }
            do {
                let sources = try await self.runConnectAll()
                let missing = covered.filter { !sources.contains($0) }
                self.signIn = .connected(sources: sources, missing: missing)
            } catch Failure.browser {
                self.signIn = .failed(.browserUnavailable)
            } catch {
                self.signIn = .failed(GoogleSignInFailure(error))
            }
        }
        signInTask = task
        for source in covered { operations[source] = task }
    }

    private func runConnectAll() async throws -> [GoogleSource] {
        guard let choice = try await credentials.activeClient(bundled: bundledClient) else {
            throw GoogleCredentials.Failure.invalidClient
        }
        let network = self.network
        let flow = GoogleOneClickSignIn(authorize: { [weak self] clientID, scopes in
            // Five minutes, because an unverified app shows Google's warning screen first.
            let result = try await LoopbackOAuth.receive(clientID: clientID, scopes: scopes, timeout: .seconds(300)) { url in
                let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                guard opened else { throw Failure.browser }
            }
            await MainActor.run {
                self?.signIn = .finishing
                // Bring Eave back from the browser so the person sees the result.
                NSApp.activate()
            }
            return result
        }, transport: network.token)
        let outcome = try await flow.run(client: choice.client)
        let now = Date()
        let access = Access(token: outcome.accessToken, expires: outcome.accessExpiry(now: now))
        let reader = GoogleReadClient(accessToken: access.token, send: network.get)
        var snapshots: [GoogleSource: GoogleSnapshot] = [:]
        for source in outcome.sources {
            snapshots[source] = try await reader.pull(source, previous: nil, now: now, zone: .autoupdatingCurrent,
                                                      excluded: excluded(source))
        }
        try Task.checkCancellation()
        let grants = outcome.grants(client: choice.client)
        for source in outcome.sources {
            guard let grant = grants[source], let snapshot = snapshots[source] else { continue }
            try await credentials.save(grant, for: source)
            tokens[source] = access
            refreshes[source, default: RefreshState()].began(at: now)
            refreshes[source]?.succeeded()
            let redacted = snapshot.excludingContents(of: excluded(source))
            states[source] = Status(connected: true, connection: grant.connection, clientID: grant.client.id,
                                    busy: true, snapshot: redacted)
            try await cache.save(redacted, for: source, connection: grant.connection)
        }
        if outcome.editsGranted { await didGrantEdits?(choice.client, outcome) }
        return outcome.sources
    }

    func disconnect(_ source: GoogleSource) {
        guard ready, !previewing, status(source).connected else { return }
        start(source) {
            try await self.cache.remove(source)
            self.states[source]?.snapshot = nil
            try await self.credentials.disconnect(source)
            self.tokens[source] = nil
            self.refreshes[source] = nil
            self.states[source] = Status()
        }
    }

    func refresh(_ source: GoogleSource, manual: Bool = true, force: Bool = false) {
        let state = status(source)
        guard ready, !previewing, state.connected, !state.requiresConsent, operations[source] == nil else { return }
        let now = scheduler.now
        let tracked = refreshes[source] ?? RefreshState()
        if let after = tracked.blocked(at: now) {
            if manual {
                states[source]?.message = "Google sync can retry after \(after.formatted(date: .omitted, time: .shortened))."
            }
            return
        } else if !manual, !force, !scheduler.isDue(tracked) {
            return
        }
        refreshes[source, default: RefreshState()].began(at: now)
        start(source) {
            guard let grant = try await self.credentials.grant(for: source) else { throw Failure.reconnect }
            try await self.pull(source, grant: grant)
        }
    }

    func refreshAfterWrite(_ source: GoogleSource) {
        Task {
            await operations[source]?.value
            refresh(source)
        }
    }

    /// Eave became frontmost: switch to the active cadence and refresh what is due.
    func becameActive() { setActive(true) }

    /// Eave resigned active. Refresh continues at the background cadence (ADR 0015).
    func becameInactive() { setActive(false) }

    private func setActive(_ active: Bool) {
        guard !previewing else { return }
        scheduler.isActive = active
        for account in calendarAccounts { account.setActive(active) }
        guard ready else { return }
        refreshSources()
    }

    /// Refresh every source that is due in the current mode, for launch, wake and the timer.
    func refreshDue() {
        guard !previewing else { return }
        for account in calendarAccounts { account.refreshDue() }
        guard ready else { return }
        refreshSources()
    }

    /// Refresh calendars whose last attempt is older than `age`, still respecting backoff. The morning summary asks
    /// for this before its fire time so its free time can be offered (ADR 0015).
    func refreshCalendars(olderThan age: TimeInterval) {
        guard !previewing else { return }
        for account in calendarAccounts { account.refreshCalendars(olderThan: age) }
        guard ready else { return }
        let state = refreshes[.calendar] ?? RefreshState()
        if state.blocked(at: scheduler.now) == nil, state.isDue(at: scheduler.now, interval: age) {
            refresh(.calendar, manual: false, force: true)
        }
    }

    private func refreshSources() {
        for source in sources { refresh(source, manual: false) }
        scheduleAutomaticRefresh()
    }

    private func scheduleAutomaticRefresh() {
        let eligible = sources.filter { source in
            let state = status(source)
            return state.connected && !state.requiresConsent && operations[source] == nil
        }
        guard ready, !eligible.isEmpty else {
            scheduler.cancel()
            return
        }
        scheduler.arm(for: eligible.map { refreshes[$0] ?? RefreshState() }) { [weak self] in
            guard let self else { return }
            self.refreshSources()
        }
    }

    private func start(_ source: GoogleSource, operation: @escaping @MainActor () async throws -> Void) {
        guard operations[source] == nil else { return }
        states[source, default: Status()].busy = true
        states[source]?.message = nil
        operations[source] = Task {
            defer {
                states[source]?.busy = false
                operations[source] = nil
                scheduleAutomaticRefresh()
            }
            do { try await operation() }
            catch is CancellationError {}
            catch let error as URLError where error.code == .cancelled {}
            catch { report(error, for: source) }
        }
    }

    private func pull(_ source: GoogleSource, grant: GoogleCredentials.Grant) async throws {
        let now = Date()
        refreshes[source, default: RefreshState()].began(at: scheduler.now)
        let snapshot: GoogleSnapshot
        do { snapshot = try await download(source, grant: grant, now: now) }
        catch GoogleReadClient.Failure.http(401, _, _) {
            tokens[source] = nil
            guard let currentGrant = try await credentials.grant(for: source) else { throw Failure.reconnect }
            do { snapshot = try await download(source, grant: currentGrant, now: now) }
            catch GoogleReadClient.Failure.http(401, _, _) { throw Failure.reconnect }
        }
        try Task.checkCancellation()
        let redacted = snapshot.excludingContents(of: excluded(source))
        try await cache.save(redacted, for: source, connection: grant.connection)
        states[source]?.snapshot = redacted.excludingContents(of: excluded(source))
        refreshes[source]?.succeeded()
    }

    private func download(
        _ source: GoogleSource, grant: GoogleCredentials.Grant, now: Date
    ) async throws -> GoogleSnapshot {
        let access: Access
        if let current = tokens[source], current.expires > Date() {
            access = current
        } else {
            let scopes = grant.scopes(defaultingTo: id == nil ? source.productReadScopes : calendarReadScopes)
            let flow = try OAuthAuthorization(clientID: grant.client.id, scopes: scopes, port: 0)
            let result: OAuthAuthorization.Tokens
            do {
                result = try await flow.refresh(grant.refreshToken, desktopSecret: grant.client.secret, using: network.token)
            } catch OAuthAuthorization.Failure.rejected(let http) where http == 400 || http == 401 {
                throw Failure.reconnect
            }
            if let subject = grant.subject {
                let identity = try await GoogleWriteClient(accessToken: result.accessToken, send: network.get).identity()
                guard identity.email_verified, identity.sub == subject else { throw Failure.reconnect }
            } else if id != nil {
                throw Failure.reconnect
            }
            if let rotated = result.refreshToken, rotated != grant.refreshToken {
                var updated = grant
                updated.refreshToken = rotated
                try await credentials.save(updated, for: source)
                // Grants from one combined consent share the token, so keep the other source in step.
                if grant.scopes != nil {
                    try await credentials.rotateRefreshToken(from: grant.refreshToken, to: rotated)
                }
            }
            access = Access(result)
            tokens[source] = access
        }
        let client = GoogleReadClient(accessToken: access.token, send: network.get)
        return try await client.pull(source, previous: status(source).snapshot, now: now, zone: .autoupdatingCurrent, excluded: excluded(source))
    }

    private func report(_ error: any Error, for source: GoogleSource) {
        let message: String
        switch error {
        case Failure.reconnect, OAuthAuthorization.Failure.unexpectedScope:
            states[source]?.requiresConsent = true
            tokens[source] = nil
            message = "Google authorization is missing or expired. Reconnect to resume syncing."
        case OAuthAuthorization.Failure.denied:
            message = "Google access was declined."
        case OAuthAuthorization.Failure.timeout:
            message = "Google sign-in timed out. Try connecting again."
        case Failure.browser:
            message = "Eave couldn’t open your browser."
        case is KeychainStore.Failure:
            message = "Keychain is unavailable. Unlock your Mac and use an Apple Development-signed build."
        case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code):
            backOff(source, retryAfter: nil)
            message = "Offline. Showing the last synced data when available. Refresh after reconnecting."
        case is URLError:
            backOff(source, retryAfter: nil)
            message = "Google couldn’t be reached. Eave will retry automatically."
        case GoogleReadClient.Failure.http(let status, let reason, let retryAfter)
            where status == 429 || status >= 500 || reason == "rateLimitExceeded" || reason == "userRateLimitExceeded":
            backOff(source, retryAfter: retryAfter)
            message = "Google sync is temporarily unavailable. Eave will retry automatically."
        case OAuthAuthorization.Failure.rejected(let status) where status == 429 || status >= 500:
            backOff(source, retryAfter: nil)
            message = "Google authorization is temporarily unavailable. Eave will retry connected sources."
        case GoogleReadClient.Failure.http(403, _, _):
            message = "Google refused access. Check that the API is enabled and your account has access."
        case GoogleReadClient.Failure.http(let status, _, _), OAuthAuthorization.Failure.rejected(let status):
            message = "Google returned HTTP \(status). Check your Google Cloud setup and try again."
        case is CocoaError:
            message = "Eave couldn’t update the local Google cache."
        default:
            message = "Google sync couldn’t finish. Try again in Settings."
        }
        refreshes[source]?.clearRetry(ifPassedAt: scheduler.now)
        states[source]?.message = message
    }

    private func backOff(_ source: GoogleSource, retryAfter: String?) {
        var state = refreshes[source] ?? RefreshState()
        scheduler.failed(&state, retryAfter: RetryAfter.seconds(retryAfter, now: scheduler.now))
        refreshes[source] = state
    }
}

final class GoogleNetwork: NSObject, URLSessionTaskDelegate, Sendable {
    private let session: URLSession

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration)
    }

    func get(_ request: URLRequest) async throws -> GoogleReadClient.Response {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw GoogleReadClient.Failure.invalidResponse }
        return .init(data: data, status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    }

    func token(_ request: URLRequest) async throws -> (Data, Int) {
        let response = try await get(request)
        return (response.data, response.status)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
