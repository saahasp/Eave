import AppKit
import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import EaveSync
import Observation

@MainActor
@Observable
final class GoogleWrites {
    private(set) var ready = false
    private(set) var subject: String?
    private(set) var email: String?
    private(set) var grantClientID: String?
    /// True when editing came from the one-click sign-in, which approves every eligible collection by default
    /// unless the person made it view only (ADR 0031).
    private(set) var editsByDefault = false
    /// True while ``adopt(client:refreshToken:accessToken:expiresIn:granted:)`` verifies the account.
    private(set) var adopting = false
    private(set) var authorizing = false
    private(set) var working = false
    private(set) var requiresConsent = false
    private(set) var message: String?
    private(set) var selection: GoogleWriteSelection?
    private(set) var candidates: GoogleWriteClient.Candidates?
    private(set) var entries: [GoogleMutation] = []

    @ObservationIgnored private let credentials = GoogleCredentials()
    @ObservationIgnored private let outbox = GoogleOutbox()
    @ObservationIgnored private let network = GoogleNetwork()
    @ObservationIgnored private var operation: Task<Void, Never>?
    /// The retry timer runs whether or not Eave is frontmost (ADR 0015).
    @ObservationIgnored private let scheduler = RefreshScheduler(policy: .outbox)
    @ObservationIgnored private var issuePaused = false
    @ObservationIgnored private var changedSources: Set<GoogleSource> = []
    @ObservationIgnored private var access: (subject: String, token: String, until: Date)?
    @ObservationIgnored var didWrite: ((GoogleSource) -> Void)?

    let collections: CollectionSettings

    /// Set only by ``init(preview:)``: no Keychain, outbox file or network.
    @ObservationIgnored private var previewing = false

    init(collections: CollectionSettings) { self.collections = collections }

    /// Preview only (`--render-gallery`): a restored, read-only write path with an empty queue. It never reads
    /// Keychain or the outbox, and every write is refused.
    init(preview collections: CollectionSettings) {
        self.collections = collections
        previewing = true
        ready = true
    }

    /// Preview only: the one-click edit grant for `email`, with `editable` collections approved by default.
    /// Still no Keychain, outbox or network, and every write is still refused.
    init(preview collections: CollectionSettings, editingAs email: String, editable: [GoogleSource: [String]]) {
        self.collections = collections
        previewing = true
        ready = true
        subject = "preview-subject"
        self.email = email
        editsByDefault = true
        previewEditable = Set(editable.flatMap { source, ids in ids.map { "\(source.rawValue)/\($0)" } })
        collections.approveByDefault(editable.flatMap { source, ids in
            ids.map { CollectionWriteApproval(.init(.init(source), $0), account: "preview-subject") }
        })
    }

    @ObservationIgnored private var previewEditable: Set<String> = []

    func approval(source: GoogleSource, id: String) -> CollectionWriteApproval? {
        subject.map { .init(.init(.init(source), id), account: $0) }
    }

    func setPersonalApproval(_ approved: Bool, for candidate: GoogleWriteClient.Candidate,
                             approval: CollectionWriteApproval) {
        guard approval == self.approval(source: candidate.source, id: candidate.id),
              candidates?.personalCollections.contains(where: { $0.id == candidate.id && $0.source == candidate.source }) == true,
              selection?.allows(source: candidate.source, collectionID: candidate.id) != true else { return }
        collections.setApproval(approved, for: approval)
        sync()
    }

    private var authorizations: [GoogleWriteSelection] {
        let test = selection.map { [$0] } ?? []
        guard let subject else { return test }
        return test + collections.access.googlePersonalSelections(account: subject)
    }

    private enum Failure: Error { case auth, identity, absentClient, browser }

    func restore() async {
        guard !previewing else { return }
        do {
            entries = try await outbox.entries()
            let grant = try await credentials.writeGrant()
            email = grant?.email
            subject = grant?.subject
            grantClientID = grant?.client.id
            selection = grant?.selection
            editsByDefault = grant?.scopes != nil
            ready = true
            // Due entries dispatch at launch without waiting for activation (ADR 0015). With default edits,
            // the eligible collections load first, so new lists are approved before the queue runs.
            if editsByDefault { refreshCandidates() } else { sync() }
        } catch {
            message = "Couldn’t load Google write authorization or the local queue."
        }
    }

    /// Activation and wake dispatch anything due now. The retry timer covers the rest.
    func activate() {
        guard ready else { return }
        if editsByDefault, candidates == nil, !requiresConsent { refreshCandidates() } else { sync() }
    }

    /// Adopts the edit access granted by the one-click sign-in (ADR 0031), which shares its refresh token with
    /// the read grants. Verifies the account, saves the edit grant, then loads and approves eligible collections.
    /// A different account replaces the old edit grant; its queued changes stay saved but blocked.
    func adopt(client: GoogleCredentials.DesktopClient, refreshToken: String, accessToken: String,
               expiresIn: TimeInterval?, granted: Set<String>) async {
        guard ready, !previewing else { return }
        await operation?.value
        guard operation == nil else { return }
        working = true
        adopting = true
        let task = Task {
            defer { operation = nil; working = false; adopting = false }
            do {
                let identity = try await GoogleWriteClient(accessToken: accessToken, send: network.get).identity()
                guard identity.email_verified, !identity.sub.isEmpty else { throw Failure.identity }
                let kept = identity.sub == subject ? selection : nil
                let grant = GoogleCredentials.WriteGrant(subject: identity.sub, email: identity.email, client: client,
                                                         refreshToken: refreshToken, selection: kept,
                                                         scopes: granted.sorted())
                try await credentials.saveWriteGrant(grant)
                access = (grant.subject, accessToken, Date().addingTimeInterval(max(0, (expiresIn ?? 0) - 60)))
                subject = grant.subject
                email = grant.email
                grantClientID = grant.client.id
                selection = kept
                editsByDefault = true
                requiresConsent = false
                issuePaused = false
                message = nil
                await loadCandidates(accessToken: accessToken)
            } catch {
                message = "Editing couldn’t be turned on. Choose Continue with Google again to retry."
            }
        }
        operation = task
        await task.value
        sync()
    }

    /// Switches one collection between view only and view and edit.
    func setEditing(_ enabled: Bool, source: GoogleSource, id: String) {
        guard let approval = approval(source: source, id: id) else { return }
        collections.setEditing(enabled, for: approval)
        sync()
    }

    /// Whether Eave may edit this collection: it's eligible, shown and approved.
    func edits(_ source: GoogleSource, _ id: String) -> Bool {
        guard let approval = approval(source: source, id: id) else { return false }
        return collections.access.canWrite(approval)
    }

    /// Whether this collection can be edited at all: a list, or a calendar the account owns.
    func canEdit(_ source: GoogleSource, _ id: String) -> Bool {
        if previewing { return previewEditable.contains("\(source.rawValue)/\(id)") }
        return candidates?.personalCollections.contains { $0.source == source && $0.id == id } == true
    }

    func authorize() {
        guard ready, !previewing, operation == nil else { return }
        authorizing = true
        working = true
        message = nil
        operation = Task {
            defer {
                authorizing = false
                working = false
                operation = nil
                schedule()
            }
            do {
                guard let client = try await credentials.activeClient(bundled: GoogleBundledClient.main)?.client else {
                    throw Failure.absentClient
                }
                let scopes = GoogleSource.testWriteScopes
                let (flow, code) = try await LoopbackOAuth.receive(clientID: client.id, scopes: scopes) { url in
                    let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                    guard opened else { throw Failure.browser }
                }
                let tokens = try await flow.exchange(code, desktopSecret: client.secret, using: network.token)
                guard let refresh = tokens.refreshToken else { throw Failure.identity }
                let refreshed = try await flow.refresh(refresh, desktopSecret: client.secret, using: network.token)
                let api = GoogleWriteClient(accessToken: refreshed.accessToken, send: network.get)
                let identity = try await api.identity()
                guard identity.email_verified, !identity.sub.isEmpty,
                      subject == nil || subject == identity.sub else { throw Failure.identity }
                if let selection { try await api.verifySelection(selection) }
                try Task.checkCancellation()
                let grant = GoogleCredentials.WriteGrant(subject: identity.sub, email: identity.email,
                                                         client: client, refreshToken: refreshed.refreshToken ?? refresh,
                                                         selection: selection)
                try await credentials.saveWriteGrant(grant)
                storeAccess(refreshed, subject: grant.subject)
                subject = grant.subject
                email = grant.email
                grantClientID = grant.client.id
                requiresConsent = false
                issuePaused = false
                await loadCandidates(accessToken: refreshed.accessToken)
            } catch is CancellationError {
                message = "Google write consent was cancelled."
            } catch Failure.identity {
                message = "Choose the same verified Google account, or disconnect write access before switching."
            } catch {
                message = "Google test write consent failed. Check that your account is allowed in Google Cloud and the write scopes are configured."
            }
        }
    }

    func cancelAuthorization() {
        if authorizing { operation?.cancel() }
    }

    func refreshCandidates() {
        guard !previewing, operation == nil, let subject else { return }
        working = true
        operation = Task {
            defer {
                operation = nil
                working = false
                if editsByDefault { sync() }
            }
            do { await loadCandidates(accessToken: try await token(for: subject)) }
            catch { setupFailed(error) }
        }
    }

    private func loadCandidates(accessToken: String) async {
        do {
            let loaded = try await GoogleWriteClient(accessToken: accessToken, send: network.get).candidates()
            candidates = loaded
            if editsByDefault, let subject {
                let approvals = loaded.personalCollections
                    .filter { selection?.allows(source: $0.source, collectionID: $0.id) != true }
                    .map { CollectionWriteApproval(.init(.init($0.source), $0.id), account: subject) }
                if collections.approveByDefault(approvals) {
                    didWrite?(.tasks)
                    didWrite?(.calendar)
                }
            }
            message = nil
        } catch {
            candidates = nil
            setupFailed(error)
        }
    }

    func confirmCollections(taskListID: String, calendarID: String) {
        guard !previewing, operation == nil, let subject, selection == nil,
              candidates?.taskListIDs.contains(taskListID) == true,
              candidates?.calendarIDs.contains(calendarID) == true,
              let taskApproval = approval(source: .tasks, id: taskListID),
              let calendarApproval = approval(source: .calendar, id: calendarID),
              !collections.access.personalApprovals.contains(taskApproval),
              !collections.access.personalApprovals.contains(calendarApproval),
              let choice = GoogleWriteSelection(subject: subject, taskListID: taskListID, calendarID: calendarID) else { return }
        working = true
        operation = Task {
            defer {
                operation = nil
                working = false
                if selection != nil { sync() }
            }
            do {
                let token = try await token(for: subject)
                try await GoogleWriteClient(accessToken: token, send: network.get).verifySelection(choice)
                guard var grant = try await credentials.writeGrant(), grant.subject == subject, grant.selection == nil else {
                    throw Failure.auth
                }
                grant.selection = choice
                try await credentials.saveWriteGrant(grant)
                selection = choice
                candidates = nil
                message = nil
                didWrite?(.tasks)
                didWrite?(.calendar)
            } catch {
                setupFailed(error)
            }
        }
    }

    private func setupFailed(_ error: any Error) {
        switch error {
        case Failure.auth, GoogleReadClient.Failure.http(401, _, _), OAuthAuthorization.Failure.unexpectedScope:
            access = nil
            requiresConsent = true
            message = editsByDefault
                ? "Google needs you to sign in again before Eave can edit. Choose Continue with Google in Settings → Accounts."
                : "Reconnect Google write access to choose your test collections."
        case GoogleWriteClient.Failure.outsideTestCollection:
            message = "The selected collections couldn’t be verified. Reload the list and choose the isolated test collections."
        default:
            message = "Couldn’t verify Google test collections. Check the connection and try again."
        }
    }

    func disconnect() {
        guard ready, !previewing, operation == nil, subject != nil else { return }
        working = true
        operation = Task {
            defer { operation = nil; working = false }
            do {
                try await credentials.disconnectWrites()
                subject = nil
                email = nil
                grantClientID = nil
                selection = nil
                editsByDefault = false
                candidates = nil
                access = nil
                requiresConsent = false
                message = entries.isEmpty ? nil : "Pending changes are saved. Select their original account and collections to resume them."
            } catch {
                message = "Couldn’t remove the write grant from Keychain."
            }
        }
    }

    private func authorization(source: GoogleSource, id: String) -> GoogleWriteSelection? {
        guard ready, !authorizing, collections.access.reads(.init(.init(source), id)) else { return nil }
        return authorizations.first { candidate in
            guard candidate.allows(source: source, collectionID: id) else { return false }
            if candidate.isPersonal { return true }
            return !collections.access.personalApprovals.contains(.init(.init(.init(source), id), account: candidate.subject))
        }
    }

    func canQueue(_ source: GoogleSource, _ id: String) -> Bool {
        authorization(source: source, id: id) != nil
    }

    func canQueue(_ source: GoogleSource, _ id: String, baseline: GoogleMutation.Version?) -> Bool {
        guard let selection = authorization(source: source, id: id) else { return false }
        return !selection.isPersonal || baseline == nil || GoogleMutation.Version.usableWriteTag(baseline?.tag) != nil
    }

    func isTestCollection(_ source: GoogleSource, _ id: String) -> Bool {
        selection?.allows(source: source, collectionID: id) == true
    }

    func allows(_ entry: GoogleMutation) -> Bool {
        authorization(source: entry.source, id: entry.collectionID)?.allows(entry) == true
    }

    func enqueue(
        source: GoogleSource, collectionID: String, baseline: GoogleMutation.Version?,
        desired: GoogleMutation.Value?
    ) async -> Bool {
        guard !previewing, let selection = authorization(source: source, id: collectionID) else {
            message = "Choose authorized test collections before queuing changes."
            return false
        }
        guard !selection.isPersonal || baseline == nil || GoogleMutation.Version.usableWriteTag(baseline?.tag) != nil else {
            message = "Google did not provide a usable version for this item. Refresh before editing."
            return false
        }
        guard baseline?.value != desired else { return true }
        let entry = GoogleMutation(subject: selection.subject, source: source, collectionID: collectionID,
                                   baseline: baseline, desired: desired, selection: selection)
        do {
            entries = try await outbox.append(entry, authorizedBy: selection)
            sync()
            return true
        } catch GoogleOutbox.Failure.alreadyQueued {
            message = "This item already has a queued change."
        } catch {
            message = "Couldn’t save the Google change locally."
        }
        return false
    }

    func discard(_ entry: GoogleMutation) {
        if case .sending = entry.state, allows(entry) { return }
        update(entry, next: nil)
    }

    func retry(_ entry: GoogleMutation) {
        guard allows(entry), case .failed = entry.state, !entry.submitted else { return }
        var next = entry
        next.state = .pending(after: nil)
        next.attempts = 0
        update(entry, next: next)
    }

    private func update(_ entry: GoogleMutation, next: GoogleMutation?) {
        guard !previewing else { return }
        Task {
            do {
                entries = try await outbox.replace(entry, with: next)
                sync()
            } catch {
                message = "The queue changed. Refresh the queue and try again."
            }
        }
    }

    func sync() {
        guard ready, !previewing, operation == nil else { return }
        scheduler.cancel()
        issuePaused = false
        working = true
        operation = Task {
            defer {
                operation = nil
                working = false
                for source in changedSources { didWrite?(source) }
                changedSources.removeAll()
                schedule()
            }
            do {
                entries = try await outbox.entries()
                guard !requiresConsent, !authorizations.isEmpty else { return }
                entries = try await outbox.blockUnauthorized(under: authorizations)
                while let next = entries.first(where: { allows($0) && due($0, at: Date()) }),
                      let authorization = next.selection {
                    try await process(next, authorizedBy: authorization)
                    if requiresConsent || Task.isCancelled { return }
                }
            } catch {
                issuePaused = true
                message = "Couldn’t update the local Google queue. Use Sync Queue to retry."
            }
        }
    }

    private func due(_ entry: GoogleMutation, at date: Date) -> Bool {
        switch entry.state {
        case .pending(let after): after.map { $0 <= date } ?? true
        case .sending(let until): until <= date
        default: false
        }
    }

    /// Sleep until the earliest entry's own retry time, which carries its backoff and `Retry-After`.
    private func schedule() {
        guard !issuePaused, !requiresConsent else {
            scheduler.cancel()
            return
        }
        let dates = entries.filter { allows($0) }.compactMap { entry -> Date? in
            switch entry.state {
            case .pending(let after): after ?? scheduler.now
            case .sending(let until): until
            default: nil
            }
        }
        scheduler.arm(at: dates.min()) { [weak self] in self?.sync() }
    }

    private func process(_ entry: GoogleMutation, authorizedBy selection: GoogleWriteSelection) async throws {
        guard selection.allows(entry) else { return }
        if entry.isTaskCreate, entry.submitted {
            var recovered = entry
            recovered.state = .uncertain
            entries = try await outbox.replace(entry, with: recovered)
            return
        }
        var claim = entry
        claim.state = .sending(until: Date().addingTimeInterval(300))
        claim.attempts += 1
        do { entries = try await outbox.replace(entry, with: claim) }
        catch GoogleOutbox.Failure.changed {
            entries = try await outbox.entries()
            return
        }
        let claimed = claim
        let store = outbox
        let network = network
        var next: GoogleMutation?
        var acknowledged = false
        do {
            let token = try await token(for: entry.subject, requiring: selection)
            guard allows(entry) else { throw GoogleWriteClient.Failure.outsideTestCollection }
            let client = GoogleWriteClient(accessToken: token) { request in
                if request.httpMethod != "GET", !(await self.allows(entry)) {
                    throw GoogleWriteClient.Failure.outsideTestCollection
                }
                return try await network.get(request)
            }
            try await client.apply(entry, authorizedBy: selection) {
                var submitted = claimed
                submitted.submitted = true
                _ = try await store.replace(claimed, with: submitted)
            }
            acknowledged = true
        } catch {
            next = classify(error, entry: claim)
        }
        let current = try await outbox.entries()
        guard let saved = current.first(where: { $0.id == claim.id }), saved.state == claim.state else {
            entries = current
            return
        }
        if saved.submitted, next != nil {
            // A known HTTP rejection can be retried. A transport failure after POST cannot.
            if case .uncertain = next?.state { next?.submitted = true }
        }
        entries = try await outbox.replace(saved, with: next)
        if acknowledged {
            message = nil
            changedSources.insert(entry.source)
        }
    }

    private func token(for subject: String, requiring selection: GoogleWriteSelection? = nil) async throws -> String {
        guard var grant = try await credentials.writeGrant(), grant.subject == subject,
              selection == nil || selection == grant.selection || selection?.isPersonal == true else { throw Failure.auth }
        if let access, access.subject == subject, access.until > Date() { return access.token }
        let flow = try OAuthAuthorization(clientID: grant.client.id, scopes: grant.refreshScopes, port: 0)
        let tokens: OAuthAuthorization.Tokens
        do { tokens = try await flow.refresh(grant.refreshToken, desktopSecret: grant.client.secret, using: network.token) }
        catch OAuthAuthorization.Failure.rejected(let code) where code == 400 || code == 401 { throw Failure.auth }
        let identity = try await GoogleWriteClient(accessToken: tokens.accessToken, send: network.get).identity()
        guard identity.sub == subject, identity.email_verified else { throw Failure.auth }
        if let rotated = tokens.refreshToken, rotated != grant.refreshToken {
            if grant.scopes != nil {
                // Shared with the read grants: rotate them all together.
                try await credentials.rotateRefreshToken(from: grant.refreshToken, to: rotated)
            } else {
                grant.refreshToken = rotated
                try await credentials.saveWriteGrant(grant)
            }
        }
        storeAccess(tokens, subject: subject)
        return tokens.accessToken
    }

    private func storeAccess(_ tokens: OAuthAuthorization.Tokens, subject: String) {
        access = (subject, tokens.accessToken, Date().addingTimeInterval(max(0, (tokens.expiresIn ?? 0) - 60)))
    }

    private func classify(_ error: any Error, entry: GoogleMutation) -> GoogleMutation {
        var next = entry
        next.submitted = false
        switch error {
        case GoogleWriteClient.Failure.uncertain:
            next.state = .uncertain
        case GoogleWriteClient.Failure.conflict(let reason):
            next.state = .conflict(reason)
        case GoogleReadClient.Failure.http(412, _, _):
            next.state = .conflict("Google changed this item during the write.")
        case GoogleWriteClient.Failure.outsideTestCollection:
            next.state = .failed("The destination is unavailable or its write approval changed.")
        case GoogleWriteClient.Failure.unsupported:
            next.state = .failed("Google protects this item or this kind of edit is unsupported.")
        case GoogleWriteClient.Failure.rejectedValue:
            next.state = .failed("Google saved a different value. Refresh the source before editing again.")
        case Failure.auth, OAuthAuthorization.Failure.unexpectedScope:
            access = nil
            requiresConsent = true
            message = "Reconnect the same Google account to resume the queue."
            next.state = .pending(after: nil)
        case GoogleReadClient.Failure.http(401, _, _):
            access = nil
            if next.attempts >= 2 {
                requiresConsent = true
                message = "Reconnect the same Google account to resume the queue."
            }
            next.state = .pending(after: Date().addingTimeInterval(2))
        case GoogleReadClient.Failure.http(let code, let reason, let retry)
            where code >= 500 || code == 408 || code == 429 || reason == "rateLimitExceeded" || reason == "userRateLimitExceeded":
            next.state = .pending(after: nextAttempt(next.attempts, retry: retry))
        case OAuthAuthorization.Failure.rejected(let code) where code >= 500 || code == 429:
            next.state = .pending(after: nextAttempt(next.attempts, retry: nil))
        case is URLError, is CancellationError:
            next.state = .pending(after: nextAttempt(next.attempts, retry: nil))
            message = "Google is unreachable. Pending changes are saved for retry."
        case GoogleReadClient.Failure.http(let code, _, _):
            next.state = .failed("Google returned HTTP \(code).")
        default:
            next.state = .failed("The Google change couldn’t be applied.")
        }
        return next
    }

    private func nextAttempt(_ attempts: Int, retry: String?) -> Date {
        scheduler.retryDate(afterFailure: attempts, retryAfter: RetryAfter.seconds(retry, now: scheduler.now))
    }
}
