import Foundation
import EaveDomain

public actor GoogleCache {
    private struct Record: Codable {
        let version: Int
        let connection: UUID
        let snapshot: GoogleSnapshot
    }

    private let directory: URL?

    private let namespace: UUID?

    public init(directory: URL? = nil, namespace: UUID? = nil) {
        self.directory = directory
        self.namespace = namespace
    }

    public func load(_ source: GoogleSource, connection: UUID) throws -> GoogleSnapshot? {
        let url = try file(for: source)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        guard record.version == 1, record.connection == connection else { return nil }
        return record.snapshot
    }

    public func save(_ snapshot: GoogleSnapshot, for source: GoogleSource, connection: UUID) throws {
        let url = try file(for: source)
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(Record(version: 1, connection: connection, snapshot: snapshot))
            .write(to: url, options: .atomic)
    }

    public func remove(_ source: GoogleSource) throws {
        let url = try file(for: source)
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func file(for source: GoogleSource) throws -> URL {
        let folder: URL
        if let directory {
            folder = directory
        } else {
            folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
                .appending(path: "Eave/GoogleCache", directoryHint: .isDirectory)
        }
        let scoped = namespace.map { folder.appending(path: $0.uuidString, directoryHint: .isDirectory) } ?? folder
        return scoped.appending(path: "\(source.rawValue).json")
    }
}
