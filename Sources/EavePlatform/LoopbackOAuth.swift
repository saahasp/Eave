import Foundation
import EaveDomain
import Network

public enum LoopbackOAuth {
    private enum Event: Sendable {
        case port(UInt16)
        case callback(URL)
        case failure
    }

    private static let host = IPv4Address("127.0.0.1")!

    public static func receive(
        clientID: String,
        source: GoogleSource,
        timeout: Duration = .seconds(120),
        openBrowser: @escaping @Sendable (URL) async throws -> Void
    ) async throws -> (OAuthAuthorization, String) {
        try await receive(clientID: clientID, scopes: [source.readOnlyScope], timeout: timeout, openBrowser: openBrowser)
    }

    public static func receive(
        clientID: String, scopes: [String], timeout: Duration = .seconds(120),
        openBrowser: @escaping @Sendable (URL) async throws -> Void
    ) async throws -> (OAuthAuthorization, String) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(host), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "Eave OAuth loopback")
        let (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(16))
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                if let port = listener?.port?.rawValue { continuation.yield(.port(port)) }
                else { continuation.yield(.failure) }
            case .failed: continuation.yield(.failure)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak listener] connection in
            guard let port = listener?.port?.rawValue else { connection.cancel(); return }
            connection.start(queue: queue)
            read(connection, port: port, pending: Data(), on: queue, continuation: continuation)
        }
        listener.start(queue: queue)
        defer {
            listener.cancel()
            continuation.finish()
        }
        return try await withThrowingTaskGroup(of: (OAuthAuthorization, String).self) { group in
            group.addTask {
                try await Task.sleep(for: timeout)
                throw OAuthAuthorization.Failure.timeout
            }
            group.addTask {
                var authorization: OAuthAuthorization?
                for await event in events {
                    try Task.checkCancellation()
                    switch event {
                    case .port(let port):
                        let session = try OAuthAuthorization(clientID: clientID, scopes: scopes, port: port)
                        authorization = session
                        try await openBrowser(session.browserURL())
                    case .callback(let url):
                        guard let authorization else { continue }
                        do { return (authorization, try authorization.code(from: url)) }
                        catch OAuthAuthorization.Failure.denied { throw OAuthAuthorization.Failure.denied }
                        catch OAuthAuthorization.Failure.blocked(let reason) { throw OAuthAuthorization.Failure.blocked(reason) }
                        catch { continue }
                    case .failure: throw OAuthAuthorization.Failure.unavailable
                    }
                }
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func read(
        _ connection: NWConnection, port: UInt16, pending: Data, on queue: DispatchQueue,
        continuation: AsyncStream<Event>.Continuation
    ) {
        if pending.isEmpty { queue.asyncAfter(deadline: .now() + 5) { connection.cancel() } }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { bytes, _, complete, error in
            let data = pending + (bytes ?? Data())
            guard error == nil, data.count <= 8192 else { connection.cancel(); return }
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(decoding: data[..<end.lowerBound], as: UTF8.self)
                let url = callbackURL(headers: headers, port: port)
                let body = url == nil ? "Invalid callback." : "Callback received. Return to Eave to check the result."
                let status = url == nil ? "400 Bad Request" : "200 OK"
                let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    if let url { continuation.yield(.callback(url)) }
                })
            } else if complete {
                connection.cancel()
            } else {
                read(connection, port: port, pending: data, on: queue, continuation: continuation)
            }
        }
    }

    static func callbackURL(headers: String, port: UInt16) -> URL? {
        let lines = headers.components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ", omittingEmptySubsequences: false)
        guard let request, request.count == 3, request[0] == "GET",
              request[2] == "HTTP/1.1", request[1].hasPrefix("/oauth/callback?"),
              !request[1].contains("#") else { return nil }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1,
              hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)" else {
            return nil
        }
        return URL(string: "http://127.0.0.1:\(port)\(request[1])")
    }
}
