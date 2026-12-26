import AppKit
import EaveDomain
import SwiftUI

// Owner: clipboard and notes stream (Eave 2.6 · Notch Platform). The Clipboard module: recent clipboard history from
// ClipboardHistory.swift. Privacy rules: docs/adr/0018-clipboard-history.md. The eyedropper samples a color on screen
// with NSColorSampler (no Screen Recording permission) and copies its hex; normal capture then adds it to history.

extension NotchModuleLayout {
    static let clipboard = NotchModuleLayout(naturalSize: CGSize(width: 460, height: 240))
}

struct NotchClipboardModule: View {
    let controller: NotchController
    let nowPlaying: Bool
    @State private var query = ""
    @State private var selection: UUID?
    @State private var notice: String?
    @State private var noticeToken = 0
    @State private var confirmingClear = false
    /// Held while the system color sampler is showing.
    @State private var sampler: NSColorSampler?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var history: ClipboardHistory { controller.clipboard }
    private var preferences: NotchClipboardPreferences { controller.settings.clipboard }
    private var shown: [ClipboardEntry] {
        // Reading `entries` keeps the view observing history changes.
        _ = history.entries
        return history.search(query)
    }

    var body: some View {
        Group {
            if history.status == .off, history.entries.isEmpty {
                introduction
            } else {
                historyView
            }
        }
        .onAppear {
            history.loadIfNeeded()
            history.refreshAccess()
        }
        .onChange(of: searchFocused || listFocused) { _, typing in
            guard !typing else { return }
            // Moving between the search field and the list passes through neither being focused, so wait a beat
            // before handing the keyboard back to the app that was active (ADR 0017).
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                if !searchFocused, !listFocused { controller.releaseInput() }
            }
        }
    }

    // MARK: Off

    private var introduction: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            Label("Clipboard history is off", systemImage: "doc.on.clipboard")
                .font(NotchStyle.sectionHeader).foregroundStyle(.notchPrimary)
            ScrollView {
                Text(ClipboardCopy.explanation(preferences.retention))
                    .font(JFont.caption).foregroundStyle(.notchSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                Button("Turn On Clipboard History") { preferences.enabled = true }
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .help("Starts keeping your copies as described above")
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: History

    private var historyView: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            header
            banner
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(shown) { entry in row(entry) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay { emptyState }
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
                .onKeyPress(.downArrow) { move(1, proxy); return .handled }
                .onKeyPress(.return) { copySelected(); return .handled }
                .onKeyPress(.space) { copySelected(); return .handled }
                .onChange(of: query) { _, _ in selection = shown.first?.id }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Clipboard history")
        }
        .background {
            // ⌘F searches.
            Button("Search Clipboard History") { focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onAppear { if selection == nil { selection = shown.first?.id } }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear All Items", role: .destructive) { history.clearAll() }
        } message: {
            Text("This removes every item, including pinned ones.")
        }
    }

    private var header: some View {
        HStack(spacing: JSpace.s) {
            Text("Clipboard").font(NotchStyle.sectionHeader).foregroundStyle(.notchPrimary)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: JSpace.xs) {
                Image(systemName: "magnifyingglass").foregroundStyle(.notchSecondary).accessibilityHidden(true)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit(copySelected)
                    .onKeyPress(.downArrow) { listFocused = true; move(0, nil); return .handled }
                    .accessibilityLabel("Search clipboard history")
                    .accessibilityHint("Searches text, links, file names and text in images")
            }
            .font(JFont.secondary)
            .padding(.horizontal, JSpace.s).padding(.vertical, 4)
            .background(.notchField, in: .rect(cornerRadius: 8, style: .continuous))
            .frame(maxWidth: 200)
            Spacer(minLength: 0)
            if let notice {
                Text(notice)
                    .font(JFont.caption.weight(.semibold))
                    .foregroundStyle(JColor.complete)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Button(action: pickColor) { Image(systemName: "eyedropper") }
                .buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                .disabled(sampler != nil)
                .accessibilityLabel("Pick a color from the screen")
                .help("Pick a color from the screen and copy its hex value")
            Menu {
                Button("Clear History…", role: .destructive) { confirmingClear = true }
                    .disabled(history.entries.isEmpty)
                Toggle("Show “Copied” in the closed notch", isOn: Binding(
                    get: { preferences.showsCopiedActivity }, set: { preferences.showsCopiedActivity = $0 }))
                Divider()
                if preferences.enabled {
                    Button("Turn Off Clipboard History") { preferences.enabled = false }
                } else {
                    Button("Turn On Clipboard History") { preferences.enabled = true }
                }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Clipboard options")
                .padding(.trailing, 14)
        }
        .animation(JMotion.standard(reduceMotion), value: notice)
    }

    @ViewBuilder private var banner: some View {
        switch history.status {
        case .needsAccess(let behavior):
            HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
                Image(systemName: "pause.circle.fill").foregroundStyle(JColor.attention).accessibilityHidden(true)
                Text("Paused. Allow Eave in Paste from Other Apps.")
                    .font(JFont.caption).foregroundStyle(.notchPrimary).lineLimit(2)
                    .help(ClipboardCopy.access)
                Spacer(minLength: 0)
                if behavior == .default, !history.askedForAccess {
                    Button("Ask macOS") { history.askForAccess() }
                        .buttonStyle(NotchPillButtonStyle())
                        .help("Reads the clipboard once so macOS asks, then lists Eave in Paste from Other Apps.")
                }
                Button("Open Settings") { history.openPrivacySettings() }
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .help(ClipboardCopy.access)
            }
            .padding(.vertical, 6).padding(.horizontal, JSpace.s)
            .notchCard(radius: NotchStyle.rowRadius)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Clipboard capture is paused. " + ClipboardCopy.access)
        case .off:
            HStack(spacing: JSpace.s) {
                Image(systemName: "pause.circle").foregroundStyle(.notchSecondary).accessibilityHidden(true)
                Text("Clipboard history is off. Saved items stay until they expire.").font(JFont.caption)
                    .foregroundStyle(.notchPrimary)
                Spacer(minLength: 0)
                Button("Turn On") { preferences.enabled = true }.buttonStyle(NotchPillButtonStyle())
            }
        case .idle, .capturing:
            if let problem = history.problem {
                Text(problem).font(JFont.caption).foregroundStyle(.notchSecondary)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if shown.isEmpty {
            Text(query.isEmpty ? "Copy something and it appears here." : "No items match “\(query)”.")
                .font(JFont.secondary).foregroundStyle(.notchSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Rows

    private func row(_ entry: ClipboardEntry) -> some View {
        let selected = selection == entry.id
        return HStack(spacing: JSpace.s) {
            Button { selection = entry.id; copy(entry) } label: {
                HStack(spacing: JSpace.s) {
                    ClipboardEntryIcon(entry: entry, history: history)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.summary).font(.system(size: 13)).foregroundStyle(.notchPrimary)
                            .lineLimit(1).truncationMode(.tail)
                        Text(caption(entry)).font(.system(size: 10)).foregroundStyle(.notchSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if entry.pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.notchSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Copy")
            Menu { actions(entry) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(NotchIconButtonStyle.quiet(size: 24))
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(entry.summary)")
        }
        .padding(.vertical, 6).padding(.leading, JSpace.s).padding(.trailing, 4)
        .notchCard(hoverable: true, selected: selected && listFocused)
        .overlay {
            // Selected while the list isn't focused: a quieter accent edge, so selection never relies on focus.
            if selected, !listFocused {
                RoundedRectangle(cornerRadius: NotchStyle.cardRadius, style: .continuous)
                    .strokeBorder(JColor.accent.opacity(0.6), lineWidth: 1).allowsHitTesting(false)
            }
        }
        .contextMenu { actions(entry) }
        .id(entry.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(entry))
        .accessibilityHint("Copies the item")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { copy(entry) }
        .accessibilityAction(named: entry.pinned ? "Unpin" : "Pin") { history.setPinned(!entry.pinned, for: entry.id) }
        .accessibilityAction(named: "Delete") { delete(entry) }
    }

    @ViewBuilder private func actions(_ entry: ClipboardEntry) -> some View {
        Button("Copy", systemImage: "doc.on.doc") { copy(entry) }
        switch entry.detection {
        case .link(let url):
            Button("Open Link", systemImage: "safari") { NSWorkspace.shared.open(url) }
        case .email(let address):
            if let mail = URL(string: "mailto:" + (address.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? address)) {
                Button("New Email", systemImage: "envelope") { NSWorkspace.shared.open(mail) }
            }
        case .color, .plain: EmptyView()
        }
        switch entry.content {
        case .text(let text):
            if entry.detection != .plain {
                Button("Copy as Plain Text", systemImage: "textformat") { copy(entry, as: .plainText) }
            }
            NotchAddTaskButton(handoff: history.tasks, text: text) { show($0) }
        case .color:
            Button("Copy Hex Value", systemImage: "number") { copy(entry, as: .plainText) }
        case .files(let files):
            Button("Copy Path", systemImage: "folder") { copy(entry, as: .plainText) }
            if files.count == 1 {
                Button("Show in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: files[0].path)])
                }
            }
        case .image(let image):
            if let text = image.recognizedText {
                if !text.isEmpty {
                    Button("Copy Text from Image", systemImage: "text.viewfinder") { copy(entry, as: .recognizedText) }
                    NotchAddTaskButton(handoff: history.tasks, text: text) { show($0) }
                }
            } else {
                Button("Recognizing Text…", systemImage: "text.viewfinder") {}.disabled(true)
            }
        }
        Divider()
        Button(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin") {
            history.setPinned(!entry.pinned, for: entry.id)
        }
        Button("Delete", systemImage: "trash", role: .destructive) { delete(entry) }
    }

    private func caption(_ entry: ClipboardEntry) -> String {
        let kind: String = switch (entry.content, entry.detection) {
        case (_, .link): "Link"
        case (_, .email): "Email address"
        case (_, .color): "Color"
        case (.text(let text), _): text.count > 80 ? "\(text.count.formatted()) characters" : "Text"
        case (.image(let image), _): "Image, \(image.width) × \(image.height)"
        case (.files(let files), _): files.count == 1 ? files[0].path : "\(files.count) files"
        case (.color, _): "Color"
        }
        return kind + " · " + entry.captured.formatted(.relative(presentation: .named))
    }

    private func accessibilityLabel(_ entry: ClipboardEntry) -> String {
        var parts = [caption(entry), entry.summary]
        if entry.pinned { parts.insert("Pinned", at: 0) }
        return parts.joined(separator: ", ")
    }

    // MARK: Actions

    private func copy(_ entry: ClipboardEntry, as form: ClipboardHistory.CopyForm = .original) {
        if history.copy(entry, as: form) {
            show("Copied — press ⌘V", announce: "Copied. Press Command V to paste.")
        } else {
            show("Couldn’t copy that item")
        }
    }

    /// Shows the system color sampler. The picked color goes to the pasteboard as its hex string and as a color, the
    /// same way a copy from any app does, so clipboard history captures it (when it's on) with a swatch.
    private func pickColor() {
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { picked in
            let picked = picked.flatMap { $0.usingColorSpace(.sRGB) }
                .map { (red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent) }
            Task { @MainActor in
                self.sampler = nil
                guard let picked else { return }
                let hex = ClipboardColor(red: picked.red, green: picked.green, blue: picked.blue).hex
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.writeObjects([NSColor(srgbRed: picked.red, green: picked.green, blue: picked.blue, alpha: 1)])
                pasteboard.setString(hex, forType: .string)
                show("Copied \(hex)", announce: "Copied color \(hex). Press Command V to paste.")
            }
        }
    }

    private func delete(_ entry: ClipboardEntry) {
        let index = shown.firstIndex { $0.id == entry.id }
        history.delete(entry.id)
        if selection == entry.id {
            let remaining = shown
            selection = index.flatMap { remaining.indices.contains($0) ? remaining[$0].id : remaining.last?.id }
        }
    }

    private func copySelected() {
        guard let entry = shown.first(where: { $0.id == selection }) ?? shown.first else { return }
        selection = entry.id
        copy(entry)
    }

    private func move(_ delta: Int, _ proxy: ScrollViewProxy?) {
        let items = shown
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selection }
        let next = current.map { min(items.count - 1, max(0, $0 + delta)) } ?? 0
        selection = items[next].id
        withAnimation(JMotion.standard(reduceMotion)) { proxy?.scrollTo(items[next].id) }
    }

    private func focusSearch() {
        controller.focusInput()
        searchFocused = true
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

/// A row's leading glyph: an image thumbnail, a color swatch, or a symbol for the kind.
private struct ClipboardEntryIcon: View {
    let entry: ClipboardEntry
    let history: ClipboardHistory
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            switch (entry.content, entry.detection) {
            case (.image, _):
                if let image = history.thumbnail(for: entry.id) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(.rect(cornerRadius: 6, style: .continuous))
                } else {
                    symbol("photo")
                }
            case (_, .color(let color)):
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(contrast == .increased ? AnyShapeStyle(NotchTone.notchPrimary)
                                                                 : AnyShapeStyle(NotchTone.notchHairline), lineWidth: 1)
                    }
                    .padding(2)
            case (_, .link): symbol("link")
            case (_, .email): symbol("envelope")
            case (.files(let files), _): symbol(files.count == 1 ? "doc" : "doc.on.doc")
            default: symbol("text.alignleft")
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    /// A kind glyph on a small rounded chip.
    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .medium)).foregroundStyle(.notchSecondary)
            .frame(width: 28, height: 28)
            .background(.notchField, in: .rect(cornerRadius: 6, style: .continuous))
    }
}
