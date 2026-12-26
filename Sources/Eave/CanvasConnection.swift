import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import EaveSync
import Observation
import OSLog

/// Read-only Canvas deadlines from the user's calendar feed (ADR 0008). Failures never affect other sources.
@Observable
@MainActor
final class CanvasConnection {
    enum State: Equatable {
        case disconnected
        case ready
        case refreshing
        case failed(CanvasFeedClient.Failure)
    }

    private(set) var state: State = .disconnected
    private(set) var host: String?
    private(set) var connectionID: UUID?
    private(set) var snapshot: CanvasSnapshot?
    private(set) var connecting = false
    private(set) var connectMessage: String?
    private(set) var restored = false

    /// Called after a successful full document so Done marks for removed items can be pruned.
    @ObservationIgnored var didReceiveDocument: @MainActor (UUID, Set<String>) -> Void = { _, _ in }
    /// Called when a connection is restored or newly connected, so the model can set its baseline (ADR 0009).
    @ObservationIgnored var didIdentify: @MainActor (UUID) -> Void = { _ in }
    /// Called after disconnecting so the connection's Done marks are removed.
    @ObservationIgnored var didDisconnect: @MainActor (UUID) -> Void = { _ in }

    @ObservationIgnored private var feed: CanvasFeedURL?
    @ObservationIgnored private let credentials = CanvasCredentials()
    @ObservationIgnored private let cache = CanvasCache()
    @ObservationIgnored private let client: CanvasFeedClient
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private let scheduler = RefreshScheduler(policy: .canvas)
    @ObservationIgnored private var refreshState = RefreshState()
    @ObservationIgnored private let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Canvas")

    /// Set only by ``init(previewSnapshot:connection:)``: no Keychain, cache, network or refresh.
    @ObservationIgnored private var previewing = false

    init() {
        let network = CanvasNetwork()
        client = CanvasFeedClient { request throws(CanvasFeedClient.TransportFailure) in try await network.get(request) }
    }

    /// Preview only (`--render-gallery`): a connected feed showing a fixed snapshot. It has no feed URL, so it can't
    /// fetch, and it never reads or writes Keychain or the cache.
    convenience init(previewSnapshot snapshot: CanvasSnapshot, connection: UUID) {
        self.init()
        previewing = true
        host = snapshot.host
        connectionID = connection
        self.snapshot = snapshot
        state = .ready
        restored = true
    }

    /// Preview only (`--render-gallery`): no feed connected yet, for setup's Add More card. It never fetches or reads
    /// or writes Keychain or the cache.
    static func previewDisconnected() -> CanvasConnection {
        let connection = CanvasConnection()
        connection.previewing = true
        connection.restored = true
        return connection
    }

    var connected: Bool { connectionID != nil }
    var refreshing: Bool { state == .refreshing || connecting }
    var failure: CanvasFeedClient.Failure? {
        if case .failed(let failure) = state { return failure }
        return nil
    }

    /// The projection is stale once it misses two scheduled refreshes.
    func isStale(at now: Date) -> Bool {
        guard let fetched = snapshot?.fetchedAt else { return false }
        return now.timeIntervalSince(fetched) > 2 * Self.interval
    }

    /// The frontmost cadence, which background refresh matches (ADR 0008, ADR 0015).
    static var interval: TimeInterval {
        RefreshPolicy.canvas.interval(active: true, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    func restore() async {
        guard !previewing else { return }
        defer { restored = true }
        guard let saved = try? credentials.load() else {
            state = .disconnected
            return
        }
        feed = saved.feed
        host = saved.feed.host
        connectionID = saved.id
        didIdentify(saved.id)
        snapshot = try? await cache.load(connection: saved.id)
        state = .ready
        refreshDue()
    }

    /// Validate the pasted URL with one fetch, then store it with a new connection UUID.
    func connect(_ text: String) async -> Bool {
        guard !previewing else { return false }
        connectMessage = nil
        let candidate: CanvasFeedURL
        do {
            candidate = try CanvasFeedURL(text)
        } catch {
            connectMessage = switch error {
            case .empty: "Paste the Calendar Feed URL from Canvas → Calendar → Calendar Feed."
            case .notHTTPS: "The feed URL must use HTTPS."
            case .invalidHost: "That address doesn’t have a valid Canvas host."
            case .notCanvasFeed: "That doesn’t look like a Canvas calendar feed URL."
            }
            return false
        }
        connecting = true
        defer {
            connecting = false
            scheduleAutomaticRefresh()
        }
        await operation?.value
        let outcome = await client.fetch(candidate, previous: nil, now: .now, floatingZone: .autoupdatingCurrent)
        guard case .updated(let fresh) = outcome else {
            if case .failed(let failure) = outcome { connectMessage = failure.message }
            return false
        }
        do {
            let previous = connectionID
            let saved = try credentials.save(candidate)
            try? await cache.remove()
            try await cache.save(fresh, connection: saved.id)
            if let previous, previous != saved.id { didDisconnect(previous) }
            feed = saved.feed
            host = saved.feed.host
            connectionID = saved.id
            snapshot = fresh
            refreshState.reset()
            refreshState.began(at: scheduler.now)
            state = .ready
            didIdentify(saved.id)
            didReceiveDocument(saved.id, Set(fresh.items.map(\.doneKey)))
            log.info("Canvas connected: \(fresh.assignments.count, privacy: .public) assignments")
            return true
        } catch {
            connectMessage = "Eave couldn’t save the Canvas connection in Keychain."
            return false
        }
    }

    func refresh(manual: Bool = true) {
        guard !previewing, let feed, let connection = connectionID, operation == nil, !connecting else { return }
        if !manual, !scheduler.isDue(refreshState) { return }
        refreshState.began(at: scheduler.now)
        state = .refreshing
        let previous = snapshot
        operation = Task {
            defer {
                operation = nil
                scheduleAutomaticRefresh()
            }
            let outcome = await client.fetch(feed, previous: previous, now: .now, floatingZone: .autoupdatingCurrent)
            guard connectionID == connection else { return }
            switch outcome {
            case .updated(let fresh), .notModified(let fresh):
                try? await cache.save(fresh, connection: connection)
                snapshot = fresh
                refreshState.succeeded()
                state = .ready
                if case .updated = outcome { didReceiveDocument(connection, Set(fresh.items.map(\.doneKey))) }
            case .failed(let failure):
                scheduler.failed(&refreshState)
                state = .failed(failure)
                log.error("Canvas refresh failed: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    func disconnect() async {
        guard !previewing else { return }
        scheduler.cancel()
        operation?.cancel()
        await operation?.value
        let previous = connectionID
        try? credentials.remove()
        try? await cache.remove()
        feed = nil
        host = nil
        connectionID = nil
        snapshot = nil
        refreshState.reset()
        connectMessage = nil
        state = .disconnected
        scheduler.cancel()
        if let previous { didDisconnect(previous) }
    }

    func becameActive() {
        scheduler.isActive = true
        refreshDue()
    }

    /// Refresh continues at the background cadence while Eave isn't frontmost (ADR 0015).
    func becameInactive() {
        scheduler.isActive = false
        scheduleAutomaticRefresh()
    }

    /// Refresh when due in the current mode, for wake and the timer.
    func refreshDue() {
        refresh(manual: false)
        scheduleAutomaticRefresh()
    }

    private func scheduleAutomaticRefresh() {
        // An operation or a connect re-arms when it finishes.
        guard !previewing, connected, operation == nil, !connecting else {
            scheduler.cancel()
            return
        }
        scheduler.arm(for: [refreshState]) { [weak self] in self?.refreshDue() }
    }
}

/// An ephemeral session with no URL cache, cookies, credentials or redirects, and a bounded body.
private final class CanvasNetwork: NSObject, URLSessionTaskDelegate, Sendable {
    private let session: URLSession
    private let maxBytes = ICalendarParser.Limits.standard.maxBytes

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration)
    }

    func get(_ request: URLRequest) async throws(CanvasFeedClient.TransportFailure) -> CanvasFeedClient.Response {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse else { throw CanvasFeedClient.TransportFailure.network }
            if http.expectedContentLength > maxBytes { throw CanvasFeedClient.TransportFailure.tooLarge }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw CanvasFeedClient.TransportFailure.tooLarge }
            }
            return .init(status: http.statusCode, data: data,
                         etag: http.value(forHTTPHeaderField: "ETag"),
                         lastModified: http.value(forHTTPHeaderField: "Last-Modified"))
        } catch let failure as CanvasFeedClient.TransportFailure {
            throw failure
        } catch let error as URLError {
            // URLError carries the failing URL, so only its code is kept.
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff:
                throw .offline
            default:
                throw .network
            }
        } catch {
            throw .network
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
