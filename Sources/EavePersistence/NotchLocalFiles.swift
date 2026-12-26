import Foundation
import EaveDomain
import Synchronization

// Local files for the notch's clipboard history and quick notes (ADR 0018). Contents are never logged.

/// One JSON file in Application Support/Eave/<folder>, written atomically. Saves carry a generation so a slower,
/// older save started on another task never overwrites a newer one.
public final class LocalJSONFile<Value: Codable & Sendable>: Sendable {
    public let directory: URL?
    public let folder: String
    public let name: String
    /// Marks the folder excluded from backups (clipboard history).
    public let excludedFromBackup: Bool
    private let written = Mutex<Int>(-1)

    public init(directory: URL? = nil, folder: String, name: String, excludedFromBackup: Bool) {
        self.directory = directory
        self.folder = folder
        self.name = name
        self.excludedFromBackup = excludedFromBackup
    }

    /// The folder, created with 0700 permissions.
    public func folderURL() throws -> URL {
        let base = try directory ?? AppDataFolder.url(in: FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
        var url = base.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if excludedFromBackup {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        return url
    }

    public func fileURL() throws -> URL { try folderURL().appending(path: name) }

    /// Nil when the file doesn't exist.
    public func load() throws -> Value? {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    }

    /// Renames an unreadable file to `<name>.unreadable-<date>` beside it, so a later save can't overwrite what may
    /// still be recoverable. Returns the new location, or nil when there was no file.
    @discardableResult
    public func setAside(now: Date = .now) throws -> URL? {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = Int(now.timeIntervalSince1970)
        var target = url.deletingLastPathComponent().appending(path: "\(name).unreadable-\(stamp)")
        var suffix = 1
        while FileManager.default.fileExists(atPath: target.path) {
            suffix += 1
            target = url.deletingLastPathComponent().appending(path: "\(name).unreadable-\(stamp)-\(suffix)")
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    /// Writes `value` unless a save with a later generation has already been written.
    public func save(_ value: Value, generation: Int) throws {
        try written.withLock { last in
            guard generation > last else { return }
            let data = try JSONEncoder().encode(value)
            try data.write(to: try fileURL(), options: [.atomic])
            last = generation
        }
    }

    public func remove() throws {
        try written.withLock { _ in
            do { try FileManager.default.removeItem(at: try fileURL()) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
    }
}

/// Clipboard images and thumbnails, named by entry ID, beside the history file.
public struct ClipboardImageFiles: Sendable {
    public let history: LocalJSONFile<ClipboardArchive>

    public init(history: LocalJSONFile<ClipboardArchive>) { self.history = history }

    public enum Kind: String, Sendable { case image, thumbnail }

    public func url(for id: UUID, kind: Kind) throws -> URL {
        let folder = try history.folderURL().appending(path: "images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder.appending(path: "\(id.uuidString)-\(kind.rawValue).png")
    }

    public func write(_ data: Data, for id: UUID, kind: Kind) throws {
        try data.write(to: url(for: id, kind: kind), options: [.atomic])
    }

    public func read(_ id: UUID, kind: Kind) -> Data? {
        guard let url = try? url(for: id, kind: kind) else { return nil }
        return try? Data(contentsOf: url)
    }

    public func remove(_ ids: [UUID]) {
        for id in ids {
            for kind in [Kind.image, .thumbnail] {
                if let url = try? url(for: id, kind: kind) { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    /// Removes image files whose entry no longer exists, such as after a crash between saving and pruning.
    public func removeOrphans(keeping ids: Set<UUID>) {
        guard let folder = try? history.folderURL().appending(path: "images", directoryHint: .isDirectory),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names {
            let id = UUID(uuidString: String(name.prefix(36)))
            if id.map({ !ids.contains($0) }) ?? true {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    public func removeAll() {
        guard let folder = try? history.folderURL().appending(path: "images", directoryHint: .isDirectory) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

extension LocalJSONFile where Value == ClipboardArchive {
    /// Application Support/Eave/Clipboard/history.json, excluded from backups.
    public static func clipboardHistory(directory: URL? = nil) -> LocalJSONFile<ClipboardArchive> {
        LocalJSONFile(directory: directory, folder: "Clipboard", name: "history.json", excludedFromBackup: true)
    }
}

extension LocalJSONFile where Value == QuickNoteArchive {
    /// Application Support/Eave/Notes/notes.json, backed up like other documents.
    public static func quickNotes(directory: URL? = nil) -> LocalJSONFile<QuickNoteArchive> {
        LocalJSONFile(directory: directory, folder: "Notes", name: "notes.json", excludedFromBackup: false)
    }
}
