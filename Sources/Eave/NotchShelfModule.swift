import AppKit
import EaveDomain
import EavePlatform
import SwiftUI
import UniformTypeIdentifiers

// Owner: shelf stream (Eave 2.6 · Notch Platform). The Shelf module: files and text dropped on the notch, kept in
// ShelfStore.swift. The whole module is the drop target from the moment it appears, including while a drag opens it
// as a preview (`NotchInteraction.fileDragEntered()`).

extension NotchModuleLayout {
    static let shelf = NotchModuleLayout(naturalSize: CGSize(width: 500, height: 200))
}

struct NotchShelfModule: View {
    let controller: NotchController
    let nowPlaying: Bool
    @State private var targeted = false
    @State private var lastClicked: UUID?
    @State private var shareAnchor: NSView?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var shelf: ShelfStore { controller.shelf }
    private var animation: Animation? { JMotion.standard(reduceMotion || !controller.settings.animated) }

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            header
            Group { if shelf.items.isEmpty { emptyState } else { tiles } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { dropZone }
                .overlay { if targeted { dropHighlight } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(.rect)
        .background { ShelfAnchor(store: shelf) }
        .onDrop(of: ShelfStore.droppedTypes, isTargeted: $targeted) { shelf.add($0) }
        .animation(animation, value: shelf.items.map(\.id))
        .animation(animation, value: targeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shelf")
        .accessibilityHint("Drop files, images, text or links here to keep a copy.")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: JSpace.s) {
            Text("Shelf").font(NotchStyle.sectionHeader).foregroundStyle(.notchPrimary)
                .accessibilityAddTraits(.isHeader)
            if !shelf.items.isEmpty {
                Text(shelf.selection.isEmpty ? shelf.items.count.formatted() : "\(shelf.selection.count) of \(shelf.items.count)")
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                    .accessibilityLabel(shelf.selection.isEmpty ? "\(shelf.items.count) items"
                                                                : "\(shelf.selection.count) of \(shelf.items.count) selected")
            }
            status
            Spacer(minLength: 0)
            toolbar.layoutPriority(1)
        }
        .frame(height: 26)
    }

    /// The newest operation, or the latest message.
    @ViewBuilder private var status: some View {
        if let operation = shelf.operations.last {
            HStack(spacing: JSpace.xs) {
                if let fraction = operation.fraction {
                    ProgressView(value: fraction).progressViewStyle(.linear).frame(width: 64)
                        .accessibilityLabel("Copying \(operation.title)")
                } else {
                    ProgressView().controlSize(.mini).accessibilityLabel("Working on \(operation.title)")
                }
                Text(shelf.operations.count > 1 ? "\(operation.title) +\(shelf.operations.count - 1)" : operation.title)
                    .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1).truncationMode(.middle)
                Button { shelf.cancel(operation.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 20))
                    .accessibilityLabel("Cancel \(operation.title)").help("Cancel")
            }
        } else if let message = shelf.message {
            HStack(spacing: JSpace.xs) {
                Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(message.isError ? JColor.attention : JColor.complete)
                    .accessibilityHidden(true)
                Text(message.text).font(JFont.caption).foregroundStyle(.notchPrimary).lineLimit(1).truncationMode(.middle).help(message.text)
            }
            .accessibilityElement(children: .combine)
            .onTapGesture { shelf.message = nil }
            .task(id: message.id) {
                guard (try? await Task.sleep(for: .seconds(message.isError ? 8 : 3))) != nil else { return }
                if shelf.message?.id == message.id { shelf.message = nil }
            }
        }
    }

    private var toolbar: some View {
        let items = shelf.actionItems
        return HStack(spacing: 2) {
            Button { shelf.chooseFiles() } label: { Label("Add Files…", systemImage: "plus") }
                .help("Add files or folders")
            if !items.isEmpty {
                Button { shelf.quickLook(items) } label: { Label("Quick Look", systemImage: "eye") }
                    .help("Quick Look (Space)")
                Button { shelf.share(items, from: shareAnchor) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .background { ShelfViewCapture { shareAnchor = $0 } }
                    .help("Share")
                Button { shelf.airDrop(items) } label: { Label("AirDrop", systemImage: "dot.radiowaves.left.and.right") }
                    .disabled(!shelf.canAirDrop(items))
                    .help("AirDrop")
                Menu {
                    ShelfActions(shelf: shelf, items: items, includesQuickLook: false)
                } label: { Label("More Actions", systemImage: "ellipsis.circle") }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .help("Convert, combine, compress and more")
            }
        }
        .buttonStyle(NotchIconButtonStyle.quiet(size: 26))
        .labelStyle(.iconOnly)
    }

    // MARK: Items

    private var tiles: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: JSpace.s) {
                    ForEach(shelf.items) { item in
                        ShelfTile(item: item, selected: shelf.selection.contains(item.id), shelf: shelf)
                            .id(item.id)
                            .onTapGesture { click(item) }
                            .gesture(DragGesture(minimumDistance: 4).onChanged { _ in shelf.beginDrag(dragged(item)) })
                            .contextMenu { ShelfActions(shelf: shelf, items: targets(item), includesQuickLook: true) }
                            .accessibilityAction { select(item) }
                            .accessibilityActions { ShelfActions(shelf: shelf, items: [item], includesQuickLook: true) }
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, JSpace.s).padding(.vertical, 4)
            }
            .scrollIndicators(.automatic)
            // Keyboard focus sits on the item strip, not the whole module, so the toolbar buttons don't all read as
            // focused. The panel takes key focus when the shelf is pinned open.
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
            .onAppear { focused = true }
            .background { Color.clear.contentShape(.rect).onTapGesture { shelf.selection = [] } }
            .onChange(of: lastClicked) { _, id in
                guard let id else { return }
                withAnimation(animation) { proxy.scrollTo(id) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .regular))
                .symbolRenderingMode(.hierarchical).foregroundStyle(.notchSecondary).accessibilityHidden(true)
            Text("Drop files, images, text or links")
                .font(.system(.title3, design: .rounded, weight: .medium)).foregroundStyle(.notchSecondary)
            Text(shelf.preferences.retention == .never ? "Copies stay until you remove them."
                 : "Copies stay \(shelf.preferences.retention.title) unless pinned.")
                .font(JFont.caption).foregroundStyle(.notchTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// The whole item area is a dashed rounded drop zone, like a tray.
    private var dropZone: some View {
        RoundedRectangle(cornerRadius: NotchStyle.panelRadius, style: .continuous)
            .strokeBorder(.notchHairline, style: NotchStyle.dash(contrast))
            .allowsHitTesting(false)
    }

    private var dropHighlight: some View {
        let shape = RoundedRectangle(cornerRadius: NotchStyle.panelRadius, style: .continuous)
        return shape.fill(JColor.accent.opacity(contrast == .increased ? 0.3 : 0.14))
            .overlay {
                shape.strokeBorder(JColor.accent.opacity(contrast == .increased ? 1 : 0.9),
                                   style: StrokeStyle(lineWidth: contrast == .increased ? 3 : 2, lineCap: .round,
                                                      dash: [6, 5]))
            }
            .overlay {
                Label("Drop to copy onto the shelf", systemImage: "tray.and.arrow.down.fill")
                    .font(.system(.headline, design: .rounded)).foregroundStyle(JColor.accent)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    // MARK: Selection and keys

    /// Click selects, Command-click toggles, Shift-click extends, and a double-click opens Quick Look.
    private func click(_ item: ShelfItem) {
        focused = true
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags ?? []
        if (event?.clickCount ?? 1) >= 2 {
            shelf.selection = [item.id]
            shelf.quickLook([item])
        } else if flags.contains(.command) {
            if shelf.selection.contains(item.id) { shelf.selection.remove(item.id) } else { shelf.selection.insert(item.id) }
        } else if flags.contains(.shift), let lastClicked, let range = range(from: lastClicked, to: item.id) {
            shelf.selection.formUnion(range)
        } else {
            shelf.selection = [item.id]
        }
        lastClicked = item.id
    }

    private func select(_ item: ShelfItem) {
        if shelf.selection.contains(item.id) { shelf.selection.remove(item.id) } else { shelf.selection.insert(item.id) }
    }

    private func range(from start: UUID, to end: UUID) -> Set<UUID>? {
        let ids = shelf.items.map(\.id)
        guard let a = ids.firstIndex(of: start), let b = ids.firstIndex(of: end) else { return nil }
        return Set(ids[min(a, b)...max(a, b)])
    }

    /// A drag carries the whole selection when it starts on a selected item, otherwise just that item.
    private func dragged(_ item: ShelfItem) -> [ShelfItem] {
        shelf.selection.contains(item.id) ? shelf.selectedItems : [item]
    }

    /// The context menu acts on the selection when opened on a selected item.
    private func targets(_ item: ShelfItem) -> [ShelfItem] {
        shelf.selection.contains(item.id) && shelf.selection.count > 1 ? shelf.selectedItems : [item]
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        let items = shelf.items
        guard !items.isEmpty else { return .ignored }
        switch press.key {
        case .space:
            if shelf.quickLookVisible { shelf.closeQuickLook() }
            else { shelf.quickLook(shelf.selection.isEmpty ? [items[0]] : shelf.selectedItems) }
            return .handled
        case .leftArrow, .rightArrow:
            let ids = items.map(\.id)
            let current = lastClicked.flatMap { ids.firstIndex(of: $0) } ?? (press.key == .leftArrow ? ids.count : -1)
            let next = min(max(0, current + (press.key == .leftArrow ? -1 : 1)), ids.count - 1)
            if press.modifiers.contains(.shift) { shelf.selection.insert(ids[next]) } else { shelf.selection = [ids[next]] }
            lastClicked = ids[next]
            return .handled
        case .delete, .deleteForward:
            guard !shelf.selection.isEmpty else { return .ignored }
            shelf.remove(shelf.selection)
            return .handled
        case .return:
            guard !shelf.selection.isEmpty else { return .ignored }
            shelf.open(shelf.selectedItems)
            return .handled
        default:
            guard press.modifiers.contains(.command) else { return .ignored }
            switch press.characters.lowercased() {
            case "a": shelf.selection = Set(items.map(\.id))
            case "c": shelf.copyToPasteboard(shelf.actionItems)
            default: return .ignored
            }
            return .handled
        }
    }
}

/// One item: its thumbnail, a pin badge and its name.
private struct ShelfTile: View {
    let item: ShelfItem
    let selected: Bool
    let shelf: ShelfStore
    @State private var thumbnail: NSImage?
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    private static let side: CGFloat = 44
    private static let width: CGFloat = 96

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchStyle.cardRadius, style: .continuous)
        VStack(spacing: 4) {
            Group {
                if let thumbnail, item.isImage {
                    Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: Self.side, height: Self.side)
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                } else {
                    Image(nsImage: thumbnail ?? Self.icon(for: item)).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: Self.side, height: Self.side)
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.entry.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Circle().fill(JColor.accent))
                        .offset(x: 5, y: -5)
                }
            }
            Text(item.name)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .foregroundStyle(selected || hovered ? AnyShapeStyle(NotchTone.notchPrimary)
                                                     : AnyShapeStyle(NotchTone.notchSecondary))
        }
        .frame(width: Self.width - 12)
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background {
            if selected {
                shape.fill(JColor.accent.opacity(contrast == .increased ? 0.35 : 0.18))
            } else if hovered {
                shape.fill(.notchHover)
            }
        }
        .overlay {
            if selected {
                shape.strokeBorder(JColor.accent.opacity(contrast == .increased ? 1 : 0.8),
                                   lineWidth: contrast == .increased ? 2.5 : 1.5)
            }
        }
        .contentShape(shape)
        .onHover { hovered = $0 }
        .help(item.entry.fileName)
        .task(id: item.id) {
            thumbnail = await shelf.thumbnails.thumbnail(for: item, side: Self.side, scale: scale)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.name, item.kindDescription, item.entry.pinned ? "pinned" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Drag to copy it into another app.")
    }

    /// The file-type icon, shown until the thumbnail is ready and in gallery renders.
    static func icon(for item: ShelfItem) -> NSImage {
        let type: UTType = switch item.entry.kind {
        case .folder: .folder
        case .link: .internetShortcut
        case .text: .plainText
        default: UTType(filenameExtension: item.url.pathExtension) ?? .data
        }
        return NSWorkspace.shared.icon(for: type)
    }
}

/// Every action for `items`, for the context menu, the More Actions menu and VoiceOver's actions rotor.
private struct ShelfActions: View {
    let shelf: ShelfStore
    let items: [ShelfItem]
    let includesQuickLook: Bool

    private var images: [ShelfItem] { items.filter(\.isImage) }

    var body: some View {
        if includesQuickLook {
            Button("Quick Look") { shelf.quickLook(items) }
        }
        Button("Open") { shelf.open(items) }
        Button("Show in Finder") { shelf.reveal(items) }
        Button("Copy") { shelf.copyToPasteboard(items) }
        Button("Share…") { shelf.share(items, from: nil) }
        Button("AirDrop") { shelf.airDrop(items) }.disabled(!shelf.canAirDrop(items))
        Divider()
        Button(items.allSatisfy(\.entry.pinned) ? "Unpin" : "Pin") { shelf.togglePin(Set(items.map(\.id))) }
        if !images.isEmpty {
            Divider()
            ForEach(ShelfImageFormat.allCases, id: \.self) { format in
                Button("Convert to \(format.title)") { shelf.convert(images, to: format) }
                    .disabled(images.allSatisfy { ShelfStore.isAlready($0, format) })
            }
            Button(images.count == 1 ? "Make PDF" : "Combine into PDF") { shelf.makePDF(images) }
            Button("Remove Background") { shelf.removeBackground(images) }
        }
        Divider()
        Button("Compress") { shelf.compress(items) }
        Button(items.count == 1 ? "Remove from Shelf" : "Remove \(items.count) Items from Shelf", role: .destructive) {
            shelf.remove(Set(items.map(\.id)))
        }
    }
}
