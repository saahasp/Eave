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
    }

    public struct Grant: Codable, Sendable {
        public let connection: UUID
        public let client: DesktopClient
        public var refreshToken: String
        public var subject: String?
        public var email: String?

        public init(connection: UUID = UUID(), client: DesktopClient, refreshToken: String,
                    subject: String? = nil, email: String? = nil) {
            self.connection = connection
            self.client = client
            self.refreshToken = refreshToken
            self.subject = subject
            self.email = email
        }
    }

    public struct WriteGrant: Codable, Sendable {
        public let subject: String
        public let email: String
        public var selection: GoogleWriteSelection?
        public let client: DesktopClient
        public var refreshToken: String

        public init(subject: String, email: String, client: DesktopClient, refreshToken: String,
                    selection: GoogleWriteSelection? = nil) {
            self.selection = selection
            self.subject = subject
            self.email = email
            self.client = client
            self.refreshToken = refreshToken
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

    public func client() throws -> DesktopClient? {
        try keychain.get(account: account("desktop-client")).map { try JSONDecoder().decode(DesktopClient.self, from: $0) }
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
