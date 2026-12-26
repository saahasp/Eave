import Foundation
import EaveDomain

public actor GoogleCredentials {
    public struct DesktopClient: Codable, Sendable {
        public let id: String
        public let secret: String

        init(id: String, secret: String) {
            self.id = id
            self.secret = secret
        }

        /// A client whose ID ends in `.apps.googleusercontent.com` and whose secret is present, after trimming.
        /// Returns nil for anything else, including unexpanded build settings such as `$(EAVE_GOOGLE_CLIENT_ID)` and
        /// the `YOUR_…` placeholders in `config/GoogleClient.local.xcconfig.example`.
        public static func validated(id: String, secret: String) -> DesktopClient? {
            let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = ".apps.googleusercontent.com"
            let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
            let secretCharacters = idCharacters
            guard id.hasSuffix(suffix), id.count > suffix.count, id.count <= 256,
                  !id.hasPrefix("YOUR_"), !secret.hasPrefix("YOUR_"),
                  id.unicodeScalars.allSatisfy(idCharacters.contains),
                  !secret.isEmpty, secret.count <= 256,
                  secret.unicodeScalars.allSatisfy(secretCharacters.contains) else { return nil }
            return DesktopClient(id: id, secret: secret)
        }
    }

    public struct Grant: Codable, Sendable {
        public let connection: UUID
        public let client: DesktopClient
        public var refreshToken: String
        public var subject: String?
        public var email: String?
        /// The scopes this refresh token carries, when they differ from the source's own read scopes. Set for
        /// grants made by one combined Tasks and Calendar consent (ADR 0028). Grants saved before 2.7 have no
        /// value and keep using the per-source scopes they were granted.
        public var scopes: [String]?

        public init(connection: UUID = UUID(), client: DesktopClient, refreshToken: String,
                    subject: String? = nil, email: String? = nil, scopes: [String]? = nil) {
            self.connection = connection
            self.client = client
            self.refreshToken = refreshToken
            self.subject = subject
            self.email = email
            self.scopes = scopes
        }

        /// The scopes to expect when refreshing this grant: the stored combined scopes, else `defaults`.
        public func scopes(defaultingTo defaults: [String]) -> [String] {
            guard let scopes, !scopes.isEmpty else { return defaults }
            return scopes
        }
    }

    public struct WriteGrant: Codable, Sendable {
        public let subject: String
        public let email: String
        public var selection: GoogleWriteSelection?
        public let client: DesktopClient
        public var refreshToken: String
        /// The scopes the token carries when it came from the one-click sign-in, which also reads (ADR 0031).
        /// Nil for a grant from the separate edit consent, which carries exactly `GoogleSource.testWriteScopes`.
        public var scopes: [String]?

        public init(subject: String, email: String, client: DesktopClient, refreshToken: String,
                    selection: GoogleWriteSelection? = nil, scopes: [String]? = nil) {
            self.selection = selection
            self.subject = subject
            self.email = email
            self.client = client
            self.refreshToken = refreshToken
            self.scopes = scopes
        }

        /// The scopes a refresh must return.
        public var refreshScopes: [String] {
            guard let scopes, !scopes.isEmpty else { return GoogleSource.testWriteScopes }
            return scopes
        }
    }

    public func writeGrant() throws -> WriteGrant? {
        try keychain.get(account: "test-write").map { try JSONDecoder().decode(WriteGrant.self, from: $0) }
    }

    public func saveWriteGrant(_ grant: WriteGrant) throws {
        try keychain.set(JSONEncoder().encode(grant), account: "test-write")
    }

    public func disconnectWrites() throws {
        try keychain.remove(account: "test-write")
    }

    public enum Failure: Error { case invalidClient }

    private struct Download: Decodable {
        struct Installed: Decodable {
            let client_id: String
            let client_secret: String
        }
        let installed: Installed
    }

    private let keychain = KeychainStore(service: AppIdentity.scoped("google.read.v1"))

    private let namespace: UUID?
    public init(namespace: UUID? = nil) { self.namespace = namespace }

    private func account(_ key: String) -> String {
        namespace.map { "calendar-account.\($0.uuidString).\(key)" } ?? key
    }

    public func importClient(from file: URL) throws {
        let granted = file.startAccessingSecurityScopedResource()
        defer { if granted { file.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let maximum = 65_536
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum,
              let installed = try? JSONDecoder().decode(Download.self, from: data).installed,
              installed.client_id.hasSuffix(".apps.googleusercontent.com"), !installed.client_secret.isEmpty else {
            throw Failure.invalidClient
        }
        let client = DesktopClient(id: installed.client_id, secret: installed.client_secret)
        try keychain.set(JSONEncoder().encode(client), account: account("desktop-client"))
    }

    /// The Desktop client the person imported, if any. See ``activeClient(bundled:)`` for the one to sign in with.
    public func client() throws -> DesktopClient? {
        try keychain.get(account: account("desktop-client")).map { try JSONDecoder().decode(DesktopClient.self, from: $0) }
    }

    /// Forgets the imported client, so new consents use the bundled client again. Existing grants keep their own
    /// client and keep working.
    public func removeImportedClient() throws {
        try keychain.remove(account: account("desktop-client"))
    }

    /// The client new consents use: the bundled client, else an imported one (ADR 0031).
    public func activeClient(bundled: DesktopClient?) throws -> GoogleClientChoice? {
        GoogleClientChoice.resolve(imported: try client(), bundled: bundled)
    }

    /// Saves a refresh token Google rotated during a refresh into every source grant that still holds `old`,
    /// so Tasks and Calendar grants made by one consent stay in step.
    public func rotateRefreshToken(from old: String, to new: String) throws {
        var grants: [GoogleSource: Grant] = [:]
        for source in GoogleSource.allCases { grants[source] = try grant(for: source) }
        for (source, grant) in GoogleCombinedConsent.rotating(grants, from: old, to: new) {
            try save(grant, for: source)
        }
        // The one-click edit grant shares the same token (ADR 0031). Only the main account has one.
        if namespace == nil, !new.isEmpty, old != new, var edit = try writeGrant(), edit.refreshToken == old {
            edit.refreshToken = new
            try saveWriteGrant(edit)
        }
    }

    public func grant(for source: GoogleSource) throws -> Grant? {
        try keychain.get(account: account(source.rawValue)).map { try JSONDecoder().decode(Grant.self, from: $0) }
    }

    public func save(_ grant: Grant, for source: GoogleSource) throws {
        try keychain.set(JSONEncoder().encode(grant), account: account(source.rawValue))
    }

    public func disconnect(_ source: GoogleSource) throws {
        try keychain.remove(account: account(source.rawValue))
    }
}
