import AppKit
import EaveDomain
import EavePlatform
import Observation
import QuickLookThumbnailing
@preconcurrency import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

// Owner: shelf stream (Eave 2.6 · Notch Platform). The shelf's items and their persistence, the AppKit bridges for
// dragging out, Quick Look and sharing, the closed-tab activity and the settings section. The rules (index, retention,
// naming, size limit) are in EaveDomain/ShelfIndex.swift and the file work is in EavePlatform/ShelfFiles.swift and
// ShelfConversions.swift. See docs/notes/notch-shelf.md.

/// One visible item on the shelf.
struct ShelfItem: Identifiable, Equatable {
    var entry: ShelfEntry
    let url: URL
    var id: UUID { entry.id }
    var name: String { entry.displayName }
    var isImage: Bool { entry.kind == .image }

    var kindDescription: String {
        switch entry.kind {
        case .file: "file"
        case .folder: "folder"
        case .image: "image"
        case .text: "text"
        case .link: "link"
        }
    }
}

/// A copy or conversion in progress.
struct ShelfOperation: Identifiable, Equatable {
    let id: UUID
    var title: String
    var completed: Int64 = 0
    /// Known only for large copies, which show a progress bar. Others show a spinner.
    var total: Int64?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(completed) / Double(total))
    }
}

struct ShelfMessage: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isError: Bool
}

/// What one dropped provider turned out to hold, resolved on the main actor before any file work starts.
private enum ShelfDrop: Sendable {
    case file(URL)
    /// A file already written to `Work/`, such as an image dragged from a browser.
    case staged(URL, name: String, kind: ShelfItemKind)
    case link(URL, title: String?)
    case text(String)
}

/// The items on the notch shelf. Created by `NotchController`; reach it as `controller.shelf`. `init` has no side
/// effects. `notchDidStart()` opens the shelf folder, runs cleanup, and schedules the next cleanup a day later with an
/// hour's tolerance; `notchDidStop()` cancels that. Nothing else runs until something is dropped or chosen.
@Observable @MainActor
final class ShelfStore: NotchService {
    /// The types the module accepts, most specific first.
    static let droppedTypes: [UTType] = [.fileURL, .image, .url, .plainText, .text]

    /// Every entry, including dragged-out ones still in their grace period. Most recent first.
    private var entries: [ShelfEntry] = []
    private(set) var operations: [ShelfOperation] = []
    var message: ShelfMessage?
    var selection: Set<UUID> = []
    /// True once the index has loaded, so the module can tell "empty" from "loading".
    private(set) var loaded = false

    @ObservationIgnored let preferences: NotchShelfPreferences
    @ObservationIgnored let thumbnails = ShelfThumbnails()
    @ObservationIgnored weak var controller: NotchController?
    @ObservationIgnored private var files: ShelfFiles?
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var loading: Task<ShelfFiles?, Never>?
    @ObservationIgnored private var cleanupLoop: Task<Void, Never>?
    @ObservationIgnored private var graceTimer: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var cancellers: [UUID: @Sendable () -> Void] = [:]
    @ObservationIgnored private lazy var dragSource = ShelfDragSource(store: self)
    @ObservationIgnored private lazy var quickLook = ShelfQuickLook(store: self)
    /// The module's background view: the drag source's view, Quick Look's responder and the share picker's anchor.
    @ObservationIgnored weak var anchor: ShelfAnchorView?

    init(context: NotchContext) { preferences = context.settings.shelf }

    func attach(to controller: NotchController) { self.controller = controller }

    func notchDidStart() {
        guard cleanupLoop == nil else { return }
        cleanupLoop = Task { [weak self] in
            repeat {
                guard let store = self else { return }
                _ = await store.ready()
                store.cleanUp()
            } while (try? await Task.sleep(for: .seconds(ShelfCleanup.interval), tolerance: .seconds(3_600))) != nil
        }
    }

    func notchDidStop() {
        cleanupLoop?.cancel()
        cleanupLoop = nil
        graceTimer?.cancel()
        graceTimer = nil
        // Quit can come before the last background save finishes, so write the current index now. Background saves
        // run in order and the newest holds this same state, so whichever finishes last is current.
        if loaded, !previewing, let files { try? files.save(ShelfIndex(items: entries)) }
    }

    /// Gallery renders only: shows `entries` without touching the disk.
    func preview(_ entries: [ShelfEntry], selected: Set<UUID> = []) {
        previewing = true
        files = ShelfFiles(root: FileManager.default.temporaryDirectory.appending(path: "eave-shelf-preview"))
        self.entries = entries
        selection = selected
        loaded = true
    }

    // MARK: Items

    var items: [ShelfItem] {
        guard let files else { return [] }
        return entries.filter(\.isVisible).map { ShelfItem(entry: $0, url: files.url(for: $0.fileName)) }
    }

    var selectedItems: [ShelfItem] { items.filter { selection.contains($0.id) } }

    /// The selection, or every item when nothing is selected, for toolbar actions.
    var actionItems: [ShelfItem] { selection.isEmpty ? items : selectedItems }

    var count: Int { entries.lazy.filter(\.isVisible).count }

    /// The newest item's added date, for the closed-tab activity's ordering.
    var latestAdded: Date? { entries.lazy.filter(\.isVisible).map(\.added).max() }

    var folderURL: URL? { files?.items }

    func togglePin(_ ids: Set<UUID>) {
        let pin = items.contains { ids.contains($0.id) && !$0.entry.pinned }
        for index in entries.indices where ids.contains(entries[index].id) { entries[index].pinned = pin }
        persist()
    }

    /// Deletes items and their files now.
    func remove(_ ids: Set<UUID>) {
        guard let files else { return }
        let removed = entries.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        for entry in removed { thumbnails.forget(entry.id) }
        persist()
        let names = removed.map(\.fileName)
        Task.detached(priority: .utility) { for name in names { try? files.remove(name) } }
    }

    func removeUnpinned() { remove(Set(items.filter { !$0.entry.pinned }.map(\.id))) }

    /// Hides dragged-out items at once and deletes their files after the grace period (``ShelfCleanup/dragOutGrace``).
    fileprivate func draggedOut(_ ids: Set<UUID>) {
        guard preferences.removeAfterDragOut else { return }
        let now = Date.now
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && !entries[index].pinned {
            entries[index].removedAt = now
            changed = true
        }
        guard changed else { return }
        selection.subtract(ids)
        persist()
        scheduleGraceCleanup()
    }

    /// Deletes expired items: unpinned ones older than the retention period, and dragged-out ones past their grace.
    func cleanUp(now: Date = .now) {
        guard let files else { return }
        let expired = ShelfCleanup.expired(entries, retention: preferences.retention, now: now)
        if !expired.isEmpty {
            let ids = Set(expired.map(\.id))
            entries.removeAll { ids.contains($0.id) }
            selection.subtract(ids)
            for id in ids { thumbnails.forget(id) }
            persist()
            let names = expired.map(\.fileName)
            Task.detached(priority: .utility) { for name in names { try? files.remove(name) } }
        }
        scheduleGraceCleanup()
    }

    /// One sleep until the next dragged-out file is due, never a loop.
    private func scheduleGraceCleanup() {
        graceTimer?.cancel()
        graceTimer = nil
        guard cleanupLoop != nil, let deadline = ShelfCleanup.nextGraceDeadline(entries) else { return }
        let delay = max(1, deadline.timeIntervalSinceNow)
        graceTimer = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(60))) != nil else { return }
            self?.cleanUp()
        }
    }

    // MARK: Adding

    /// Takes a drop. Returns false when nothing in it can go on the shelf. Items already on the shelf are ignored, so
    /// dragging a tile back onto the module does nothing.
    @discardableResult
    func add(_ providers: [NSItemProvider]) -> Bool {
        // A drag that started on the shelf and came back is refused, so it doesn't count as dragged out.
        guard dragSource.session == nil else { return false }
        guard providers.contains(where: { provider in Self.droppedTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) } })
        else { return false }
        Task {
            guard let files = await ready() else { return }
            var added = 0
            for provider in providers {
                guard let drop = await Self.resolve(provider, files: files) else { continue }
                add(drop, files: files)
                added += 1
            }
            if added == 0 { show("That can’t go on the shelf. Try dragging it from Finder.", error: true) }
        }
        return true
    }

    /// Adds files picked in an open panel.
    func add(urls: [URL]) {
        Task {
            guard let files = await ready() else { return }
            for url in urls { add(.file(url), files: files) }
        }
    }

    /// Shows an open panel for files and folders to copy onto the shelf.
    func chooseFiles() {
        controller?.show(module: .shelf, pinned: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Shelf"
        panel.message = "Choose files or folders to copy onto the shelf."
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in self?.add(urls: urls) }
        }
    }

    private func add(_ drop: ShelfDrop, files: ShelfFiles) {
        switch drop {
        case .file(let url):
            let itemsPath = files.items.resolvingSymlinksInPath().path(percentEncoded: false)
            guard !url.resolvingSymlinksInPath().path(percentEncoded: false).hasPrefix(itemsPath) else { return }
            copy(url, files: files)
        case let .staged(url, name, kind):
            run(title: name, kind: kind) { _ in
                try files.adopt(url, as: name, existing: [])
            }
        case let .link(url, title):
            let name = ShelfNaming.linkFileName(for: url, title: title)
            run(title: name, kind: .link) { _ in
                try files.write(ShelfNaming.weblocData(for: url), as: name, existing: [])
            }
        case .text(let text):
            let name = ShelfNaming.textFileName(for: text)
            run(title: name, kind: .text) { _ in
                try files.write(Data(text.utf8), as: name, existing: [])
            }
        }
    }

    /// Copies a file or folder onto the shelf, refusing it above 4 GB and showing progress when it's large.
    private func copy(_ source: URL, files: ShelfFiles) {
        let id = UUID()
        let name = source.lastPathComponent
        operations.append(ShelfOperation(id: id, title: name))
        let report: @Sendable (Int64?, Int64) -> Void = { [weak self] total, completed in
            Task { @MainActor in self?.progress(id, total: total, completed: completed) }
        }
        let job = Task.detached(priority: .userInitiated) { () throws -> ShelfEntry? in
            try Self.copyJob(source, name: name, files: files, report: report)
        }
        track(id, job: job, failure: "“\(name)” couldn’t be copied onto the shelf.")
    }

    /// The file work of ``copy(_:files:)``, off the main actor.
    nonisolated private static func copyJob(_ source: URL, name: String, files: ShelfFiles,
                                            report: @escaping @Sendable (Int64?, Int64) -> Void) throws -> ShelfEntry {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let size = ShelfFiles.byteCount(of: source, limit: ShelfLimit.maximumBytes + 1)
        if case .tooLarge(let text) = ShelfLimit.check(name: name, byteCount: size) {
            throw ShelfStoreError.refused(text)
        }
        let large = size >= ShelfLimit.progressThreshold
        if large { report(size, 0) }
        let progress: (@Sendable (Int64) -> Void)?
        if large { progress = { @Sendable completed in report(size, completed) } } else { progress = nil }
        let stored = try files.copy(source, as: name, existing: [], progress: progress)
        let values = try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey])
        let kind: ShelfItemKind
        if values?.isDirectory == true, values?.isPackage != true { kind = .folder }
        else if values?.contentType?.conforms(to: .image) == true { kind = .image }
        else { kind = ShelfItemKind.inferred(fileName: stored, isDirectory: false) }
        return ShelfEntry(fileName: stored, kind: kind, added: .now, byteCount: size)
    }

    // MARK: Actions

    /// Converts each image to `format`, skipping those already in it.
    func convert(_ items: [ShelfItem], to format: ShelfImageFormat) {
        guard let files else { return }
        for item in items where item.isImage && !Self.isAlready(item, format) {
            let name = ShelfNaming.replacingExtension(of: item.entry.fileName, with: format.fileExtension)
            let source = item.url
            run(title: name, kind: .image, scratch: format.fileExtension) { scratch in
                try ShelfConversion.convert(source, to: format, destination: scratch)
                return try files.adopt(scratch, as: name, existing: [])
            }
        }
    }

    static func isAlready(_ item: ShelfItem, _ format: ShelfImageFormat) -> Bool {
        UTType(filenameExtension: item.url.pathExtension)?.conforms(to: format.type) == true
    }

    /// One PDF of the images, in shelf order.
    func makePDF(_ items: [ShelfItem]) {
        guard let files else { return }
        let images = items.filter(\.isImage)
        guard let first = images.first else { return }
        let name = images.count == 1 ? ShelfNaming.replacingExtension(of: first.entry.fileName, with: "pdf") : "Images.pdf"
        let sources = images.map(\.url)
        run(title: name, kind: .file, scratch: "pdf") { scratch in
            try ShelfConversion.makePDF(from: sources, destination: scratch)
            return try files.adopt(scratch, as: name, existing: [])
        }
    }

    func compress(_ items: [ShelfItem]) {
        guard let files, let first = items.first else { return }
        let base = items.count == 1 ? (first.entry.fileName as NSString).deletingPathExtension : "Archive"
        let sources = items.map(\.url)
        run(title: base + ".zip", kind: .file, scratch: "zip") { scratch in
            try ShelfConversion.zip(sources, name: ShelfNaming.sanitized(base), work: files.work, destination: scratch)
            return try files.adopt(scratch, as: base + ".zip", existing: [])
        }
    }

    func removeBackground(_ items: [ShelfItem]) {
        guard let files else { return }
        for item in items where item.isImage {
            let name = (item.entry.fileName as NSString).deletingPathExtension + " cutout.png"
            let source = item.url
            run(title: name, kind: .image, scratch: "png") { scratch in
                try ShelfConversion.removeBackground(source, destination: scratch)
                return try files.adopt(scratch, as: name, existing: [])
            }
        }
    }

    func cancel(_ id: UUID) { cancellers[id]?() }

    /// Runs file work off the main actor as a cancellable operation and puts the file it returns on the shelf.
    private func run(title: String, kind: ShelfItemKind, scratch ext: String = "tmp",
                     _ work: @escaping @Sendable (URL) throws -> String) {
        guard let files else { return }
        let id = UUID()
        operations.append(ShelfOperation(id: id, title: title))
        let job = Task.detached(priority: .userInitiated) { () throws -> ShelfEntry? in
            let scratch = files.scratch(extension: ext)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try Task.checkCancellation()
            let stored = try work(scratch)
            let size = ShelfFiles.byteCount(of: files.url(for: stored))
            return ShelfEntry(fileName: stored, kind: kind, added: .now, byteCount: size)
        }
        track(id, job: job, failure: "“\(title)” couldn’t be made.")
    }

    private func track(_ id: UUID, job: Task<ShelfEntry?, any Error>, failure: String) {
        cancellers[id] = { job.cancel() }
        Task {
            defer {
                cancellers[id] = nil
                operations.removeAll { $0.id == id }
            }
            do {
                guard let entry = try await job.value else { return }
                entries.insert(entry, at: 0)
                persist()
            } catch is CancellationError {
            } catch ShelfStoreError.refused(let text) {
                show(text, error: true)
            } catch let error as ShelfConversionError {
                show(error.errorDescription ?? failure, error: true)
            } catch {
                show(failure, error: true)
            }
        }
    }

    private func progress(_ id: UUID, total: Int64?, completed: Int64) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        operations[index].total = total
        operations[index].completed = completed
    }

    func show(_ text: String, error: Bool) {
        message = ShelfMessage(text: text, isError: error)
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Loading and saving

    /// The shelf folder, prepared and loaded once.
    private func ready() async -> ShelfFiles? {
        if let files { return files }
        if loading == nil {
            loading = Task {
                do {
                    let files = try ShelfFiles.standard()
                    let index = try await Task.detached(priority: .userInitiated) {
                        try files.prepare()
                        return files.loadIndex()
                    }.value
                    self.files = files
                    entries = index.items
                    loaded = true
                    persist()
                    return files
                } catch {
                    loaded = true
                    show("The shelf folder couldn’t be opened.", error: true)
                    loading = nil
                    return nil
                }
            }
        }
        return await loading?.value
    }

    /// Saves the index off the main actor. Saves run in order, each after the previous one.
    private func persist() {
        guard let files, !previewing else { return }
        let index = ShelfIndex(items: entries)
        let previous = saving
        saving = Task.detached(priority: .utility) {
            await previous?.value
            try? files.save(index)
        }
    }

    // MARK: Using items

    /// Quick Look for `items`, starting at the first. Pins the shelf open so it stays while the preview shows.
    func quickLook(_ items: [ShelfItem]) {
        guard !items.isEmpty else { return }
        quickLook.urls = items.map(\.url)
        controller?.show(module: .shelf, pinned: true)
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.reloadData()
            return
        }
        if let anchor, let window = anchor.window {
            anchor.previousResponder = window.firstResponder
            window.makeFirstResponder(anchor)
        }
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        // The notch panel can't become main, so if Quick Look didn't find the anchor in the responder chain, feed it
        // directly.
        if panel.dataSource == nil {
            beginQuickLook(panel)
            panel.reloadData()
        }
    }

    /// Called by the anchor view when Quick Look asks it to take control.
    fileprivate func beginQuickLook(_ panel: QLPreviewPanel) {
        panel.dataSource = quickLook
        panel.delegate = quickLook
        panel.currentPreviewItemIndex = 0
    }

    fileprivate func endQuickLook(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    var quickLookVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func closeQuickLook() { if quickLookVisible { QLPreviewPanel.shared().orderOut(nil) } }

    func reveal(_ items: [ShelfItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    func open(_ items: [ShelfItem]) {
        for item in items { NSWorkspace.shared.open(item.url) }
    }

    /// Puts the items on the clipboard as file URLs. A single text item or link also carries its text or address, so
    /// it pastes into text fields too.
    func copyToPasteboard(_ items: [ShelfItem]) {
        guard !items.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if items.count == 1, let item = items.first, item.entry.kind == .text || item.entry.kind == .link {
            let entry = NSPasteboardItem()
            entry.setString(item.url.absoluteString, forType: .fileURL)
            if item.entry.kind == .text, let text = try? String(contentsOf: item.url, encoding: .utf8) {
                entry.setString(text, forType: .string)
            } else if let link = Self.linkURL(in: item.url) {
                entry.setString(link.absoluteString, forType: .URL)
                entry.setString(link.absoluteString, forType: .string)
            }
            pasteboard.writeObjects([entry])
        } else {
            pasteboard.writeObjects(items.map { $0.url as NSURL })
        }
        show(items.count == 1 ? "Copied “\(items[0].name)”." : "Copied \(items.count) items.", error: false)
    }

    private static func linkURL(in webloc: URL) -> URL? {
        guard let data = try? Data(contentsOf: webloc),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let string = plist["URL"] as? String else { return nil }
        return URL(string: string)
    }

    /// The system share menu for the items, shown below `view`.
    func share(_ items: [ShelfItem], from view: NSView?) {
        guard !items.isEmpty, let view = view ?? anchor else { return }
        controller?.show(module: .shelf, pinned: true)
        NSSharingServicePicker(items: items.map(\.url)).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    var airDrop: NSSharingService? { NSSharingService(named: .sendViaAirDrop) }

    func canAirDrop(_ items: [ShelfItem]) -> Bool {
        !items.isEmpty && airDrop?.canPerform(withItems: items.map(\.url)) == true
    }

    func airDrop(_ items: [ShelfItem]) {
        guard let service = airDrop, canAirDrop(items) else { return }
        controller?.show(module: .shelf, pinned: true)
        NSApp.activate()
        service.perform(withItems: items.map(\.url))
    }

    /// Starts an AppKit drag of `items` as file URLs from the current mouse-drag event. Finder, browsers and upload
    /// fields receive real file URLs, and several items drag at once.
    func beginDrag(_ items: [ShelfItem]) {
        guard !items.isEmpty, dragSource.session == nil, let view = anchor,
              let event = NSApp.currentEvent, event.type == .leftMouseDragged, event.window === view.window else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        let dragging = items.prefix(24).enumerated().map { offset, item in
            let entry = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            let image = thumbnails.cached(item.id) ?? NSWorkspace.shared.icon(forFile: item.url.path(percentEncoded: false))
            let side: CGFloat = 48
            let shift = CGFloat(offset) * 4
            entry.setDraggingFrame(NSRect(x: point.x - side / 2 + shift, y: point.y - side / 2 - shift, width: side, height: side),
                                   contents: image)
            return entry
        }
        dragSource.items = Set(items.map(\.id))
        let session = view.beginDraggingSession(with: Array(dragging), event: event, source: dragSource)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
        dragSource.session = session
    }
}

private enum ShelfStoreError: Error {
    case refused(String)
}

extension ShelfStore {
    /// Reads what a dropped provider holds: a file URL first, then image data (an image dragged from a browser), a
    /// web address, and finally text.
    fileprivate static func resolve(_ provider: NSItemProvider, files: ShelfFiles) async -> ShelfDrop? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await loadURL(provider), url.isFileURL {
            return .file(url)
        }
        if let type = provider.registeredTypeIdentifiers.compactMap(UTType.init).first(where: { $0.conforms(to: .image) }) {
            let ext = type.preferredFilenameExtension ?? "png"
            var name = ShelfNaming.sanitized(provider.suggestedName ?? "Image", fallback: "Image")
            if (name as NSString).pathExtension.isEmpty { name += "." + ext }
            let scratch = files.scratch(extension: ext)
            let copied = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    // The file is deleted when this handler returns, so copy it now.
                    continuation.resume(returning: url.map { (try? FileManager.default.copyItem(at: $0, to: scratch)) != nil } ?? false)
                }
            }
            if copied { return .staged(scratch, name: name, kind: .image) }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = await loadURL(provider), !url.isFileURL {
            return .link(url, title: provider.suggestedName)
        }
        if provider.canLoadObject(ofClass: String.self) {
            let text = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
            }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil {
                    return .link(url, title: nil)
                }
                return .text(text)
            }
        }
        return nil
    }

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }
}

// MARK: Thumbnails

/// QuickLook thumbnails, made on demand for items that are on screen and kept in memory.
@MainActor
final class ShelfThumbnails {
    private let cache = NSCache<NSUUID, NSImage>()

    init() { cache.countLimit = 120 }

    func cached(_ id: UUID) -> NSImage? { cache.object(forKey: id as NSUUID) }

    func forget(_ id: UUID) { cache.removeObject(forKey: id as NSUUID) }

    func thumbnail(for item: ShelfItem, side: CGFloat, scale: CGFloat) async -> NSImage? {
        if let image = cached(item.id) { return image }
        guard FileManager.default.fileExists(atPath: item.url.path(percentEncoded: false)) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: side, height: side),
                                                   scale: scale, representationTypes: .all)
        let image: CGImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
        guard let image else { return nil }
        let result = NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) / scale,
                                                          height: CGFloat(image.height) / scale))
        cache.setObject(result, forKey: item.id as NSUUID)
        return result
    }
}

// MARK: AppKit bridges

/// The dragging source for items leaving the shelf. Copy only, so Finder never moves a file out of the shelf folder.
@MainActor
private final class ShelfDragSource: NSObject, NSDraggingSource {
    weak var store: ShelfStore?
    var session: NSDraggingSession?
    var items: Set<UUID> = []

    init(store: ShelfStore) { self.store = store }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let dragged = items
        self.session = nil
        items = []
        // Dropping back on the shelf is refused, so any accepted drop went to another app or window.
        if operation != [] { store?.draggedOut(dragged) }
    }
}

/// Quick Look's data source: the items it was opened with. Arrow keys in the panel move through them.
@MainActor
private final class ShelfQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var store: ShelfStore?
    var urls: [URL] = []

    init(store: ShelfStore) { self.store = store }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let urls = MainActor.assumeIsolated { self.urls }
        return urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}

/// An empty view behind the Shelf module. It anchors drags and the share picker, and takes Quick Look control
/// through the responder chain while a preview shows, then hands first responder back.
final class ShelfAnchorView: NSView {
    weak var store: ShelfStore?
    weak var previousResponder: NSResponder?

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // QuickLookUI declares these on NSObject without an actor; AppKit calls them on the main thread.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { store != nil }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { if let panel { store?.beginQuickLook(panel) } }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            if let panel { store?.endQuickLook(panel) }
            if let previousResponder, window?.firstResponder === self { window?.makeFirstResponder(previousResponder) }
            previousResponder = nil
        }
    }

    // Space in the preview closes it, as in Finder; other keys go back to the shelf's keyboard handling.
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { store?.closeQuickLook() } else { super.keyDown(with: event) }
    }
}

struct ShelfAnchor: NSViewRepresentable {
    let store: ShelfStore

    func makeNSView(context: Context) -> ShelfAnchorView {
        let view = ShelfAnchorView()
        view.store = store
        store.anchor = view
        return view
    }

    func updateNSView(_ view: ShelfAnchorView, context: Context) {
        view.store = store
        store.anchor = view
    }
}

/// Captures a SwiftUI control's backing view, to anchor a share picker under it.
struct ShelfViewCapture: NSViewRepresentable {
    let capture: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ShelfPassthroughView()
        DispatchQueue.main.async { capture(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private final class ShelfPassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: Closed-tab activity

/// A tray symbol and the item count on the closed tab while the shelf holds items. Ambient, 72 points, opens Shelf.
/// Governed by **Show item count on the closed tab**.
@MainActor
final class ShelfActivityProvider: NotchActivityProvider {
    let providerID = "eave.shelf"
    private let shelf: ShelfStore

    init(shelf: ShelfStore) { self.shelf = shelf }

    var activities: [NotchActivity] {
        let count = shelf.count
        guard shelf.preferences.showActivity, count > 0 else { return [] }
        let label = count == 1 ? "1 item on the shelf" : "\(count.formatted()) items on the shelf"
        return [NotchActivity(id: "items", priority: .ambient, width: .short,
                              leading: .badge("tray.full.fill"), trailing: .text(count.formatted()),
                              compactTrailing: .text(count > 99 ? "99+" : count.formatted()),
                              detail: "on the shelf", accessibilityLabel: label, module: .shelf,
                              updated: shelf.latestAdded ?? .distantPast)]
    }
}

// MARK: Preferences and settings

/// Shelf preferences, stored under "notch.shelf.<name>" in UserDefaults.standard.
@Observable @MainActor
final class NotchShelfPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    var retention = UserDefaults.standard.string(forKey: "notch.shelf.retention").flatMap(ShelfRetention.init(rawValue:))
        ?? .standard { didSet { defaults.set(retention.rawValue, forKey: "notch.shelf.retention") } }
    var removeAfterDragOut = UserDefaults.standard.bool(forKey: "notch.shelf.removeAfterDragOut") {
        didSet { defaults.set(removeAfterDragOut, forKey: "notch.shelf.removeAfterDragOut") }
    }
    var showActivity = UserDefaults.standard.object(forKey: "notch.shelf.showActivity") as? Bool ?? true {
        didSet { defaults.set(showActivity, forKey: "notch.shelf.showActivity") }
    }

    init() {}
}

/// Settings → Notch → Shelf.
struct NotchShelfSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?

    var body: some View {
        @Bindable var shelf = settings.shelf
        Section("Shelf") {
            Picker("Keep unpinned items for", selection: $shelf.retention) {
                ForEach(ShelfRetention.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: shelf.retention) { controller?.shelf.cleanUp() }
            Toggle("Remove items after dragging them out", isOn: $shelf.removeAfterDragOut)
            Toggle("Show item count on the closed tab", isOn: $shelf.showActivity)
            Text("Shelf keeps copies of what you drop, in Eave’s own folder, which isn’t backed up. Pinned items stay until you remove them. Items over 4 GB aren’t accepted.")
                .font(JFont.caption).foregroundStyle(.secondary)
            if let shelf = controller?.shelf {
                HStack {
                    Button("Show Shelf Folder") {
                        if let folder = shelf.folderURL { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    }
                    .disabled(shelf.folderURL == nil)
                    Button("Remove Unpinned Items", role: .destructive) { shelf.removeUnpinned() }
                        .disabled(shelf.items.allSatisfy(\.entry.pinned))
                }
            }
        }
    }
}
