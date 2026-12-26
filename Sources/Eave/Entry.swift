import AppKit
import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import EaveSync
import SwiftUI

@main
enum Entry {
    @MainActor
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--render-gallery" {
            // Developer render gallery with synthetic data only; ProductivityApp never starts.
            exit(await RenderGallery.run(Array(arguments.dropFirst())))
        }
        guard let command = arguments.first, command.hasPrefix("--verify-") else {
            if arguments.contains("--phase-zero") {
                Shell.main()
            } else {
                // Before any preference is written this launch, so a fresh install is told apart (ADR 0027).
                SetupCoordinator.resolveInstall()
                ProductivityApp.main()
            }
            return
        }
        do {
            switch command {
            case "--verify-sqlite":
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: directory) }
                try SQLiteProbe.verify(at: directory.appendingPathComponent("probe.sqlite"))
            case "--verify-sandbox":
                guard arguments.count == 2 else { throw ProbeError.arguments }
                do {
                    _ = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
                    throw ProbeError.mismatch
                } catch let error as CocoaError where error.code == .fileReadNoPermission {
                    // The harness checks that the same file is readable by its parent.
                }
            case "--verify-keychain":
                guard arguments.count == 3 else { throw ProbeError.arguments }
                try keychain(action: arguments[1], account: arguments[2])
            case "--verify-google":
                guard arguments.count == 3, let source = GoogleSource(rawValue: arguments[2]) else {
                    throw ProbeError.arguments
                }
                try await google(stage: arguments[1], source: source)
            case "--verify-loopback":
                try await loopback()
                try await cancelledLoopback()
            default: throw ProbeError.arguments
            }
            print("PASS \(command)")
        } catch let error as KeychainStore.Failure {
            print("FAIL \(command): Keychain OSStatus \(error.status)")
            exit(1)
        } catch let error as URLError {
            print("FAIL \(command): URL error \(error.code.rawValue)")
            exit(1)
        } catch let error as OAuthAuthorization.Failure {
            print("FAIL \(command): OAuth \(error)")
            exit(1)
        } catch let error as GoogleReadProbe.Rejected {
            print("FAIL \(command): provider HTTP \(error.status)")
            exit(1)
        } catch {
            print("FAIL \(command): \(type(of: error))")
            exit(1)
        }
    }

    enum ProbeError: Error { case arguments, mismatch, browser, response }

    static func keychain(action: String, account: String) throws {
        let store = KeychainStore(service: AppIdentity.scoped("phase0.synthetic"))
        let initial = Data("synthetic-phase-zero".utf8)
        let updated = Data("synthetic-phase-zero-updated".utf8)
        switch action {
        case "write": try store.set(initial, account: account)
        case "update": try store.set(updated, account: account)
        case "read":
            guard try store.get(account: account) == initial else { throw ProbeError.mismatch }
        case "read-updated":
            guard try store.get(account: account) == updated else { throw ProbeError.mismatch }
        case "delete": try store.remove(account: account)
        case "absent":
            guard try store.get(account: account) == nil else { throw ProbeError.mismatch }
        default: throw ProbeError.arguments
        }
    }

    private struct DesktopClientFile: Decodable {
        struct Installed: Decodable {
            let clientId: String
            let clientSecret: String?
        }
        let installed: Installed
    }

    private static func google(stage: String, source: GoogleSource) async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let client = try decoder.decode(DesktopClientFile.self, from: data).installed
        let store = KeychainStore(service: AppIdentity.scoped("phase0.google"))
        let account = "\(client.clientId):\(source.rawValue)"
        switch stage {
        case "authorize":
            let (flow, code) = try await LoopbackOAuth.receive(clientID: client.clientId, source: source) { url in
                guard NSWorkspace.shared.open(url) else { throw ProbeError.browser }
            }
            let tokens = try await flow.exchange(code, desktopSecret: client.clientSecret, using: send)
            try await GoogleReadProbe.verify(source: source, accessToken: tokens.accessToken, send: send)
            guard let refresh = tokens.refreshToken else { throw ProbeError.response }
            try store.set(Data(refresh.utf8), account: account)
        case "refresh":
            guard let refresh = try store.get(account: account) else { throw ProbeError.response }
            let flow = try OAuthAuthorization(clientID: client.clientId, source: source, port: 0)
            let tokens = try await flow.refresh(String(decoding: refresh, as: UTF8.self),
                                                desktopSecret: client.clientSecret, using: send)
            try await GoogleReadProbe.verify(source: source, accessToken: tokens.accessToken, send: send)
            if let rotated = tokens.refreshToken { try store.set(Data(rotated.utf8), account: account) }
        case "clear": try store.remove(account: account)
        default: throw ProbeError.arguments
        }
    }

    static func loopback() async throws {
        let (_, code) = try await LoopbackOAuth.receive(clientID: "synthetic", source: .tasks, timeout: .seconds(5)) { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let redirect = query.first(where: { $0.name == "redirect_uri" })?.value,
                  let state = query.first(where: { $0.name == "state" })?.value,
                  var callback = URLComponents(string: redirect) else { throw ProbeError.response }
            callback.queryItems = [.init(name: "state", value: "wrong"), .init(name: "code", value: "ignored")]
            _ = try await send(URLRequest(url: callback.url!, timeoutInterval: 3))
            callback.queryItems = [.init(name: "state", value: state), .init(name: "code", value: "synthetic")]
            let (_, status) = try await send(URLRequest(url: callback.url!, timeoutInterval: 3))
            guard status == 200 else { throw ProbeError.response }
        }
        guard code == "synthetic" else { throw ProbeError.mismatch }
    }

    static func cancelledLoopback() async throws {
        do {
            _ = try await LoopbackOAuth.receive(clientID: "synthetic", source: .calendar, timeout: .seconds(1)) { _ in }
            throw ProbeError.mismatch
        } catch OAuthAuthorization.Failure.timeout {
            // A browser that never calls back cannot keep the listener alive indefinitely.
        }

        let task = Task {
            try await LoopbackOAuth.receive(clientID: "synthetic", source: .calendar) { _ in
                throw CancellationError()
            }
        }
        do {
            _ = try await task.value
            throw ProbeError.mismatch
        } catch is CancellationError {
            // A cancelled browser handoff tears down the listener.
        }
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProbeError.response }
        return (data, http.statusCode)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

struct Shell: App {
    @NSApplicationDelegateAdaptor(LaunchEvents.self) private var launchEvents

    var body: some Scene {
        Window("Eave", id: "phase-zero") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Eave").font(.largeTitle.weight(.semibold))
                Text("Technical foundation").foregroundStyle(.secondary)
                Diagnostics(launchEvents: launchEvents)
            }
            .frame(width: 530, height: 360, alignment: .center)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
                guard let window = event.object as? NSWindow, window.isVisible else { return }
                launchEvents.markVisible()
            }
            .task { launchEvents.markVisible() }
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class LaunchEvents: NSObject, NSApplicationDelegate {
    private(set) var launchMilliseconds: Double?

    func markVisible() {
        guard launchMilliseconds == nil, NSApp.windows.contains(where: \.isVisible) else { return }
        launchMilliseconds = ProcessSample.launchMilliseconds()
        if CommandLine.arguments.contains("--mark-launch") {
            print("EAVE_WINDOW_READY")
            fflush(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
