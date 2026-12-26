import Foundation
import EaveDomain

/// Keeps the Canvas feed URL, a bearer secret, in Keychain only (ADR 0008).
public struct CanvasCredentials: Sendable {
    public struct Connection: Sendable {
        public let id: UUID
        public let feed: CanvasFeedURL
    }

    private struct Record: Codable {
        let id: UUID
        let url: String
    }

    private let keychain: KeychainStore
    private static let account = "feed"

    public init(service: String = AppIdentity.scoped("canvas")) {
        keychain = KeychainStore(service: service)
    }

    public func load() throws -> Connection? {
        guard let data = try keychain.get(account: Self.account) else { return nil }
        guard let record = try? JSONDecoder().decode(Record.self, from: data),
              let feed = try? CanvasFeedURL(record.url) else { return nil }
        return Connection(id: record.id, feed: feed)
    }

    /// Store a new connection with a fresh local UUID, replacing any previous one.
    public func save(_ feed: CanvasFeedURL, id: UUID = UUID()) throws -> Connection {
        try keychain.set(JSONEncoder().encode(Record(id: id, url: feed.keychainValue)), account: Self.account)
        return Connection(id: id, feed: feed)
    }

    public func remove() throws {
        try keychain.remove(account: Self.account)
    }
}
