import Foundation
import EaveDomain

/// The Canvas read projection: one versioned, atomic file bound to a local connection UUID (ADR 0008).
/// The feed URL is never written here.
public actor CanvasCache {
    private struct Record: Codable {
        let version: Int
        let connection: UUID
        let snapshot: CanvasSnapshot
    }

    /// Version 2 adds course IDs and direct links. A version-1 file is ignored and reseeded (ADR 0010).
    public static let version = 2
    private let directory: URL?

    public init(directory: URL? = nil) {
        self.directory = directory
    }

    /// Returns nil for a missing file, another version, or another connection's projection.
    public func load(connection: UUID) throws -> CanvasSnapshot? {
        let url = try file()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        guard record.version == Self.version, record.connection == connection else { return nil }
        return record.snapshot
    }

    public func save(_ snapshot: CanvasSnapshot, connection: UUID) throws {
        let url = try file()
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(Record(version: Self.version, connection: connection, snapshot: snapshot))
            .write(to: url, options: .atomic)
    }

    public func remove() throws {
        do { try FileManager.default.removeItem(at: try file()) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func file() throws -> URL {
        let folder = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                               appropriateFor: nil, create: true)
            .appending(path: "Eave/CanvasCache", directoryHint: .isDirectory)
        return folder.appending(path: "feed.json")
    }
}
