import Foundation
import EaveDomain

// Eave 2.6 · Notch Platform, shelf stream. The shelf's folder on disk: copies in, the JSON index, and removal.
// Synchronous and nonisolated: the app calls these from detached tasks, never the main actor.

/// The shelf folder, `Application Support/Eave/Shelf/`, inside the app container. Items are copies, so the shelf
/// needs no bookmarks or Downloads access (ADR 0017). The whole folder is excluded from backups.
///
/// - `Items/` holds the copies, one per entry, with unique names.
/// - `Index.json` holds order, pins and added dates.
/// - `Work/` stages conversions and copies so a half-written file never appears in `Items/`.
public struct ShelfFiles: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The app's shelf folder. Doesn't touch the disk.
    public static func standard() throws -> ShelfFiles {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return ShelfFiles(root: support.appending(path: "Eave/Shelf", directoryHint: .isDirectory))
    }

    public var items: URL { root.appending(path: "Items", directoryHint: .isDirectory) }
    public var work: URL { root.appending(path: "Work", directoryHint: .isDirectory) }
    public var indexURL: URL { root.appending(path: "Index.json", directoryHint: .notDirectory) }

    public func url(for fileName: String) -> URL { items.appending(path: fileName) }

    /// Creates the folders, excludes the shelf from backups and clears anything a crash left in `Work/`.
    public func prepare() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: items, withIntermediateDirectories: true)
        var rootURL = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try rootURL.setResourceValues(values)
        try? manager.removeItem(at: work)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
    }

    /// The index on disk, matched to the files actually in `Items/`.
    public func loadIndex() -> ShelfIndex {
        ShelfIndex.decode(try? Data(contentsOf: indexURL)).reconciled(with: listing())
    }

    public func save(_ index: ShelfIndex) throws {
        try index.encoded().write(to: indexURL, options: .atomic)
    }

    /// What is in `Items/` now.
    public func listing() -> [ShelfIndex.DiskFile] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .creationDateKey, .totalFileSizeKey, .fileSizeKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: items, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
        return contents.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? false
            return ShelfIndex.DiskFile(name: url.lastPathComponent, isDirectory: isDirectory,
                                       created: values?.creationDate ?? .distantPast,
                                       byteCount: isDirectory ? nil : (values?.totalFileSize ?? values?.fileSize).map(Int64.init))
        }
    }

    /// The size of a file, or of everything inside a folder, in bytes. Stops counting once past `limit`.
    public static func byteCount(of url: URL, limit: Int64 = .max) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileSizeKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        func size(_ values: URLResourceValues) -> Int64 { Int64(values.totalFileSize ?? values.fileSize ?? 0) }
        guard values.isDirectory == true, values.isSymbolicLink != true else { return size(values) }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                        errorHandler: { _, _ in true })
        while let next = enumerator?.nextObject() as? URL {
            if let values = try? next.resourceValues(forKeys: keys), values.isDirectory != true { total += size(values) }
            if total > limit { break }
        }
        return total
    }

    /// Copies `source` into `Items/` as `name`, or the next free variant when that name is taken, and returns the
    /// name used. `FileManager` clones on APFS, so same-volume copies are instant and share storage until edited.
    /// Large copies report the bytes written so far to `progress` about twice a second.
    public func copy(_ source: URL, as name: String, existing: Set<String>,
                     progress: (@Sendable (Int64) -> Void)? = nil) throws -> String {
        let staged = work.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staged) }
        let target = staged.appending(path: ShelfNaming.sanitized(name))
        let sampler = progress.map { report in
            Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    report(Self.byteCount(of: target))
                    try? await Task.sleep(for: .milliseconds(500), tolerance: .milliseconds(100))
                }
            }
        }
        defer { sampler?.cancel() }
        try FileManager.default.copyItem(at: source, to: target)
        try Task.checkCancellation()
        return try adopt(target, as: name, existing: existing)
    }

    /// Writes `data` into `Items/` as `name`, or the next free variant, and returns the name used.
    public func write(_ data: Data, as name: String, existing: Set<String>) throws -> String {
        let staged = work.appending(path: UUID().uuidString + "-" + ShelfNaming.sanitized(name))
        try data.write(to: staged, options: .atomic)
        return try adopt(staged, as: name, existing: existing)
    }

    /// Moves a finished file from `Work/` into `Items/` under a unique name and returns that name.
    public func adopt(_ staged: URL, as name: String, existing: Set<String>) throws -> String {
        var taken = existing.union(listing().map(\.name))
        for _ in 0..<100 {
            let unique = ShelfNaming.unique(name, existing: taken)
            do {
                try FileManager.default.moveItem(at: staged, to: url(for: unique))
                return unique
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                taken.insert(unique)
            }
        }
        try? FileManager.default.removeItem(at: staged)
        throw CocoaError(.fileWriteFileExists)
    }

    /// A fresh path in `Work/` for a conversion to write to before ``adopt(_:as:existing:)``.
    public func scratch(extension ext: String) -> URL {
        work.appending(path: UUID().uuidString + "." + ext)
    }

    public func remove(_ fileName: String) throws {
        let target = url(for: fileName)
        guard FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: target)
    }
}
