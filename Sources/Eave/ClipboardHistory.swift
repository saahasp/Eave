import AppKit
import CryptoKit
import Foundation
import ImageIO
import EaveDomain
import EavePersistence
import Observation
import SwiftUI
import UniformTypeIdentifiers
import Vision

// Owner: clipboard and notes stream (Eave 2.6 · Notch Platform). Clipboard history, its preferences and settings,
// the "Copied" activity and the Google Tasks hand-off shared with Notes. Privacy rules: docs/adr/0018-clipboard-history.md.
// Nothing here logs clipboard content or its source.

/// Recent clipboard items, kept locally. Created by `NotchController`; reach it as `controller.clipboard`. `init` has
/// no side effects; capture runs only between `notchDidStart()` and `notchDidStop()`, while history is on.
@Observable @MainActor
final class ClipboardHistory: NotchService {
    enum Status: Equatable {
        /// Clipboard history is off.
        case off
        /// On, but the notch is off, so nothing is captured.
        case idle
        case capturing
        /// On, but macOS doesn't let Eave read other apps' copies silently. Capture is paused (ADR 0018).
        case needsAccess(NSPasteboard.AccessBehavior)
    }

    static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!

    private(set) var status: Status = .off
    private(set) var entries: [ClipboardEntry] = []
    /// When the last new copy was captured, for the optional "Copied" activity. Cleared about 2 s later.
    private(set) var justCopied: Date?
    /// A generic message when the history file can't be read or written. Never includes content.
    private(set) var problem: String?
    /// True once "Ask macOS for access" has been used this launch, so it's offered only once.
    private(set) var askedForAccess = false

    @ObservationIgnored private let settings: NotchPreferences
    /// Read for ``NotchPresentation/privacyActive``: capture pauses while privacy mode is on (ADR 0024).
    @ObservationIgnored private let presentation: NotchPresentation
    @ObservationIgnored private var preferences: NotchClipboardPreferences { settings.clipboard }
    @ObservationIgnored let tasks: NotchTaskHandoff
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let file: LocalJSONFile<ClipboardArchive>
    @ObservationIgnored private let images: ClipboardImageFiles
    @ObservationIgnored private var list = ClipboardHistoryList()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSeen: Int?
    @ObservationIgnored private var ownWrite: Int?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var recognizing = false
    @ObservationIgnored private var thumbnails: [UUID: NSImage] = [:]
    @ObservationIgnored private var copiedToken = 0
    @ObservationIgnored private let ownBundleID = Bundle.main.bundleIdentifier

    init(context: NotchContext, pasteboard: NSPasteboard = .general, directory: URL? = nil) {
        settings = context.settings
        presentation = context.presentation
        tasks = NotchTaskHandoff(google: context.google, writes: context.writes)
        self.pasteboard = pasteboard
        file = .clipboardHistory(directory: directory)
        images = ClipboardImageFiles(history: file)
    }

    // MARK: Lifecycle

    func notchDidStart() {
        running = true
        observePreferences()
        reconcile()
    }

    func notchDidStop() {
        running = false
        stopPolling()
    }

    private func observePreferences() {
        withObservationTracking {
            _ = (preferences.enabled, settings.enabled, preferences.maximumItems, preferences.maximumDays)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.reconcile()
                self.observePreferences()
            }
        }
    }

    /// Starts or stops capture to match the preferences, and applies the retention limits.
    private func reconcile() {
        guard preferences.enabled else {
            stopPolling()
            status = .off
            return
        }
        guard running, settings.enabled else {
            stopPolling()
            status = .idle
            return
        }
        loadIfNeeded()
        if loaded { prune() }
        startPolling()
        refreshAccess()
    }

    /// Reads saved history once, off the main actor, and afterwards applies retention. The module and Settings call
    /// this when they appear. Never before the notch starts, so gallery renders touch no files.
    func loadIfNeeded() {
        guard running, !previewing else { return }
        if loaded { return prune() }
        guard loading == nil else { return }
        let file = file
        loading = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> Result<ClipboardArchive?, any Error> in
                Result { try file.load() }
            }.value
            guard let self else { return }
            self.loading = nil
            self.loaded = true
            switch result {
            case .success(let archive?) where archive.version == ClipboardArchive.version:
                // Anything captured while loading stays on top.
                var merged = ClipboardHistoryList(entries: archive.entries)
                for entry in self.list.entries.reversed() { merged.record(entry) }
                self.list = merged
            case .success: break
            case .failure: self.problem = "Clipboard history couldn’t be read, so it starts empty."
            }
            self.prune()
            // Save anything captured while loading.
            if !self.list.entries.isEmpty { self.save() }
            let images = self.images
            let ids = Set(self.list.entries.map(\.id))
            Task.detached(priority: .background) { images.removeOrphans(keeping: ids) }
            self.publish()
            self.recognizeNext()
        }
    }

    private func startPolling() {
        guard timer == nil else { return }
        // Ignore whatever was already on the pasteboard before capture started.
        lastSeen = pasteboard.changeCount
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // Generous tolerance lets macOS coalesce this wakeup with others (ADR 0018).
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Access

    /// Re-reads macOS's paste access setting for Eave. Cheap, and never reads content.
    func refreshAccess() {
        guard preferences.enabled, running, settings.enabled else { return }
        let behavior = pasteboard.accessBehavior
        status = behavior == .alwaysAllow ? .capturing : .needsAccess(behavior)
    }

    /// One read, from an explicit click, so macOS shows its paste alert once and lists Eave under Paste from Other
    /// Apps. Only offered while access is `.default`; the result is discarded.
    func askForAccess() {
        guard pasteboard.accessBehavior == .default, !askedForAccess else { return }
        askedForAccess = true
        let count = pasteboard.changeCount
        _ = pasteboard.string(forType: .string)
        // Don't capture the change that was already there.
        lastSeen = count
        refreshAccess()
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(Self.privacySettingsURL)
    }

    // MARK: Capture

    private func poll() {
        let count = pasteboard.changeCount
        guard count != lastSeen else { return }
        lastSeen = count
        guard count != ownWrite else { return }
        // Privacy mode pauses capture: the change is passed over without reading anything, and isn't revisited.
        guard !presentation.privacyActive else { return }
        let behavior = pasteboard.accessBehavior
        guard behavior == .alwaysAllow else {
            status = .needsAccess(behavior)
            return
        }
        status = .capturing
        capture(changeCount: count)
    }

    private func capture(changeCount: Int) {
        let types = pasteboard.types ?? []
        let names = types.map(\.rawValue)
        // The source marker first; otherwise the frontmost app, unless that's Eave itself (a copy from a Eave
        // window is the person's, not a self-write).
        let marker = names.contains(ClipboardExclusion.sourceType)
            ? pasteboard.string(forType: .init(ClipboardExclusion.sourceType)) : nil
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let source = marker ?? (frontmost == ownBundleID ? nil : frontmost)
        let verdict = ClipboardExclusion.verdict(types: names, source: source, excluded: preferences.excludedApps,
                                                 ownBundleID: ownBundleID, changeCount: changeCount,
                                                 ownWrite: ownWrite, writing: false)
        guard verdict == .keep else { return }
        let now = Date.now
        // The verdict judged the types at `changeCount`. If anything was copied while the content was being read, the
        // content may be the new item, such as a concealed password, so it's dropped; the next check judges that copy.
        var unchanged: Bool { pasteboard.changeCount == changeCount }

        if types.contains(.fileURL) {
            let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard unchanged, !urls.isEmpty, urls.count <= ClipboardLimits.maximumFiles else { return }
            record(ClipboardEntry(content: .files(urls.map { ClipboardFile(name: $0.lastPathComponent, path: $0.path) }),
                                  captured: now))
        } else if let text = pasteboard.string(forType: .string) {
            guard unchanged, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= ClipboardLimits.maximumTextLength,
                  // Sign-in, reset and meeting links, links carrying tokens, and API keys are never kept (ADR 0024).
                  !PrivateContent.looksPrivate(text) else { return }
            record(ClipboardEntry(content: .text(text), captured: now))
        } else if types.contains(.color), let color = NSColor(from: pasteboard)?.usingColorSpace(.sRGB) {
            guard unchanged else { return }
            let hex = ClipboardColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent).hex
            record(ClipboardEntry(content: .color(hex), captured: now))
        } else if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            guard unchanged else { return }
            captureImage(data, at: now)
        }
    }

    private func captureImage(_ data: Data, at now: Date) {
        let id = UUID()
        let images = images
        Task { [weak self] in
            let processed = await Task.detached(priority: .utility) {
                ClipboardImageProcessing.process(data, id: id, files: images)
            }.value
            guard let self, let processed else { return }
            let entry = ClipboardEntry(id: id, content: .image(ClipboardImage(width: processed.width,
                                                                             height: processed.height)),
                                       captured: now, fingerprint: "image:" + processed.digest)
            if case .refreshed = self.record(entry) {
                Task.detached(priority: .background) { images.remove([id]) }
            } else {
                self.recognizeNext()
            }
        }
    }

    @discardableResult
    private func record(_ entry: ClipboardEntry) -> ClipboardHistoryList.Recording {
        let recording = list.record(entry)
        prune()
        save()
        publish()
        if preferences.showsCopiedActivity { showCopied() }
        return recording
    }

    private func showCopied() {
        copiedToken += 1
        let token = copiedToken
        justCopied = .now
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.copiedToken == token else { return }
            self.justCopied = nil
        }
    }

    // MARK: Editing

    func setPinned(_ pinned: Bool, for id: UUID) {
        list.setPinned(pinned, for: id)
        commit()
    }

    func delete(_ id: UUID) {
        list.remove(id)
        thumbnails[id] = nil
        let images = images
        Task.detached(priority: .utility) { images.remove([id]) }
        commit()
    }

    /// Removes every item, pinned or not, and every image file.
    func clearAll() {
        list.removeAll()
        thumbnails.removeAll()
        let images = images
        Task.detached(priority: .utility) { images.removeAll() }
        commit()
    }

    private func commit() {
        prune()
        save()
        publish()
    }

    private func prune() {
        let removed = list.prune(now: .now, retention: preferences.retention)
        guard !removed.isEmpty else { return }
        let ids = removed.map(\.id)
        for id in ids { thumbnails[id] = nil }
        let images = images
        Task.detached(priority: .utility) { images.remove(ids) }
        save()
        publish()
    }

    private func publish() {
        if entries != list.entries { entries = list.entries }
    }

    private func save() {
        guard loaded, !previewing else { return }
        generation += 1
        let generation = generation
        let archive = ClipboardArchive(entries: list.entries)
        let file = file
        Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { (try? file.save(archive, generation: generation)) != nil }.value
            if !saved { self?.problem = "Clipboard history couldn’t be saved." }
        }
    }

    func search(_ query: String) -> [ClipboardEntry] { list.search(query) }

    // MARK: Images and text recognition

    func thumbnail(for id: UUID) -> NSImage? {
        if let cached = thumbnails[id] { return cached }
        guard loaded, !previewing, let data = images.read(id, kind: .thumbnail), let image = NSImage(data: data) else { return nil }
        thumbnails[id] = image
        return image
    }

    /// Recognizes text in one image at a time, off the main actor, once per image (ADR 0018).
    private func recognizeNext() {
        guard !recognizing, running, let id = list.awaitingRecognition.first else { return }
        recognizing = true
        let images = images
        Task { [weak self] in
            let text = await Task.detached(priority: .utility) { () -> String in
                guard let data = images.read(id, kind: .image) else { return "" }
                return ClipboardImageProcessing.recognizeText(in: data)
            }.value
            guard let self else { return }
            self.recognizing = false
            self.list.setRecognizedText(text, for: id)
            self.save()
            self.publish()
            self.recognizeNext()
        }
    }

    // MARK: Copying back

    /// Writes an item back to the pasteboard. Eave skips its own write when it next polls.
    @discardableResult
    func copy(_ entry: ClipboardEntry, as form: CopyForm = .original) -> Bool {
        var objects: [any NSPasteboardWriting] = []
        var string: String?
        switch (entry.content, form) {
        case (.text(let text), .original):
            string = text
            if case .link(let url) = entry.detection { objects.append(url as NSURL) }
        case (.text(let text), _): string = text
        case (.color(let hex), .original):
            if let color = ClipboardColor(hex: hex) {
                objects.append(NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1))
            }
            string = hex
        case (.color(let hex), _): string = hex
        case (.files(let files), .original): objects = files.map { URL(fileURLWithPath: $0.path) as NSURL }
        case (.files(let files), _): string = files.map(\.path).joined(separator: "\n")
        case (.image, .original):
            guard let data = images.read(entry.id, kind: .image), let image = NSImage(data: data) else { return false }
            objects.append(image)
        case (.image(let image), .recognizedText):
            guard let text = image.recognizedText, !text.isEmpty else { return false }
            string = text
        case (.image, .plainText): return false
        }
        pasteboard.clearContents()
        if !objects.isEmpty { pasteboard.writeObjects(objects) }
        if let string { pasteboard.setString(string, forType: .string) }
        if let ownBundleID { pasteboard.setString(ownBundleID, forType: .init(ClipboardExclusion.sourceType)) }
        ownWrite = pasteboard.changeCount
        lastSeen = ownWrite
        return true
    }

    enum CopyForm { case original, plainText, recognizedText }

    // MARK: Gallery

    /// Render gallery only: shows fixed entries without starting capture or touching files.
    func showPreview(_ entries: [ClipboardEntry], status: Status = .capturing) {
        previewing = true
        list = ClipboardHistoryList(entries: entries)
        self.status = status
        publish()
    }
}

/// Image work that runs off the main actor: downscaling, the thumbnail, a digest for de-duplication and OCR.
enum ClipboardImageProcessing {
    struct Processed: Sendable {
        let width: Int
        let height: Int
        let digest: String
    }

    /// Writes the downscaled image and thumbnail for `id` and returns its facts, or nil for an unreadable or
    /// oversized image, which is skipped (ADR 0018).
    nonisolated static func process(_ data: Data, id: UUID, files: ClipboardImageFiles) -> Processed? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width * height <= ClipboardLimits.maximumImagePixels,
              let image = scaled(source, edge: ClipboardLimits.imageEdge).flatMap(png),
              let thumbnail = scaled(source, edge: ClipboardLimits.thumbnailEdge).flatMap(png) else { return nil }
        do {
            try files.write(image, for: id, kind: .image)
            try files.write(thumbnail, for: id, kind: .thumbnail)
        } catch {
            files.remove([id])
            return nil
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Processed(width: width, height: height, digest: digest)
    }

    nonisolated static func recognizeText(in data: Data) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: data, options: [:])
        guard (try? handler.perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private nonisolated static func scaled(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary)
    }

    private nonisolated static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: Google Tasks hand-off

/// Sends text to Google Tasks through the same authorized outbox as the Tasks module's quick capture (ADR 0004): the
/// enabled, editable task lists, and ``GoogleWrites/enqueue(source:collectionID:baseline:desired:)``.
@MainActor
struct NotchTaskHandoff {
    let google: GoogleConnections
    let writes: GoogleWrites

    var destinations: [GoogleSnapshot.TaskList] {
        let lists = google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) } ?? []
        return lists.filter(writes.canEditTasks)
    }

    /// A task title from the first line, and the full text as notes when there's more.
    static func fields(for text: String) -> (title: String, notes: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let line = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
        let title = String(line.trimmingCharacters(in: .whitespaces).prefix(250))
        guard !title.isEmpty else { return nil }
        let notes = trimmed == title ? nil : String(trimmed.prefix(8_000))
        return (title, notes)
    }

    /// Queues a task without a due date. Returns nil on success, or the outbox's message.
    func add(title: String, notes: String?, to list: GoogleSnapshot.TaskList) async -> String? {
        let draft = GoogleTaskFields(title: title, completed: false, due: nil, notes: notes)
        let saved = await writes.enqueue(source: .tasks, collectionID: list.id, baseline: nil, desired: .task(draft))
        return saved ? nil : (writes.message ?? "The task couldn’t be added.")
    }
}

/// "Add as Google Task" for a clipboard item or note: one button for one list, or a menu of lists.
struct NotchAddTaskButton: View {
    let handoff: NotchTaskHandoff
    let text: String
    /// Called with "Added to <list>" or the error, for the caller to show and announce.
    let report: (String) -> Void
    var title = "Add as Google Task"

    var body: some View {
        let lists = handoff.destinations
        if NotchTaskHandoff.fields(for: text) != nil, !lists.isEmpty {
            if lists.count == 1 {
                Button(title, systemImage: "checklist") { add(to: lists[0]) }
            } else {
                Menu(title, systemImage: "checklist") {
                    ForEach(lists) { list in Button(list.displayTitle) { add(to: list) } }
                }
            }
        }
    }

    private func add(to list: GoogleSnapshot.TaskList) {
        guard let fields = NotchTaskHandoff.fields(for: text) else { return }
        Task {
            let failure = await handoff.add(title: fields.title, notes: fields.notes, to: list)
            report(failure ?? "Added to \(list.displayTitle)")
        }
    }
}

// MARK: Activity

/// A brief "Copied" on the closed tab for about 2 s after a new copy is captured. Off by default.
@MainActor
final class ClipboardActivityProvider: NotchActivityProvider {
    let providerID = "eave.clipboard"
    private let history: ClipboardHistory

    init(history: ClipboardHistory) { self.history = history }

    var activities: [NotchActivity] {
        guard let copied = history.justCopied else { return [] }
        return [NotchActivity(id: "copied", priority: .ambient, width: .standard,
                              leading: .symbol("doc.on.clipboard"), trailing: .text("Copied"),
                              detail: "Clipboard history", accessibilityLabel: "Copied to clipboard history",
                              module: .clipboard, updated: copied, expires: copied.addingTimeInterval(2))]
    }
}

// MARK: Preferences

/// Clipboard and notes preferences, stored under "notch.clipboard.<name>" in UserDefaults.standard.
@Observable @MainActor
final class NotchClipboardPreferences {
    /// Off by default; turning it on explains what is stored first (ADR 0018).
    var enabled = UserDefaults.standard.bool(forKey: "notch.clipboard.enabled") { didSet { save(enabled, "enabled") } }
    var maximumItems = NotchClipboardPreferences.int("maximumItems", ClipboardRetention.standard.maximumItems) {
        didSet { save(maximumItems, "maximumItems") }
    }
    var maximumDays = NotchClipboardPreferences.int("maximumDays", ClipboardRetention.standard.maximumDays) {
        didSet { save(maximumDays, "maximumDays") }
    }
    /// Bundle IDs never captured, beyond the built-in password managers.
    var excludedApps = UserDefaults.standard.stringArray(forKey: "notch.clipboard.excludedApps") ?? [] {
        didSet { save(excludedApps, "excludedApps") }
    }
    /// The brief "Copied" activity on the closed tab.
    var showsCopiedActivity = UserDefaults.standard.bool(forKey: "notch.clipboard.copiedActivity") {
        didSet { save(showsCopiedActivity, "copiedActivity") }
    }

    var retention: ClipboardRetention { ClipboardRetention(maximumItems: maximumItems, maximumDays: maximumDays) }

    init() {}

    private static func int(_ key: String, _ fallback: Int) -> Int {
        (UserDefaults.standard.object(forKey: "notch.clipboard.\(key)") as? Int).map { max(1, $0) } ?? fallback
    }

    private func save(_ value: Any?, _ key: String) { UserDefaults.standard.set(value, forKey: "notch.clipboard.\(key)") }
}

enum ClipboardCopy {
    static func explanation(_ retention: ClipboardRetention) -> String {
        let days = retention.maximumDays == 1 ? "1 day" : "\(retention.maximumDays) days"
        return """
            Eave keeps your recent copies on this Mac: text, links, colors, images, and the names and locations of \
            copied files, never their contents. Items are kept for \(days), up to \(retention.maximumItems), unless you \
            pin them. Text in images is recognized on this Mac so you can search it. Passwords, anything an app marks \
            as concealed or temporary, copies from password managers, and links or keys that look like sign-ins or \
            secrets are never kept, and nothing is kept while privacy mode is on. History never leaves this Mac and \
            isn’t backed up.
            """
    }
    static let access = """
        To capture copies from other apps, set Eave to Allow in System Settings → Privacy & Security → Paste from \
        Other Apps. You may need to quit and reopen Eave afterwards.
        """
}

// MARK: Settings

/// Settings → Notch → Clipboard and Notes.
struct NotchClipboardSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?
    @State private var confirmingEnable = false
    @State private var confirmingClear = false
    @State private var newExclusion = ""

    private var preferences: NotchClipboardPreferences { settings.clipboard }
    private var history: ClipboardHistory? { controller?.clipboard }

    var body: some View {
        @Bindable var preferences = preferences
        Section {
            Toggle("Keep clipboard history", isOn: Binding(get: { preferences.enabled }, set: { on in
                if on { confirmingEnable = true } else { preferences.enabled = false }
            }))
            if preferences.enabled { accessRow }
            Picker("Keep up to", selection: $preferences.maximumItems) {
                ForEach(choices(ClipboardRetention.itemChoices, current: preferences.maximumItems), id: \.self) {
                    Text("\($0) items").tag($0)
                }
            }
            Picker("Remove after", selection: $preferences.maximumDays) {
                ForEach(choices(ClipboardRetention.dayChoices, current: preferences.maximumDays), id: \.self) {
                    Text($0 == 1 ? "1 day" : "\($0) days").tag($0)
                }
            }
            Toggle("Show “Copied” in the closed notch", isOn: $preferences.showsCopiedActivity)
                .disabled(!preferences.enabled)
            exclusions
            HStack {
                Text(historySummary).foregroundStyle(.secondary)
                Spacer()
                Button("Clear History…", role: .destructive) { confirmingClear = true }
                    .disabled(history?.entries.isEmpty ?? true)
            }
            Text("Quick notes are saved on this Mac in Eave’s Application Support folder and back up with it.")
                .font(JFont.caption).foregroundStyle(.secondary)
        } header: {
            Text("Clipboard and Notes")
        } footer: {
            Text("Pinned items are kept regardless of these limits. Eave never pastes into other apps for you, because that needs Accessibility access.")
        }
        .onAppear {
            history?.loadIfNeeded()
            history?.refreshAccess()
        }
        .alert("Turn on clipboard history?", isPresented: $confirmingEnable) {
            Button("Turn On") { preferences.enabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ClipboardCopy.explanation(preferences.retention) + "\n\n" + ClipboardCopy.access)
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear All Items", role: .destructive) { history?.clearAll() }
        } message: {
            Text("This removes every item, including pinned ones, and their images.")
        }
    }

    private var historySummary: String {
        guard let count = history?.entries.count else { return "History is stored on this Mac." }
        return count == 1 ? "1 item" : "\(count) items"
    }

    @ViewBuilder private var accessRow: some View {
        if case .needsAccess(let behavior) = history?.status {
            VStack(alignment: .leading, spacing: JSpace.xs) {
                Label("Capture is paused", systemImage: "pause.circle").foregroundStyle(JColor.attention)
                Text(ClipboardCopy.access).font(JFont.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Open System Settings") { history?.openPrivacySettings() }
                    if behavior == .default, history?.askedForAccess == false {
                        Button("Ask macOS for Access") { history?.askForAccess() }
                            .help("Reads the clipboard once so macOS asks, then lists Eave in Paste from Other Apps.")
                    }
                }
            }
        }
    }

    @ViewBuilder private var exclusions: some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            Text("Never keep copies from")
            Text("Password managers such as 1Password, Bitwarden and Passwords are always excluded, as is anything an app marks as concealed.")
                .font(JFont.caption).foregroundStyle(.secondary)
            ForEach(preferences.excludedApps, id: \.self) { id in
                HStack {
                    Text(appName(id)).lineLimit(1)
                    Text(id).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { preferences.excludedApps.removeAll { $0 == id } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop excluding \(appName(id))")
                }
            }
            HStack {
                TextField("Bundle ID, such as com.example.app", text: $newExclusion)
                    .onSubmit(addTyped)
                Button("Add", action: addTyped).disabled(ClipboardExclusion.normalizedList([newExclusion]).isEmpty)
                Button("Choose App…", action: chooseApp)
            }
        }
    }

    private func choices(_ base: [Int], current: Int) -> [Int] {
        base.contains(current) ? base : (base + [current]).sorted()
    }

    private func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID
    }

    private func add(_ bundleID: String) {
        preferences.excludedApps = ClipboardExclusion.normalizedList(preferences.excludedApps + [bundleID])
    }

    private func addTyped() {
        guard let id = ClipboardExclusion.normalizedList([newExclusion]).first else { return }
        add(id)
        newExclusion = ""
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { add(id) }
        }
    }
}
