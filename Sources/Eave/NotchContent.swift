import AppKit
import EaveDomain
import SwiftUI

// Owner: shell stream (Eave 2.6 · Notch Platform). The notch surface shell: panel chrome, the tab bar and module
// dispatch. The closed tab is NotchCompactTab.swift and each module is its own Notch*Module.swift file. The open
// panel's look (ADR 0022, "Open panel") uses the shared tokens in NotchStyle.swift.

struct NotchContent: View {
    let controller: NotchController
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let isCompact: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.openSettings) private var openSettings
    @Namespace private var tabSelection
    /// The open panel's width, measured once per resize (never per frame). Nil until the first layout, when the
    /// shared open width stands in.
    @State private var measuredWidth: CGFloat?
    /// The header (band and tab bar) has focused in after the panel opened.
    @State private var headerShown = false

    private var model: ProductivityModel { controller.model }
    private var timer: FocusTimer { model.state.timer }
    private var motionEnabled: Bool { !reduceMotion && controller.settings.animated }
    private var attached: Bool { controller.presentation.attachment != .detached }
    private var appearance: NotchAppearance { controller.settings.interaction.appearance }
    private var radii: NotchCornerRadii { controller.settings.interaction.radii }
    private var presentation: NotchPresentation { controller.presentation }
    /// Island (ADR 0022) on a display with a housing: the expanded panel covers the camera, so its top band is reserved.
    private var islandBand: Bool { presentation.attachment == .island && presentation.housingHeight > 0 }
    /// The panel is flat black (the island, an attached panel or the black floating style), which the white levels
    /// in ``NotchStyle`` are tuned for. Glass and translucent floating panels keep semantic styles.
    private var flatBlack: Bool { NotchStyle.isFlatBlack(attachment: presentation.attachment, appearance: appearance) }

    // Tab bar geometry: bare glyphs in 26-point squares, 14 points apart, so glyphs sit about 24 points apart.
    private static let tabSize: CGFloat = 26
    private static let tabSpacing: CGFloat = 14
    /// Header buttons in the right ear: pin, settings and collapse, after the privacy mode button while it's on.
    private static let headerButtonSize: CGFloat = 30
    private static let headerButtonSpacing: CGFloat = 4
    private var headerButtonCount: CGFloat { presentation.privacyActive ? 4 : 3 }
    /// Room kept between an ear's content and the housing.
    private static let housingGap: CGFloat = 8

    var body: some View {
        Group {
            if isCompact {
                NotchCompactTab(controller: controller, google: google)
                    .contextMenu { NotchQuickActions(controller: controller) }
            } else if let module = controller.presentation.module {
                expanded(module)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop.allowsHitTesting(false) }
        .environment(\.colorScheme, attached || appearance == .black ? .dark : colorScheme)
        .onExitCommand { controller.close() }
    }

    @ViewBuilder private var backdrop: some View {
        if presentation.attachment == .island {
            // The island's root fills and clips the shape (shoulders and bottom radius), so SwiftUI fills a plain
            // rectangle here and doesn't round a second time.
            Rectangle().fill(.black)
        } else if attached {
            // Beside the hardware notch the panel stays black so it blends with the housing.
            UnevenRoundedRectangle(
                bottomLeadingRadius: isCompact && controller.presentation.attachment == .right
                    ? 0 : isCompact ? radii.attachedTab : radii.attachedPanel,
                bottomTrailingRadius: isCompact && controller.presentation.attachment == .left
                    ? 0 : isCompact ? radii.attachedTab : radii.attachedPanel
            )
            .fill(.black)
        } else {
            // Detached on an unnotched display: the chosen floating style.
            let shape = RoundedRectangle(cornerRadius: isCompact ? radii.detachedTab : radii.detachedPanel)
            switch appearance {
            case .glass:
                Color.clear.jGlass(in: shape)
            case .black:
                shape.fill(.black).overlay { floatingBorder(shape, opacity: 0.16) }
            case .translucent:
                // Materials turn opaque under Reduce Transparency on their own.
                shape.fill(.ultraThinMaterial).overlay { floatingBorder(shape, opacity: 0.12) }
            }
        }
    }

    /// A hairline edge, strengthened under Increase Contrast.
    private func floatingBorder(_ shape: RoundedRectangle, opacity: Double) -> some View {
        shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : opacity), lineWidth: 1)
    }

    /// Where the header's pieces go at the panel's current width.
    private struct HeaderLayout {
        /// The tab bar sits in the housing band's left ear.
        var tabsInBand: Bool
        /// The completion cue and the pin, settings and collapse buttons sit in the band's right ear.
        var buttonsInBand: Bool
        /// The space between tabs, narrowed when many modules share a row.
        var tabSpacing: CGFloat
    }

    private func headerLayout(width: CGFloat, inset: CGFloat, band: Bool) -> HeaderLayout {
        let count = CGFloat(max(1, controller.settings.modules.count))
        let tabs = count * Self.tabSize + (count - 1) * Self.tabSpacing
        let buttons = headerButtonCount * Self.headerButtonSize
            + (headerButtonCount - 1) * Self.headerButtonSpacing
        let content = width - 2 * inset
        let ear = band ? (content - presentation.housingWidth) / 2 - Self.housingGap : 0
        let buttonsInBand = band && ear >= buttons
        let tabsInBand = buttonsInBand && ear >= tabs
        // A row below the band shares its width with the buttons when they didn't fit in the ear.
        let row = content - (buttonsInBand ? 0 : buttons + Self.housingGap)
        let spacing = tabsInBand || count < 2 ? Self.tabSpacing
            : min(Self.tabSpacing, max(2, (row - count * Self.tabSize) / (count - 1)))
        return HeaderLayout(tabsInBand: tabsInBand, buttonsInBand: buttonsInBand, tabSpacing: spacing)
    }

    private func expanded(_ module: NotchModule) -> some View {
        let nowPlaying = module.layout.showsNowPlaying && controller.settings.modules.contains(.music)
            && controller.music.track?.playing == true
        let band = islandBand
        // The island's frame includes its base shoulders, so the inset is measured from the frame like Atoll's; a
        // floating panel has none.
        let inset = NotchStyle.panelInset - (presentation.attachment == .island ? 0 : NotchGeometry.islandShoulder)
        let width = measuredWidth ?? NotchPanelSizing.openWidth(saved: controller.settings.openWidth)
        let header = headerLayout(width: width, inset: inset, band: band)
        let focusesIn = presentation.attachment == .island && motionEnabled
        return VStack(alignment: .leading, spacing: NotchStyle.sectionSpacing) {
            Group {
                if band { housingBand(module, header: header) }
                if !header.tabsInBand { headerRow(module, header: header) }
            }
            .modifier(NotchFocusIn(shown: headerShown || !focusesIn, blur: 20))
            moduleContent(module, nowPlaying: nowPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .onChange(of: nowPlaying, initial: true) { _, playing in
                    guard !module.layout.sizesItself else { return }
                    controller.sizeExpandedModule(module, height: NotchPanelSizing.withPlayback(
                        module.naturalSize.height, nowPlaying: playing))
                }
                .id(module)
                .transition(NotchModuleSlide.transition(presentation: presentation, motion: motionEnabled))
            if nowPlaying {
                NotchNowPlayingView(music: controller.music, openMusic: { controller.select(.music) })
                    .modifier(NotchPrivacyRedaction(active: presentation.privacyActive))
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, inset).padding(.top, band ? 0 : JSpace.s)
        .padding(.bottom, NotchStyle.panelBottomInset)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth = $0 }
        .animation(motionEnabled ? .smooth(duration: 0.3) : nil, value: module)
        .onAppear {
            guard focusesIn, !headerShown else { return }
            withAnimation(.smooth.delay(0.1)) { headerShown = true }
        }
    }

    /// The island's top band, as tall as the housing. Nothing draws behind the camera: the band's middle is empty and
    /// as wide as the housing, centered (the island is centered on it). The tab bar sits in the left ear and the
    /// completion cue, pin, settings and collapse buttons in the right ear when they fit; otherwise they move to the
    /// row below.
    private func housingBand(_ module: NotchModule, header: HeaderLayout) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                if header.tabsInBand { tabBar(module, spacing: header.tabSpacing) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: presentation.housingWidth + 2 * Self.housingGap).accessibilityHidden(true)
            HStack(spacing: Self.headerButtonSpacing) {
                if header.buttonsInBand { headerButtons(module) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: presentation.housingHeight)
        .animation(motionEnabled ? .easeOut(duration: 0.23) : nil, value: model.completionCue?.id)
        .contextMenu { NotchQuickActions(controller: controller) }
    }

    /// The row below the band (or the header of a floating panel): the tab bar, and the buttons when the band has no
    /// room for them.
    private func headerRow(_ module: NotchModule, header: HeaderLayout) -> some View {
        HStack(spacing: Self.headerButtonSpacing) {
            tabBar(module, spacing: header.tabSpacing)
                // The tabs take the room they need first. With many modules shown, tabs narrow rather than overflow.
                .layoutPriority(1)
            Spacer(minLength: 0)
            if !header.buttonsInBand { headerButtons(module) }
        }
        .animation(motionEnabled ? .easeOut(duration: 0.23) : nil, value: model.completionCue?.id)
        .contextMenu { NotchQuickActions(controller: controller) }
    }

    /// The completion cue, then pin, settings and collapse.
    @ViewBuilder private func headerButtons(_ module: NotchModule) -> some View {
        completionCue(module)
            .padding(.trailing, Self.headerButtonSpacing)
        if presentation.privacyActive { privacyButton.layoutPriority(1) }
        pinButton.layoutPriority(1)
        Button {
            controller.close()
            openSettings()
            NSApplication.shared.activate()
        } label: {
            Image(systemName: "gearshape")
        }
        .buttonStyle(NotchIconButtonStyle(size: Self.headerButtonSize))
        .accessibilityLabel("Notch settings")
        .help("Notch Settings")
        .layoutPriority(1)
        Button(action: controller.close) { Image(systemName: "chevron.up") }
            .buttonStyle(NotchIconButtonStyle(size: Self.headerButtonSize))
            .accessibilityLabel("Collapse notch")
            .help("Collapse notch")
            .layoutPriority(1)
    }

    /// Module dispatch. Each module keeps its own state, so leaving a module resets its editors. Every module is wrapped
    /// in the privacy shield (ADR 0024): privacy mode's placeholder or redaction, and the Touch ID gate.
    private func moduleContent(_ module: NotchModule, nowPlaying: Bool) -> some View {
        NotchPrivacyShield(module: module, controller: controller) { moduleView(module, nowPlaying: nowPlaying) }
    }

    @ViewBuilder private func moduleView(_ module: NotchModule, nowPlaying: Bool) -> some View {
        switch module {
        case .focus:
            NotchFocusModule(controller: controller, google: google, writes: writes, canvas: canvas, nowPlaying: nowPlaying)
        case .tasks:
            NotchTasksModule(controller: controller, google: google, writes: writes, reminders: reminders, canvas: canvas,
                             nowPlaying: nowPlaying)
        case .calendar: NotchCalendarModule(controller: controller, google: google, nowPlaying: nowPlaying)
        case .countdowns: NotchCountdownsModule(controller: controller, nowPlaying: nowPlaying)
        case .camera: NotchCameraModule(controller: controller)
        case .music: NotchMusicModule(controller: controller)
        case .shelf: NotchShelfModule(controller: controller, nowPlaying: nowPlaying)
        case .clipboard: NotchClipboardModule(controller: controller, nowPlaying: nowPlaying)
        case .notes: NotchNotesModule(controller: controller, nowPlaying: nowPlaying)
        case .system: NotchSystemModule(controller: controller, nowPlaying: nowPlaying)
        case .agents: NotchAgentsModule(controller: controller, nowPlaying: nowPlaying)
        }
    }

    /// The tab bar: bare glyphs, gray, the selected one white on one capsule that moves between tabs.
    private func tabBar(_ module: NotchModule, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(controller.settings.modules) { option in
                let selected = option == module
                Button { controller.select(option) } label: {
                    Image(systemName: option.icon)
                        .font(NotchStyle.iconGlyph)
                        .frame(minWidth: 18, idealWidth: Self.tabSize, maxWidth: Self.tabSize)
                        .frame(height: Self.tabSize)
                        .background {
                            if selected {
                                NotchTabSelection(flatBlack: flatBlack)
                                    .matchedGeometryEffect(id: "selection", in: tabSelection)
                            }
                        }
                        .contentShape(.interaction, Rectangle())
                        .contentShape(.focusEffect, Capsule())
                }
                .buttonStyle(NotchTabButtonStyle(selected: selected, flatBlack: flatBlack))
                .accessibilityLabel(option.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityRemoveTraits(selected ? [] : .isSelected)
                .help(option.rawValue)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notch modules")
    }

    /// The completion cue, or a button back to a finished timer from another module.
    @ViewBuilder private func completionCue(_ module: NotchModule) -> some View {
        if let cue = model.completionCue {
            Text(timer.phase == .completed ? (timer.interval == .focus ? "Focus done" : "Break done") : cue.title)
                .font(JFont.caption.weight(.bold))
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, JSpace.xs)
                .background { NotchCompletionHighlight(color: timer.accent, animated: controller.settings.animated).id(cue.id) }
                .transition(.opacity)
        } else if timer.phase == .completed && module != .focus && controller.settings.modules.contains(.focus) {
            Button { controller.select(.focus) } label: {
                Image(systemName: timer.symbol)
            }
            .buttonStyle(NotchIconButtonStyle(size: Self.headerButtonSize, active: timer.accent))
            .accessibilityLabel(timer.headline).help(timer.headline)
        }
    }

    /// Shown while privacy mode is on (ADR 0024): an accent crossed-out eye that turns it off.
    private var privacyButton: some View {
        Button { controller.privacy.turnOff() } label: { Image(systemName: "eye.slash") }
            .buttonStyle(NotchIconButtonStyle(size: Self.headerButtonSize, active: JColor.accent))
            .accessibilityLabel("Turn off privacy mode")
            .accessibilityValue(controller.privacy.reasons.first?.phrase ?? "On")
            .help("Privacy mode is on. \(controller.privacy.reasons.first.map { $0.phrase + ". " } ?? "")Click to turn it off.")
    }

    /// The visible pin state: a filled accent pin on a faint accent capsule while pinned open.
    private var pinButton: some View {
        let pinned = controller.presentation.pinned
        return Button { controller.setPinned(!pinned) } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .rotationEffect(.degrees(pinned ? 0 : 45))
        }
        .buttonStyle(NotchIconButtonStyle(size: Self.headerButtonSize, active: pinned ? JColor.accent : nil))
        .animation(motionEnabled ? .snappy(duration: 0.2) : nil, value: pinned)
        .accessibilityLabel("Pin notch open")
        .accessibilityValue(pinned ? "Pinned" : "Not pinned")
        .accessibilityAddTraits(pinned ? .isSelected : [])
        .help(pinned ? "Unpin: collapse when the pointer leaves" : "Pin open")
    }
}

/// The notch's right-click menu: pin, go to a module, settings, and hide for an hour.
struct NotchQuickActions: View {
    let controller: NotchController
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let pinned = controller.presentation.pinned
        Button(pinned ? "Unpin" : "Pin Open", systemImage: pinned ? "pin.slash" : "pin") {
            controller.setPinned(!pinned)
        }
        Menu("Go To", systemImage: "square.grid.2x2") {
            ForEach(controller.settings.modules) { module in
                Button(module.rawValue, systemImage: module.icon) { controller.show(module: module) }
            }
        }
        Divider()
        if controller.presentation.privacyActive {
            Button("Turn Off Privacy Mode", systemImage: "eye") { controller.privacy.turnOff() }
        } else {
            Button("Turn On Privacy Mode for 1 Hour", systemImage: "eye.slash") { controller.privacy.turnOn() }
        }
        Button("Notch Settings…", systemImage: "gearshape") {
            controller.close()
            openSettings()
            NSApplication.shared.activate()
        }
        Button("Hide Notch for 1 Hour", systemImage: "eye.slash") { controller.hideTemporarily() }
    }
}

/// The "Open in Eave" button in a module header.
struct NotchWorkspaceButton: View {
    let controller: NotchController
    let page: WorkspacePage

    var body: some View {
        Button { controller.open(page) } label: { Image(systemName: "arrow.up.right.square") }
            .buttonStyle(.plain).accessibilityLabel("Open \(page.rawValue)").help("Open \(page.rawValue)")
    }
}

/// The placeholder for a module whose stream hasn't built it yet.
struct NotchComingSoon: View {
    let module: NotchModule

    var body: some View {
        VStack(spacing: JSpace.s) {
            Image(systemName: module.icon).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Coming soon").font(JFont.secondary).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(module.rawValue), coming soon")
    }
}

/// The completion highlight: two quick pulses, then a settled tint. Static under Reduce Motion.
struct NotchCompletionHighlight: View {
    let color: Color
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        shape
            .fill(color.opacity(reduceMotion || !animated ? 0.38 : settled ? 0.22 : 0.68))
            .overlay { shape.strokeBorder(color.opacity(settled ? 0.7 : 0.95), lineWidth: settled ? 1 : 2) }
            .allowsHitTesting(false)
            .onAppear {
                guard !reduceMotion, animated else { return }
                withAnimation(.easeInOut(duration: 0.4).repeatCount(3, autoreverses: true)) { settled = true }
            }
    }
}

/// The capsule behind the selected tab. Increase Contrast gives it an edge.
private struct NotchTabSelection: View {
    let flatBlack: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule()
            .fill(flatBlack ? NotchStyle.selection : Color.primary.opacity(0.12))
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(flatBlack ? Color.white.opacity(0.7) : Color.primary.opacity(0.6),
                                           lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
    }
}

/// A tab: a bare glyph, gray at rest and brighter under the pointer, white when selected. Keyboard focus draws an
/// accent ring.
private struct NotchTabButtonStyle: ButtonStyle {
    let selected: Bool
    let flatBlack: Bool

    func makeBody(configuration: Configuration) -> some View {
        NotchTabButtonBody(label: configuration.label, selected: selected, pressed: configuration.isPressed,
                           flatBlack: flatBlack)
    }
}

private struct NotchTabButtonBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    let flatBlack: Bool
    @State private var hovered = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glyph: AnyShapeStyle {
        if flatBlack {
            return AnyShapeStyle(selected ? NotchStyle.textPrimary : hovered ? Color(white: 0.85) : NotchStyle.textSecondary)
        }
        return selected || hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        label
            .foregroundStyle(glyph)
            .overlay {
                if focused { Capsule().strokeBorder(JColor.accent, lineWidth: 2).allowsHitTesting(false) }
            }
            .scaleEffect(pressed && !reduceMotion ? 0.9 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: pressed)
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// A module switch: the new module slides in from the trailing edge when moving forward in the strip's order and from
/// the leading edge when moving back, and the old one leaves the other way, both fading. The direction is read from
/// ``NotchPresentation/moduleSwitchForward`` when the transition runs, not when the view was built, so the outgoing
/// module follows a change of direction. Without motion, a plain cross-fade.
private struct NotchModuleSlide: ViewModifier {
    let presentation: NotchPresentation
    let inserting: Bool
    let active: Bool

    @MainActor static func transition(presentation: NotchPresentation, motion: Bool) -> AnyTransition {
        guard motion else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: Self(presentation: presentation, inserting: true, active: true),
                                 identity: Self(presentation: presentation, inserting: true, active: false)),
            removal: .modifier(active: Self(presentation: presentation, inserting: false, active: true),
                               identity: Self(presentation: presentation, inserting: false, active: false)))
    }

    func body(content: Content) -> some View {
        // Forward: in from trailing (+x), out to leading (−x). Back: the mirror image.
        let sign: CGFloat = inserting == presentation.moduleSwitchForward ? 1 : -1
        let active = active
        content
            .visualEffect { effect, proxy in effect.offset(x: active ? sign * proxy.size.width : 0) }
            .opacity(active ? 0 : 1)
    }
}

/// Content that focuses in: blurred and transparent until `shown`.
struct NotchFocusIn: ViewModifier {
    let shown: Bool
    var blur: CGFloat = 20
    var offset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .blur(radius: shown ? 0 : blur)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : -offset)
    }
}
