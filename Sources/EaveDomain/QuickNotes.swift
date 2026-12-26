import Foundation

// Quick notes for the notch's Notes module (ADR 0018). Plain text the person typed, kept locally.

public struct QuickNote: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var created: Date
    public var modified: Date
    public var pinned: Bool

    public init(id: UUID = UUID(), text: String = "", created: Date, modified: Date? = nil, pinned: Bool = false) {
        self.id = id
        self.text = text
        self.created = created
        self.modified = modified ?? created
        self.pinned = pinned
    }

    /// The first non-blank line, or "New Note".
    public var title: String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return line.map { String($0.prefix(120)) } ?? "New Note"
    }

    /// Everything after the title line, trimmed, for a task's notes.
    public var body: String? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        let rest = lines[(first + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    public var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The saved notes file.
public struct QuickNoteArchive: Codable, Equatable, Sendable {
    public static let version = 1
    public var version: Int
    public var notes: [QuickNote]

    public init(notes: [QuickNote]) {
        version = Self.version
        self.notes = notes
    }
}

/// Notes in display order: pinned first, then the most recently edited.
public struct QuickNoteList: Equatable, Sendable {
    public static let maximumLength = 20_000
    public private(set) var notes: [QuickNote]

    public init(notes: [QuickNote] = []) {
        self.notes = notes
        sort()
    }

    public subscript(id: UUID) -> QuickNote? { notes.first { $0.id == id } }

    /// Adds an empty note and returns it. An existing blank note is reused instead of adding another.
    public mutating func add(now: Date) -> QuickNote {
        if let index = notes.firstIndex(where: \.isBlank) {
            notes[index].modified = now
            let blank = notes[index]
            sort()
            return blank
        }
        let note = QuickNote(created: now)
        notes.append(note)
        sort()
        return note
    }

    /// Replaces a note's text, capped at ``maximumLength``. Unchanged text keeps its modified date and position.
    public mutating func update(_ id: UUID, text: String, now: Date) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let capped = String(text.prefix(Self.maximumLength))
        guard notes[index].text != capped else { return }
        notes[index].text = capped
        notes[index].modified = now
        sort()
    }

    public mutating func setPinned(_ pinned: Bool, for id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].pinned = pinned
        sort()
    }

    public mutating func remove(_ id: UUID) {
        notes.removeAll { $0.id == id }
    }

    /// Drops blank notes other than `keeping`, such as one left empty when the editor closes.
    public mutating func removeBlank(keeping: UUID? = nil) {
        notes.removeAll { $0.isBlank && $0.id != keeping }
    }

    /// Pinned notes, in display order.
    public var pinned: [QuickNote] { notes.filter(\.pinned) }
    /// Everything else, most recently edited first.
    public var unpinned: [QuickNote] { notes.filter { !$0.pinned } }

    /// Notes whose text contains every word of `query`, ignoring case and diacritics, in display order (pinned first).
    /// A blank query matches every note. Blank notes never match a non-blank query.
    public func search(_ query: String) -> [QuickNote] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return notes }
        return notes.filter { note in
            !note.isBlank && words.allSatisfy { note.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    private mutating func sort() {
        notes.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
