import AppKit
import EaveDomain
import EavePersistence
import Observation
import SwiftUI

// Owner: clipboard and notes stream (Eave 2.6 · Notch Platform). The Notes module and its store. Its settings share
// NotchClipboardSettings in ClipboardHistory.swift. Notes are plain text in Application Support (ADR 0018), never logged.
// Pinned notes stay at the top; the search field (⌘F) filters by every word, ignoring case and accents.

extension NotchModuleLayout {
    // 230 rather than 200: the search field above the list keeps about three rows in view.
    static let notes = NotchModuleLayout(naturalSize: CGSize(width: 460, height: 230))
}

struct NotchNotesModule: View {
    let controller: NotchController
    let nowPlaying: Bool
    @State private var selection: UUID?
    @State private var notice: String?
    @State private var noticeToken = 0
    @State private var query = ""
    @FocusState private var editing: Bool
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notes: NotchNotes { controller.notes }
    private var selected: QuickNote? { selection.flatMap { notes.list[$0] } ?? notes.list.notes.first }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        HStack(alignment: .top, spacing: JSpace.m) {
            sidebar.frame(width: 168)
            editor.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            Button("New Note", action: newNote)
                .keyboardShortcut("n", modifiers: .command)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            // ⌘F searches.
            Button("Search Notes") { controller.focusInput(); searching = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onAppear { notes.loadIfNeeded() }
        .onDisappear { finishEditing() }
        .onChange(of: editing) { _, now in
            if !now { notes.saveSoon() }
        }
        .onChange(of: editing || searching) { _, typing in
            // Finishing a note or a search hands the keyboard back to the app that was active (ADR 0017). Moving
            // between the two passes through neither, so wait a beat.
            guard !typing else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                if !editing, !searching { controller.releaseInput() }
            }
        }
        .onChange(of: query) { _, _ in
            // Show the best match while searching, unless the open note still matches.
            let results = notes.list.search(query)
            if let selection, results.contains(where: { $0.id == selection }) { return }
            if let first = results.first { select(first) }
        }
    }

    // MARK: List

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            NotchModuleHeader(title: "Notes") {
                Button(action: newNote) { Image(systemName: "square.and.pencil") }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                    .accessibilityLabel("New note")
                    .help("New note (⌘N)")
            }
            searchField
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if isSearching {
                        ForEach(notes.list.search(query)) { note in noteRow(note) }
                    } else {
                        let pinned = notes.list.pinned
                        if !pinned.isEmpty {
                            sectionLabel("Pinned", count: pinned.count)
                            ForEach(pinned) { note in noteRow(note) }
                            if !notes.list.unpinned.isEmpty { sectionLabel("Notes", count: nil) }
                        }
                        ForEach(notes.list.unpinned) { note in noteRow(note) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if isSearching, notes.list.search(query).isEmpty {
                    Text("No notes match “\(query)”.").font(JFont.caption).foregroundStyle(.notchSecondary)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(isSearching ? "Matching notes" : "Notes")
        }
    }

    private var searchField: some View {
        HStack(spacing: JSpace.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.notchSecondary).accessibilityHidden(true)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onChange(of: searching) { _, now in if now { controller.focusInput() } }
                .onSubmit { if let first = notes.list.search(query).first { select(first) } }
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
                .accessibilityLabel("Search notes")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.notchTertiary)
                    .accessibilityLabel("Clear search")
            }
        }
        .font(JFont.caption)
        .padding(.horizontal, JSpace.s).padding(.vertical, 3)
        .background(.notchField, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func sectionLabel(_ title: String, count: Int?) -> some View {
        HStack(spacing: JSpace.xs) {
            Text(title)
            if let count { Text(count, format: .number).monospacedDigit() }
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.notchTertiary)
        .textCase(.uppercase)
        .padding(.leading, JSpace.xs).padding(.top, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func noteRow(_ note: QuickNote) -> some View {
        let isSelected = selected?.id == note.id
        return Button { select(note) } label: {
            HStack(spacing: JSpace.xs) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(note.title).font(NotchStyle.rowTitle).lineLimit(1)
                        .foregroundStyle(note.isBlank ? AnyShapeStyle(NotchTone.notchSecondary)
                                                      : AnyShapeStyle(NotchTone.notchPrimary))
                    Text(note.modified.formatted(.relative(presentation: .named)))
                        .font(.system(size: 10)).foregroundStyle(.notchSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if note.pinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.notchSecondary).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 6).padding(.horizontal, JSpace.s)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .notchCard(radius: NotchStyle.rowRadius, hoverable: true, selected: isSelected)
        .contextMenu { noteActions(note) }
        .accessibilityLabel([note.pinned ? "Pinned" : nil, note.title,
                             "edited " + note.modified.formatted(.relative(presentation: .named))]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: note.pinned ? "Unpin" : "Pin") { notes.setPinned(!note.pinned, for: note.id) }
        .accessibilityAction(named: "Delete") { delete(note) }
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        if let note = selected {
            VStack(alignment: .leading, spacing: JSpace.xs) {
                TextEditor(text: Binding(get: { notes.list[note.id]?.text ?? "" },
                                         set: { notes.update(note.id, text: $0) }))
                    .font(JFont.secondary)
                    .foregroundStyle(.notchPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(JSpace.s)
                    .notchCard()
                    .focused($editing)
                    .onChange(of: editing) { _, now in if now { controller.focusInput() } }
                    .accessibilityLabel("Note text")
                    .id(note.id)
                HStack(spacing: JSpace.s) {
                    if editing {
                        Button("Done") { finishEditing() }
                            .buttonStyle(NotchPillButtonStyle())
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("Finish editing (⌘Return)")
                    }
                    if let notice {
                        Text(notice).font(JFont.caption.weight(.semibold)).foregroundStyle(JColor.complete)
                            .lineLimit(1).transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    Button {
                        notes.setPinned(!note.pinned, for: note.id)
                    } label: {
                        Image(systemName: note.pinned ? "pin.fill" : "pin")
                    }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 26, tint: note.pinned ? JColor.accent : nil))
                    .disabled(note.isBlank)
                    .accessibilityLabel(note.pinned ? "Unpin \(note.title)" : "Pin \(note.title) to the top")
                    .help(note.pinned ? "Unpin" : "Pin to the top")
                    Menu { noteActions(note) } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.button).buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                        .menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Actions for \(note.title)")
                        .padding(.trailing, 14)
                }
                .controlSize(.small)
                .animation(JMotion.standard(reduceMotion), value: notice)
            }
        } else {
            VStack(spacing: JSpace.s) {
                Image(systemName: "note.text").font(.system(size: 26)).foregroundStyle(.notchTertiary)
                    .accessibilityHidden(true)
                Text("Jot something down. Notes stay on this Mac.").font(JFont.secondary).foregroundStyle(.notchSecondary)
                Button("New Note", action: newNote).buttonStyle(NotchPillButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func noteActions(_ note: QuickNote) -> some View {
        Button("Copy", systemImage: "doc.on.doc") { copy(note) }.disabled(note.isBlank)
        NotchAddTaskButton(handoff: controller.clipboard.tasks, text: note.text, report: { show($0) },
                           title: "Send to Google Tasks")
        Divider()
        Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") {
            notes.setPinned(!note.pinned, for: note.id)
        }
        Button("Delete", systemImage: "trash", role: .destructive) { delete(note) }
    }

    // MARK: Actions

    private func select(_ note: QuickNote) {
        if selection != note.id { finishEditing(keepFocus: true) }
        selection = note.id
    }

    /// Starts a note and puts the cursor in it. The panel becomes key only now, while editing.
    private func newNote() {
        // A new note is blank, so it wouldn't match a search.
        query = ""
        let note = notes.add()
        selection = note.id
        controller.focusInput()
        editing = true
    }

    /// Ends editing and saves. Blank notes other than the selected one are dropped.
    private func finishEditing(keepFocus: Bool = false) {
        if !keepFocus { editing = false }
        notes.removeBlank(keeping: keepFocus ? nil : selection)
        notes.saveSoon()
    }

    private func delete(_ note: QuickNote) {
        let list = notes.list.notes
        let index = list.firstIndex { $0.id == note.id }
        notes.remove(note.id)
        if selected == nil || selection == note.id {
            let remaining = notes.list.notes
            selection = index.flatMap { remaining.indices.contains($0) ? remaining[$0].id : remaining.last?.id }
        }
    }

    private func copy(_ note: QuickNote) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(note.text, forType: .string)
        if let id = Bundle.main.bundleIdentifier {
            pasteboard.setString(id, forType: .init(ClipboardExclusion.sourceType))
        }
        show("Copied — press ⌘V", announce: "Copied. Press Command V to paste.")
    }

    private func show(_ message: String, announce: String? = nil) {
        noticeToken += 1
        let token = noticeToken
        notice = message
        AccessibilityNotification.Announcement(announce ?? message).post()
        Task {
            try? await Task.sleep(for: .seconds(2))
            if noticeToken == token { notice = nil }
        }
    }
}

/// Quick notes for the Notes module. Created by `NotchController`; reach it as `controller.notes`. `init` has no side
/// effects. Notes load once the notch starts and save about half a second after the last edit.
@Observable @MainActor
final class NotchNotes: NotchService {
    private(set) var list = QuickNoteList()
    /// A generic message when the notes file can't be read or written. Never includes note text.
    private(set) var problem: String?

    @ObservationIgnored private let file: LocalJSONFile<QuickNoteArchive>
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var generation = 0

    init(context: NotchContext, directory: URL? = nil) {
        file = .quickNotes(directory: directory)
    }

    func notchDidStart() {
        started = true
        loadIfNeeded()
    }

    func notchDidStop() { saveNow() }

    /// Reads the notes file once, off the main actor. Never before the notch starts, so gallery renders touch no files.
    func loadIfNeeded() {
        guard started, !previewing, !loaded, loading == nil else { return }
        let file = file
        loading = Task { [weak self] in
            enum Outcome: Sendable { case loaded([QuickNote]), setAside, untouchable }
            let outcome = await Task.detached(priority: .userInitiated) { () -> Outcome in
                do {
                    guard let archive = try file.load() else { return .loaded([]) }
                    if archive.version == QuickNoteArchive.version { return .loaded(archive.notes) }
                } catch {}
                // A damaged file, or one from a newer Eave, is moved aside rather than overwritten by the next save.
                // If even that fails, saving stays off so nothing replaces it.
                return (try? file.setAside()) != nil ? .setAside : .untouchable
            }.value
            guard let self else { return }
            self.loading = nil
            switch outcome {
            case .loaded(let notes):
                self.loaded = true
                // Notes made before loading finished stay.
                self.list = QuickNoteList(notes: notes + self.list.notes)
            case .setAside:
                self.loaded = true
                self.problem = "Earlier notes couldn’t be read, so they were set aside in the Notes folder."
            case .untouchable:
                self.problem = "Notes couldn’t be read. They were left as they are and won’t be saved over."
            }
            if self.loaded, self.dirty { self.saveSoon() }
        }
    }

    func add() -> QuickNote {
        let note = list.add(now: .now)
        markDirty()
        return note
    }

    func update(_ id: UUID, text: String) {
        let before = list[id]?.text
        list.update(id, text: text, now: .now)
        if list[id]?.text != before { markDirty() }
    }

    func setPinned(_ pinned: Bool, for id: UUID) {
        list.setPinned(pinned, for: id)
        markDirty()
        saveSoon(delay: .zero)
    }

    func remove(_ id: UUID) {
        list.remove(id)
        markDirty()
        saveSoon(delay: .zero)
    }

    func removeBlank(keeping: UUID?) {
        let before = list.notes.count
        list.removeBlank(keeping: keeping)
        if list.notes.count != before { markDirty() }
    }

    private func markDirty() {
        dirty = true
        saveSoon()
    }

    /// Debounced autosave.
    func saveSoon(delay: Duration = .milliseconds(500)) {
        guard dirty, loaded else { return }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            self?.write(detached: true)
        }
    }

    /// Writes immediately on this thread, for when the notch stops or the app quits. The file is small.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        write(detached: false)
    }

    private func write(detached: Bool) {
        guard dirty, loaded, !previewing else { return }
        dirty = false
        generation += 1
        let generation = generation
        let archive = QuickNoteArchive(notes: list.notes.filter { !$0.isBlank })
        let file = file
        guard detached else {
            if (try? file.save(archive, generation: generation)) == nil { failedSave(generation) }
            return
        }
        Task { [weak self] in
            let saved = await Task.detached(priority: .utility) {
                (try? file.save(archive, generation: generation)) != nil
            }.value
            if !saved { self?.failedSave(generation) }
        }
    }

    /// Keeps the notes dirty after a failed save, unless a later save has started, so the next edit or quit retries.
    private func failedSave(_ generation: Int) {
        problem = "Notes couldn’t be saved."
        if generation == self.generation { dirty = true }
    }

    /// Render gallery only: shows fixed notes without touching files.
    func showPreview(_ notes: [QuickNote]) {
        previewing = true
        list = QuickNoteList(notes: notes)
    }
}
