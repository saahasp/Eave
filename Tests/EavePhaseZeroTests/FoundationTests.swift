import CryptoKit
import Foundation
import EaveDomain
import EavePersistence
@testable import EavePlatform
import EaveSync
import Testing

private func query(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private func callback(_ flow: OAuthAuthorization, _ items: [URLQueryItem]) -> URL {
    var target = URLComponents(url: flow.redirect, resolvingAgainstBaseURL: false)!
    target.queryItems = items
    return target.url!
}

@Test func sqliteTransactionSurvivesReopen() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try SQLiteProbe.verify(at: url)
    try SQLiteProbe.verify(at: url)
}

@Test(arguments: GoogleSource.allCases)
func oneReadOnlyScopeAndStrictCallback(source: GoogleSource) throws {
    let flow = try OAuthAuthorization(clientID: "synthetic", source: source, port: 12345)
    let browser = flow.browserURL()
    #expect(query(browser, "scope") == source.readOnlyScope)
    #expect(query(browser, "code_challenge_method") == "S256")
    #expect(query(browser, "code_challenge")?.count == 43)
    let state = try #require(query(browser, "state"))
    let goodState = URLQueryItem(name: "state", value: state)
    let code = URLQueryItem(name: "code", value: "synthetic")
    #expect(try flow.code(from: callback(flow, [goodState, code])) == "synthetic")
    #expect(throws: OAuthAuthorization.Failure.invalidState) {
        try flow.code(from: callback(flow, [.init(name: "state", value: "wrong"), code]))
    }
    #expect(throws: OAuthAuthorization.Failure.invalidState) {
        try flow.code(from: callback(flow, [goodState, goodState, code]))
    }
    #expect(throws: OAuthAuthorization.Failure.invalidResponse) {
        try flow.code(from: callback(flow, [goodState, code, code]))
    }
    #expect(throws: OAuthAuthorization.Failure.denied) {
        try flow.code(from: callback(flow, [goodState, .init(name: "error", value: "access_denied")]))
    }
    #expect(throws: OAuthAuthorization.Failure.invalidRedirect) {
        try flow.code(from: URL(string: "http://localhost:12345/oauth/callback?code=synthetic")!)
    }
}

@Test func httpCallbackChecksMethodHostAndPath() {
    #expect(LoopbackOAuth.callbackURL(headers: "GET /oauth/callback?code=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", port: 12345) != nil)
    #expect(LoopbackOAuth.callbackURL(headers: "POST /oauth/callback?code=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", port: 12345) == nil)
    #expect(LoopbackOAuth.callbackURL(headers: "GET /other?code=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", port: 12345) == nil)
    #expect(LoopbackOAuth.callbackURL(headers: "GET /oauth/callback?code=fixture HTTP/1.1\r\nHost: other:12345", port: 12345) == nil)
}

@Test func exchangeRefreshAndReadUseScopedContracts() async throws {
    let flow = try OAuthAuthorization(clientID: "synthetic", source: .tasks, port: 12345)
    let tokens = try await flow.exchange("code+&", desktopSecret: nil) { request in
        #expect(request.httpMethod == "POST")
        #expect(request.url?.host == "oauth2.googleapis.com")
        let form = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(form.contains("code=code%2B%26"))
        let verifier = try #require(form.split(separator: "&").first { $0.hasPrefix("code_verifier=") })
            .dropFirst("code_verifier=".count)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(query(flow.browserURL(), "code_challenge") == challenge)
        return (Data("""
            {"access_token":"access","refresh_token":"refresh","token_type":"Bearer","scope":"https://www.googleapis.com/auth/tasks.readonly"}
            """.utf8), 200)
    }
    let refresh = try #require(tokens.refreshToken)
    let renewed = try await flow.refresh(refresh, desktopSecret: nil) { request in
        let body = try #require(request.httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains("grant_type=refresh_token"))
        return (Data(#"{"access_token":"renewed","token_type":"Bearer"}"#.utf8), 200)
    }
    try await GoogleReadProbe.verify(source: .tasks, accessToken: renewed.accessToken) { request in
        #expect(request.httpMethod == "GET")
        #expect(request.url?.host == "tasks.googleapis.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
        return (Data(), 200)
    }
}

@Test func rejectsBroaderGrantsAndExpiredRefresh() async throws {
    let flow = try OAuthAuthorization(clientID: "synthetic", source: .calendar, port: 12345)
    await #expect(throws: OAuthAuthorization.Failure.unexpectedScope) {
        try await flow.exchange("code", desktopSecret: nil) { _ in
            (Data(#"{"access_token":"a","refresh_token":"r","token_type":"Bearer","scope":"https://www.googleapis.com/auth/calendar"}"#.utf8), 200)
        }
    }
    await #expect(throws: OAuthAuthorization.Failure.rejected(400)) {
        try await flow.refresh("expired", desktopSecret: nil) { _ in (Data(), 400) }
    }
}

@Suite struct AppDataFolderTests {
    @Test func movesTheLegacyFolderOnce() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let legacy = base.appending(path: "JARVIS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: legacy.appending(path: "local.sqlite3"))

        let folder = AppDataFolder.url(in: base)
        #expect(folder.lastPathComponent == "Eave")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "local.sqlite3").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
    }

    @Test func leavesAnExistingFolderAlone() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["JARVIS", "Eave"] {
            try FileManager.default.createDirectory(at: base.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        _ = AppDataFolder.url(in: base)
        #expect(FileManager.default.fileExists(atPath: base.appending(path: "JARVIS").path(percentEncoded: false)))
    }
}

@Test func callbackPageMatchesTheResultAndNeverEchoesTheRequest() throws {
    let base = "http://127.0.0.1:12345/oauth/callback"
    let received = CallbackPage(URL(string: "\(base)?code=secret-code-fixture&state=state-fixture"))
    #expect(received == .received)
    #expect(received.html.contains("You’re all set"))
    #expect(!received.html.contains("secret-code-fixture") && !received.html.contains("state-fixture"))
    #expect(!received.html.contains("<script") && !received.html.contains("http"))
    #expect(CallbackPage(URL(string: "\(base)?error=access_denied&state=s")) == .declined)
    #expect(CallbackPage(URL(string: "\(base)?error=admin_policy_enforced&state=s")) == .problem)
    #expect(CallbackPage(URL(string: "\(base)?state=s")) == .invalid)
    #expect(CallbackPage(nil) == .invalid)
}
