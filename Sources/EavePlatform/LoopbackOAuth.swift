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
                let page = CallbackPage(url)
                let body = page.html
                let status = url == nil ? "400 Bad Request" : "200 OK"
                let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n"
                    + "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; img-src data:\r\n"
                    + "Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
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

/// The page the browser shows after Google redirects back to Eave. It's static: no script, no external resources
/// and nothing from the request is echoed into it (the callback's code and state never appear on the page).
public enum CallbackPage: Equatable, Sendable {
    /// Google returned a code. Eave finishes signing in in the app.
    case received
    /// The person chose Cancel on Google's screen.
    case declined
    /// Google returned another error, such as a blocked account.
    case problem
    /// Not a valid callback for this sign-in.
    case invalid

    public init(_ url: URL?) {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            self = .invalid
            return
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            self = error == "access_denied" ? .declined : .problem
        } else if items.contains(where: { $0.name == "code" && !($0.value ?? "").isEmpty }) {
            self = .received
        } else {
            self = .invalid
        }
    }

    var title: String {
        switch self {
        case .received: "You’re all set"
        case .declined: "Sign-in cancelled"
        case .problem: "Google couldn’t sign you in"
        case .invalid: "This link has expired"
        }
    }

    var message: String {
        switch self {
        case .received: "Eave is finishing up and syncing your tasks and calendar. You can close this tab and go back to Eave."
        case .declined: "Nothing was connected. Go back to Eave and choose Continue with Google whenever you’re ready."
        case .problem: "Go back to Eave to see what happened and try again. A personal Google account usually works best."
        case .invalid: "Go back to Eave and choose Continue with Google to start a new sign-in."
        }
    }

    public var html: String {
        let ok = self == .received
        let accent = ok ? "#34c759" : "#ff9f0a"
        let mark = ok
            ? ##"<path d="M15 25.5l6.5 6.5L34 18" fill="none" stroke="#fff" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round"/>"##
            : ##"<path d="M24 14v13" stroke="#fff" stroke-width="4.5" stroke-linecap="round"/><circle cx="24" cy="34" r="2.8" fill="#fff"/>"##
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="color-scheme" content="light dark"><title>\(title) · Eave</title>
        <style>
        :root{--bg:#f5f5f7;--card:#fff;--text:#1d1d1f;--muted:#6e6e73;--line:rgba(0,0,0,.08)}
        @media (prefers-color-scheme:dark){:root{--bg:#0b0d10;--card:#16191d;--text:#f5f5f7;--muted:#a1a1a6;--line:rgba(255,255,255,.1)}}
        *{box-sizing:border-box}html,body{height:100%;margin:0}
        body{display:grid;place-items:center;padding:24px;background:radial-gradient(1200px 600px at 50% -10%,rgba(90,200,220,.18),transparent 60%),var(--bg);color:var(--text);font:15px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",sans-serif;-webkit-font-smoothing:antialiased}
        main{width:min(420px,100%);padding:40px 36px 32px;text-align:center;background:var(--card);border:1px solid var(--line);border-radius:22px;box-shadow:0 20px 60px rgba(0,0,0,.12);animation:rise .5s cubic-bezier(.2,.8,.2,1) both}
        .logo{display:flex;align-items:center;justify-content:center;gap:8px;margin-bottom:28px;color:var(--muted);font-weight:600;letter-spacing:.01em}
        .logo svg{width:28px;height:28px;border-radius:7px}
        .badge{width:64px;height:64px;margin:0 auto 20px;border-radius:50%;background:\(accent);display:grid;place-items:center;box-shadow:0 8px 24px \(accent)55;animation:pop .55s .15s cubic-bezier(.2,1.4,.4,1) both}
        .badge svg{width:40px;height:40px}
        h1{margin:0 0 8px;font-size:24px;line-height:1.2;font-weight:700;letter-spacing:-.01em}
        p{margin:0 auto;max-width:32ch;color:var(--muted)}
        .hint{margin-top:28px;padding-top:18px;border-top:1px solid var(--line);font-size:13px}
        kbd{font:inherit;padding:1px 6px;border:1px solid var(--line);border-radius:5px}
        @keyframes rise{from{opacity:0;transform:translateY(10px)}}
        @keyframes pop{from{opacity:0;transform:scale(.6)}}
        @media (prefers-reduced-motion:reduce){main,.badge{animation:none}}
        </style></head>
        <body><main role="main">
        <div class="logo"><svg viewBox="0 0 64 64" aria-hidden="true"><defs><linearGradient id="b" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#0a2433"/><stop offset="1" stop-color="#2b6d74"/></linearGradient></defs><rect width="64" height="64" rx="15" fill="url(#b)"/><path d="M8,0 Q14,0 14,6 L14,14 Q14,26 26,26 L38,26 Q50,26 50,14 L50,6 Q50,0 56,0 Z" fill="#000"/><circle cx="22.5" cy="11.5" r="5.2" fill="none" stroke="#5ac8dc" stroke-width="2.6" stroke-dasharray="32.7" stroke-dashoffset="8" stroke-linecap="round" transform="rotate(-90 22.5 11.5)"/><rect x="33" y="9" width="11" height="5" rx="2.5" fill="#5ac8dc"/></svg>Eave</div>
        <div class="badge" aria-hidden="true"><svg viewBox="0 0 48 48">\(mark)</svg></div>
        <h1>\(title)</h1>
        <p>\(message)</p>
        <p class="hint">\(ok ? "Close this tab with <kbd>⌘W</kbd>." : "Your Google data hasn’t been changed.")</p>
        </main></body></html>
        """
    }
}
