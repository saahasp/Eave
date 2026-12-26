import CryptoKit
import Foundation
import EaveDomain
import Security

public struct OAuthAuthorization: Sendable {
    public enum Failure: Error, Equatable {
        case invalidRedirect, invalidState, invalidResponse, denied, unavailable, timeout
        case rejected(Int), unexpectedScope
        /// Google redirected back with an OAuth error other than `access_denied`, such as `admin_policy_enforced`,
        /// `org_internal` or `unauthorized_client`. The associated value is Google's error code, never user data.
        case blocked(String)
    }

    public let clientID: String
    private let state: String
    private let verifier: String
    public let redirect: URL
    private let scopes: [String]

    public init(clientID: String, source: GoogleSource, port: UInt16) throws {
        try self.init(clientID: clientID, scopes: [source.readOnlyScope], port: port)
    }

    public init(clientID: String, scopes: [String], port: UInt16) throws {
        self.clientID = clientID
        self.redirect = URL(string: "http://127.0.0.1:\(port)/oauth/callback")!
        self.scopes = scopes
        self.state = try Self.randomToken()
        self.verifier = try Self.randomToken()
    }

    public func browserURL() -> URL {
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect.absoluteString),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scopes.joined(separator: " ")),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        return components.url!
    }

    public func code(from callback: URL) throws -> String {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.scheme == "http", components.host == "127.0.0.1",
              components.port == redirect.port,
              components.percentEncodedPath == "/oauth/callback",
              components.user == nil, components.password == nil, components.fragment == nil else {
            throw Failure.invalidRedirect
        }
        let fields = Dictionary(grouping: components.queryItems ?? [], by: \.name)
        guard let states = fields["state"], states.count == 1, states[0].value == state else {
            throw Failure.invalidState
        }
        if let errors = fields["error"] {
            guard errors.count == 1, fields["code"] == nil else { throw Failure.invalidResponse }
            let value = errors[0].value ?? ""
            if value == "access_denied" || value.isEmpty { throw Failure.denied }
            let safe = value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz_").contains($0) }
            throw Failure.blocked(safe && value.count <= 64 ? value : "unknown")
        }
        guard let codes = fields["code"], codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw Failure.invalidResponse
        }
        return code
    }

    public struct Tokens: Decodable, Sendable {
        public let accessToken: String
        public let refreshToken: String?
        public let expiresIn: TimeInterval?
        let scope: String?
        let tokenType: String

        /// The scopes Google says this token carries, with the `email` alias expanded. Empty when Google omits them.
        public var grantedScopes: Set<String> { OAuthAuthorization.canonicalScopes(scope ?? "") }
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    public func exchange(_ code: String, desktopSecret: String?, using send: Transport) async throws -> Tokens {
        let tokens = try await tokenRequest([
            "code": code, "grant_type": "authorization_code", "code_verifier": verifier,
            "redirect_uri": redirect.absoluteString,
        ], desktopSecret: desktopSecret, using: send)
        guard let refresh = tokens.refreshToken, !refresh.isEmpty,
              Self.canonicalScopes(tokens.scope ?? "") == Set(scopes) else {
            throw Failure.unexpectedScope
        }
        return tokens
    }

    /// Exchanges a code from a combined consent, where Google's granular consent lets the person untick some of the
    /// requested scopes. Accepts any non-empty subset of the requested scopes and returns what was granted, but
    /// never a scope that wasn't requested. A refresh token is required.
    public func exchangeGranted(
        _ code: String, desktopSecret: String?, using send: Transport
    ) async throws -> (tokens: Tokens, granted: Set<String>) {
        let tokens = try await tokenRequest([
            "code": code, "grant_type": "authorization_code", "code_verifier": verifier,
            "redirect_uri": redirect.absoluteString,
        ], desktopSecret: desktopSecret, using: send)
        let granted = tokens.grantedScopes
        guard let refresh = tokens.refreshToken, !refresh.isEmpty, !granted.isEmpty,
              granted.isSubset(of: Set(scopes)) else {
            throw Failure.unexpectedScope
        }
        return (tokens, granted)
    }

    public func refresh(_ token: String, desktopSecret: String?, using send: Transport) async throws -> Tokens {
        let tokens = try await tokenRequest([
            "refresh_token": token, "grant_type": "refresh_token",
        ], desktopSecret: desktopSecret, using: send)
        if let returnedScope = tokens.scope,
           Self.canonicalScopes(returnedScope) != Set(scopes) {
            throw Failure.unexpectedScope
        }
        return tokens
    }

    private func tokenRequest(
        _ parameters: [String: String], desktopSecret: String?, using send: Transport
    ) async throws -> Tokens {
        var fields = parameters
        fields["client_id"] = clientID
        fields["client_secret"] = desktopSecret
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = fields.sorted(by: { $0.key < $1.key }).map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe)!)"
        }.joined(separator: "&")
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.utf8)
        let (data, code) = try await send(request)
        guard code == 200 else { throw Failure.rejected(code) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let tokens = try decoder.decode(Tokens.self, from: data)
        guard tokens.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame, !tokens.accessToken.isEmpty else {
            throw Failure.invalidResponse
        }
        return tokens
    }

    static func canonicalScopes(_ value: String) -> Set<String> {
        Set(value.split(separator: " ").map { scope in
            scope == "email" ? "https://www.googleapis.com/auth/userinfo.email" : String(scope)
        })
    }

    private static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
