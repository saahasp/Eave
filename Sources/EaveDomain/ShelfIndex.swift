import Foundation

// Eave 2.6 · Notch Platform, shelf stream. The pure rules behind the notch file shelf: its index, retention,
// file naming and size limit. File operations live in EavePlatform/ShelfFiles.swift.

/// What kind of thing a shelf item holds. Decides its symbol and which actions apply.
public enum ShelfItemKind: String, Codable, Sendable, CaseIterable {
    case file
    case folder
    case image
    /// Dropped text, saved as a .txt file.
    case text
    /// A dropped web address, saved as a .webloc file.
    case link

    /// The kind for a stored file name, when the index doesn't say.
    public static func inferred(fileName: String, isDirectory: Bool) -> Self {
        if isDirectory { return .folder }
        switch (fileName as NSString).pathExtension.lowercased() {
        case "webloc": return .link
        case "txt": return .text
        case let ext where ShelfNaming.imageExtensions.contains(ext): return .image
        default: return .file
        }
    }
}

/// One item on the shelf. `fileName` is the copy's name inside the shelf's items folder and is unique there.
public struct ShelfEntry: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var fileName: String
    public var kind: ShelfItemKind
    public var added: Date
    public var pinned: Bool
    /// The copy's size in bytes when it was added, for display. Nil when unknown.
    public var byteCount: Int64?
    /// Set when the item left the shelf by being dragged out. It's hidden at once, but its file stays for
    /// ``ShelfCleanup/dragOutGrace`` because the app it went to (such as a browser upload field) may read it later.
    public var removedAt: Date?

    public init(id: UUID = UUID(), fileName: String, kind: ShelfItemKind, added: Date, pinned: Bool = false,
                byteCount: Int64? = nil, removedAt: Date? = nil) {
        self.id = id
        self.fileName = fileName
        self.kind = kind
        self.added = added
        self.pinned = pinned
        self.byteCount = byteCount
        self.removedAt = removedAt
    }

    private enum CodingKeys: String, CodingKey { case id, fileName, kind, added, pinned, byteCount, removedAt }

    /// Missing optional fields take defaults, so older or hand-edited indexes still load.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileName = try container.decode(String.self, forKey: .fileName)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = (try? container.decodeIfPresent(ShelfItemKind.self, forKey: .kind))
            ?? ShelfItemKind.inferred(fileName: fileName, isDirectory: false)
        added = try container.decodeIfPresent(Date.self, forKey: .added) ?? .distantPast
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        byteCount = try container.decodeIfPresent(Int64.self, forKey: .byteCount)
        removedAt = try container.decodeIfPresent(Date.self, forKey: .removedAt)
    }

    /// Shown on the shelf: not dragged out and awaiting deletion.
    public var isVisible: Bool { removedAt == nil }

    /// The name shown under the thumbnail: the file name without the .txt or .webloc that Eave added.
    public var displayName: String {
        switch kind {
        case .text, .link: (fileName as NSString).deletingPathExtension
        default: fileName
        }
    }
}

/// The shelf's small JSON index: item order (most recent first), pins and added dates.
public struct ShelfIndex: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var items: [ShelfEntry]

    public init(items: [ShelfEntry] = []) {
        version = Self.currentVersion
        self.items = items
    }

    /// Loads an index. Accepts the current format and the bare array of entries written by pre-release builds.
    /// Returns an empty index for unreadable data, so a damaged index never blocks the shelf; ``reconciled(with:)``
    /// then adopts the files that are still on disk.
    public static func decode(_ data: Data?) -> ShelfIndex {
        guard let data, !data.isEmpty else { return ShelfIndex() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if var index = try? decoder.decode(ShelfIndex.self, from: data) {
            index.version = currentVersion
            return index
        }
        if let legacy = try? decoder.decode([ShelfEntry].self, from: data) { return ShelfIndex(items: legacy) }
        return ShelfIndex()
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// A file found in the shelf's items folder.
    public struct DiskFile: Sendable, Equatable {
        public var name: String
        public var isDirectory: Bool
        public var created: Date
        public var byteCount: Int64?

        public init(name: String, isDirectory: Bool, created: Date, byteCount: Int64? = nil) {
            self.name = name
            self.isDirectory = isDirectory
            self.created = created
            self.byteCount = byteCount
        }
    }

    /// The index matched to what is actually on disk: entries whose file is gone are dropped, duplicate entries for
    /// one file are merged, and files the index doesn't know (a crash between copy and save) are adopted, newest
    /// first, ahead of the rest. Names compare case-insensitively, like the default APFS volume. Adopted files count
    /// as added `now`: a copy keeps its source's creation date, so dating them by it would let the next cleanup delete
    /// every recovered item older than the retention period.
    public func reconciled(with files: [DiskFile], now: Date = .now) -> ShelfIndex {
        let onDisk = Dictionary(files.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var kept: [ShelfEntry] = []
        for entry in items {
            let key = entry.fileName.lowercased()
            guard let file = onDisk[key], seen.insert(key).inserted else { continue }
            var entry = entry
            entry.fileName = file.name
            if file.isDirectory { entry.kind = .folder }
            if entry.byteCount == nil { entry.byteCount = file.byteCount }
            kept.append(entry)
        }
        let adopted = files
            .filter { !seen.contains($0.name.lowercased()) && !$0.name.hasPrefix(".") }
            .sorted { $0.created > $1.created }
            .map { ShelfEntry(fileName: $0.name, kind: .inferred(fileName: $0.name, isDirectory: $0.isDirectory),
                              added: now, byteCount: $0.byteCount) }
        return ShelfIndex(items: adopted + kept)
    }
}

/// How long unpinned items stay on the shelf.
public enum ShelfRetention: String, CaseIterable, Sendable, Identifiable {
    case oneDay
    case threeDays
    case oneWeek
    case never

    public static let standard = Self.threeDays
    public var id: Self { self }

    public var title: String {
        switch self {
        case .oneDay: "1 day"
        case .threeDays: "3 days"
        case .oneWeek: "1 week"
        case .never: "Never"
        }
    }

    /// Nil keeps items until they're removed.
    public var interval: TimeInterval? {
        switch self {
        case .oneDay: 86_400
        case .threeDays: 3 * 86_400
        case .oneWeek: 7 * 86_400
        case .never: nil
        }
    }
}

public enum ShelfCleanup {
    /// How often cleanup runs while the notch runs, in addition to once at start.
    public static let interval: TimeInterval = 86_400
    /// How long a dragged-out item's file outlives it, so the app it was dropped on can still read it.
    public static let dragOutGrace: TimeInterval = 3_600

    /// The entries whose files should be deleted at `now`: unpinned entries on the shelf longer than `retention`, and
    /// dragged-out entries past their grace period. Pinned entries on the shelf never expire.
    public static func expired(_ entries: [ShelfEntry], retention: ShelfRetention, now: Date) -> [ShelfEntry] {
        entries.filter { entry in
            if let removed = entry.removedAt { return now.timeIntervalSince(removed) >= dragOutGrace }
            guard !entry.pinned, let interval = retention.interval else { return false }
            return now.timeIntervalSince(entry.added) >= interval
        }
    }

    /// When the next dragged-out file is due for deletion, if any, so cleanup can run then instead of polling.
    public static func nextGraceDeadline(_ entries: [ShelfEntry]) -> Date? {
        entries.compactMap { $0.removedAt?.addingTimeInterval(dragOutGrace) }.min()
    }
}

/// The largest single item the shelf accepts.
public enum ShelfLimit {
    /// 4 GB, in bytes.
    public static let maximumBytes: Int64 = 4 * 1_024 * 1_024 * 1_024
    /// Copies at least this large show progress.
    public static let progressThreshold: Int64 = 64 * 1_024 * 1_024

    public enum Decision: Equatable, Sendable {
        case accept
        case tooLarge(String)
    }

    public static func check(name: String, byteCount: Int64) -> Decision {
        guard byteCount > maximumBytes else { return .accept }
        let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        let limit = ByteCountFormatter.string(fromByteCount: maximumBytes, countStyle: .file)
        return .tooLarge("“\(name)” is \(size). Shelf holds items up to \(limit).")
    }
}

public enum ShelfNaming {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tiff", "tif",
                                                      "bmp", "webp"]
    /// APFS allows 255 UTF-8 bytes per name component.
    static let maximumNameBytes = 255

    /// A name safe for one path component: no slashes or colons, no leading dot (which would hide it), not empty and
    /// at most 255 bytes, keeping the extension when it has to shorten.
    public static func sanitized(_ name: String, fallback: String = "Item") -> String {
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        clean = String(clean.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = fallback }
        guard clean.utf8.count > maximumNameBytes else { return clean }
        let (base, ext) = split(clean)
        let room = maximumNameBytes - ext.utf8.count
        var shortened = ""
        for character in base where shortened.utf8.count + character.utf8.count <= room { shortened.append(character) }
        return shortened + ext
    }

    /// `desired`, or the first of "Name 2.ext", "Name 3.ext" and so on that isn't in `existing`. Comparison is
    /// case-insensitive, like the default APFS volume.
    public static func unique(_ desired: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let name = sanitized(desired)
        guard taken.contains(name.lowercased()) else { return name }
        var (base, ext) = split(name)
        // "Report 2.pdf" dropped again continues the count rather than becoming "Report 2 2.pdf".
        if let space = base.lastIndex(of: " "), let number = Int(base[base.index(after: space)...]), number > 1 {
            base = String(base[..<space])
        }
        var counter = 2
        while true {
            let candidate = sanitized("\(base) \(counter)\(ext)")
            if !taken.contains(candidate.lowercased()) { return candidate }
            counter += 1
        }
    }

    /// The base name and its extension including the dot, such as ("archive.tar", ".gz"). A name without one returns
    /// an empty extension.
    static func split(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
            return (name, "")
        }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// `name` with its extension replaced, for conversions: "Photo.heic" as "jpg" is "Photo.jpg".
    public static func replacingExtension(of name: String, with ext: String) -> String {
        split(name).0 + "." + ext
    }

    /// A file name for dropped text: its first line, shortened to 40 characters, as a .txt file.
    public static func textFileName(for text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var title = firstLine.trimmingCharacters(in: .whitespaces)
        if title.count > 40 { title = String(title.prefix(40)).trimmingCharacters(in: .whitespaces) + "…" }
        return sanitized(title, fallback: "Text") + ".txt"
    }

    /// A file name for a dropped web address: its title when known, otherwise its host, as a .webloc file.
    public static func linkFileName(for url: URL, title: String? = nil) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed.isEmpty ? (url.host(percentEncoded: false) ?? url.absoluteString) : String(trimmed.prefix(60))
        return sanitized(name, fallback: "Link") + ".webloc"
    }

    /// The contents of a .webloc file for `url`, the property list Finder writes.
    public static func weblocData(for url: URL) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
    }
}
