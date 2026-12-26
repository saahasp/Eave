import Foundation
import EaveDomain

/// Reads a Canvas calendar feed. Failures are fixed categories that never carry the URL (ADR 0008).
public struct CanvasFeedClient: Sendable {
    public struct Response: Sendable {
        public let status: Int
        public let data: Data
        public let etag: String?
        public let lastModified: String?

        public init(status: Int, data: Data, etag: String? = nil, lastModified: String? = nil) {
            self.status = status
            self.data = data
            self.etag = etag
            self.lastModified = lastModified
        }
    }

    public enum TransportFailure: Error, Equatable, Sendable {
        case offline
        case tooLarge
        case network
    }

    public enum Failure: Error, Equatable, Sendable {
        case offline
        /// 401, 403, 404 or 410: usually the feed was reset in Canvas.
        case invalidFeed(status: Int)
        case malformed
        case tooLarge
        case server(status: Int)
        case network

        public var message: String {
            switch self {
            case .offline: "Offline. Showing saved Canvas deadlines."
            case .invalidFeed: "Canvas no longer accepts this feed. Copy the current Calendar Feed URL from Canvas and connect again."
            case .malformed: "Canvas sent a calendar Eave couldn’t read. Showing saved deadlines."
            case .tooLarge: "The Canvas feed is larger than Eave accepts."
            case .server(let status): "Canvas is unavailable (HTTP \(status)). Showing saved deadlines."
            case .network: "Couldn’t reach Canvas. Showing saved deadlines."
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case updated(CanvasSnapshot)
        /// The server confirmed the previous snapshot. Its `fetchedAt` is advanced.
        case notModified(CanvasSnapshot)
        case failed(Failure)
    }

    public typealias Transport = @Sendable (URLRequest) async throws(TransportFailure) -> Response

    private let transport: Transport
    private let limits: ICalendarParser.Limits

    public init(limits: ICalendarParser.Limits = .standard, transport: @escaping Transport) {
        self.limits = limits
        self.transport = transport
    }

    public static func request(for feed: CanvasFeedURL, previous: CanvasSnapshot?) -> URLRequest {
        var request = URLRequest(url: feed.requestURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("text/calendar", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if let previous, previous.host == feed.host {
            if let etag = previous.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = previous.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        }
        return request
    }

    /// The download and the parse run on the concurrent executor, never on the caller's actor.
    @concurrent
    public func fetch(_ feed: CanvasFeedURL, previous: CanvasSnapshot?, now: Date, floatingZone: TimeZone) async -> Outcome {
        let response: Response
        do {
            response = try await transport(Self.request(for: feed, previous: previous))
        } catch {
            switch error {
            case .offline: return .failed(.offline)
            case .tooLarge: return .failed(.tooLarge)
            case .network: return .failed(.network)
            }
        }
        switch response.status {
        case 200:
            guard response.data.count <= limits.maxBytes else { return .failed(.tooLarge) }
            do {
                let document = try ICalendarParser.parse(response.data, floatingZone: floatingZone, limits: limits)
                return .updated(CanvasClassifier.snapshot(from: document, host: feed.host, fetchedAt: now,
                                                          etag: response.etag, lastModified: response.lastModified))
            } catch {
                return .failed(error == .tooLarge || error == .tooManyEvents ? .tooLarge : .malformed)
            }
        case 304:
            guard var previous, previous.host == feed.host else { return .failed(.server(status: 304)) }
            previous.fetchedAt = now
            return .notModified(previous)
        case 401, 403, 404, 410:
            return .failed(.invalidFeed(status: response.status))
        default:
            return .failed(.server(status: response.status))
        }
    }
}
