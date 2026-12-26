import AppKit
import Carbon.HIToolbox
import EaveDomain
import Observation
import SwiftUI

// Owner: shell stream (Eave 2.6 · Notch Platform). Pointer, gesture and drag interaction with the notch, the global
// shortcut, the drag hint activity, and the interaction settings section. The stage state machine is pure and lives
// in EaveDomain/NotchInteractionMachine.swift; NotchController in Notch.swift feeds it and applies its stages.

/// Notch interaction beyond hover and click: the global shortcut, haptics and file drag detection. Created by
/// `NotchController`; reach it as `controller.interaction`.
@Observable @MainActor
final class NotchInteraction: NotchService {
    @ObservationIgnored private weak var controller: NotchController?
    private let settings: NotchPreferences
    private let hotKey = NotchHotKey()
    /// Injectable for tests. Nil uses the system's default performer, read only when a haptic plays.
    @ObservationIgnored var haptics: (any NSHapticFeedbackPerformer)?
    @ObservationIgnored private var dragMonitors: [Any] = []
    @ObservationIgnored private var dragBaseline = 0
    @ObservationIgnored private var openedForDrag = false
    @ObservationIgnored private var started = false

    /// A file drag is under way somewhere on screen. Drives ``InteractionActivityProvider``.
    private(set) var dragInProgress = false
    private(set) var dragStarted = Date.distantPast
    /// Why the shortcut couldn't be registered, for Settings.
    private(set) var shortcutMessage: String?

    init(context: NotchContext) { settings = context.settings }

    func attach(to controller: NotchController) { self.controller = controller }

    func notchDidStart() {
        started = true
        hotKey.action = { [weak self] in self?.controller?.toggleFromShortcut() }
        observeShortcut()
    }

    func notchDidStop() {
        started = false
        hotKey.stop()
        stopDragMonitoring()
    }

    private func observeShortcut() {
        guard started else { return }
        let choice = withObservationTracking { settings.interaction.shortcut } onChange: { [weak self] in
            Task { @MainActor in self?.observeShortcut() }
        }
        shortcutMessage = hotKey.set(choice)
    }

    /// The trackpad tap that confirms a hover, press-and-hold or swipe open. Plays only while a finger rests on a Force Touch trackpad.
    func performHaptic() {
        guard settings.interaction.haptics else { return }
        (haptics ?? NSHapticFeedbackManager.defaultPerformer).perform(.levelChange, performanceTime: .now)
    }

    // MARK: File drags

    /// The controller calls this whenever the notch is placed on a display or removed. Drag detection runs only while
    /// the notch is placed, **Open Shelf when dragging files** is on and Shelf is visible.
    func placementChanged(placed: Bool) {
        let wanted = started && placed && settings.interaction.dragToOpen && settings.modules.contains(.shelf)
        if wanted, dragMonitors.isEmpty { startDragMonitoring() }
        else if !wanted, !dragMonitors.isEmpty { stopDragMonitoring() }
    }

    /// Global mouse monitors need no permission (only key monitoring does). They see drags that other apps run, such
    /// as Finder's, which is where file drags come from. Only the drag pasteboard's change count and types are read,
    /// never its contents.
    private func startDragMonitoring() {
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragBegan() }
        }
        let dragged = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragMoved() }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragFinished() }
        }
        dragMonitors = [down, dragged, up].compactMap { $0 }
        dragBaseline = NSPasteboard(name: .drag).changeCount
    }

    private func stopDragMonitoring() {
        for monitor in dragMonitors { NSEvent.removeMonitor(monitor) }
        dragMonitors = []
        if dragInProgress { dragFinished() }
    }

    private func dragBegan() {
        dragBaseline = NSPasteboard(name: .drag).changeCount
        if dragInProgress { dragFinished() }
    }

    private func dragMoved() {
        if !dragInProgress {
            let pasteboard = NSPasteboard(name: .drag)
            // A new drag writes the drag pasteboard once; check its types only when that happens.
            guard pasteboard.changeCount != dragBaseline else { return }
            dragBaseline = pasteboard.changeCount
            guard pasteboard.types?.contains(.fileURL) == true else { return }
            dragInProgress = true
            dragStarted = .now
        }
        guard let controller else { return }
        let inside = controller.dragActivationRegionContains(NSEvent.mouseLocation)
        if inside, !openedForDrag {
            openedForDrag = fileDragEntered()
        } else if !inside, openedForDrag {
            openedForDrag = false
            fileDragExited()
        }
    }

    private func dragFinished() {
        guard dragInProgress else { return }
        dragInProgress = false
        let opened = openedForDrag
        openedForDrag = false
        if opened { fileDragExited() }
    }

    /// A file drag entered the closed tab itself, which is registered for file URLs as a backup to the monitors.
    func surfaceDragEntered() {
        guard settings.interaction.dragToOpen, settings.modules.contains(.shelf) else { return }
        if !dragInProgress {
            dragInProgress = true
            dragStarted = .now
        }
        if !openedForDrag { openedForDrag = fileDragEntered() }
    }

    /// The drag that entered the closed tab ended.
    func surfaceDragEnded() {
        guard dragMonitors.isEmpty else { return }
        dragFinished()
    }

    /// **Drag-enter hook.** Called when a file drag enters the notch's activation region: the closed tab, the open
    /// panel, or a band just below the housing.
    ///
    /// Opens Shelf as an unpinned preview, so it collapses if the drag leaves without dropping. The Shelf module
    /// takes the drop itself (`dropDestination` in NotchShelfModule.swift). Returns false when the notch is off or
    /// unplaced, Shelf is hidden or **Open Shelf when dragging files** is off.
    @discardableResult
    func fileDragEntered() -> Bool {
        guard settings.interaction.dragToOpen else { return false }
        return controller?.show(module: .shelf, pinned: false) ?? false
    }

    /// Called when the drag leaves the activation region or ends. The preview collapses unless the pointer is on it.
    func fileDragExited() {
        controller?.fileDragFinished()
    }
}

/// The closed tab's hint while a file drag is under way: drop it on the notch to add it to Shelf.
@MainActor
final class InteractionActivityProvider: NotchActivityProvider {
    let providerID = "eave.interaction"
    private let interaction: NotchInteraction

    init(interaction: NotchInteraction) { self.interaction = interaction }

    var activities: [NotchActivity] {
        guard interaction.dragInProgress else { return [] }
        return [NotchActivity(id: "drag", priority: .critical, width: .short,
                              leading: .symbol("tray.and.arrow.down.fill", tint: JColor.accent),
                              trailing: .text("Drop"), detail: "Drop here to add to Shelf",
                              accessibilityLabel: "File drag in progress. Drop on the notch to add it to Shelf.",
                              module: .shelf, updated: interaction.dragStarted)]
    }
}

// MARK: Global shortcut

/// The global shortcut that toggles the notch. Off by default. The choices avoid the command bar's ⌃⌥Space and ⌃⌥J.
enum NotchShortcut: String, CaseIterable, Identifiable {
    case off
    case controlOptionN
    case controlOptionShiftN
    case controlOptionCommandN

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .controlOptionN: "⌃⌥N"
        case .controlOptionShiftN: "⌃⌥⇧N"
        case .controlOptionCommandN: "⌃⌥⌘N"
        }
    }

    var key: UInt32 { UInt32(kVK_ANSI_N) }

    var modifiers: UInt32 {
        let base = controlKey | optionKey
        switch self {
        case .off, .controlOptionN: return UInt32(base)
        case .controlOptionShiftN: return UInt32(base | shiftKey)
        case .controlOptionCommandN: return UInt32(base | cmdKey)
        }
    }
}

/// A Carbon hot key, the same public mechanism the command bar uses (`CommandPanelController` in CommandPanel.swift),
/// with its own signature so the two handlers pass each other's presses along. Nothing registers until a shortcut
/// is chosen.
@MainActor
final class NotchHotKey {
    nonisolated private static let signature: OSType = 0x4A524E54 // "JRNT"
    var action: (() -> Void)?
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var current = NotchShortcut.off
    private var identifier: UInt32 = 0

    /// Registers `choice`, replacing the previous shortcut. Returns a message when it isn't available.
    func set(_ choice: NotchShortcut) -> String? {
        if choice == current, choice == .off || registration != nil { return nil }
        unregister()
        current = choice
        guard choice != .off else { return nil }
        guard installHandler() else { return "The system shortcut is unavailable." }
        identifier &+= 1
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: identifier)
        let result = RegisterEventHotKey(choice.key, choice.modifiers, id, GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &next)
        guard result == noErr, let next else {
            current = .off
            return "\(choice.title) is in use by another app. Try another shortcut."
        }
        registration = next
        return nil
    }

    func stop() {
        unregister()
        current = .off
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == NotchHotKey.signature else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                let hotKey = Unmanaged<NotchHotKey>.fromOpaque(pointer).takeUnretainedValue()
                guard id.id == hotKey.identifier, hotKey.registration != nil else { return OSStatus(eventNotHandledErr) }
                hotKey.action?()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        return status == noErr
    }
}

// MARK: Preferences

/// Shell stream preferences, stored under "notch.interaction.<name>". Defaults reproduce 2.5 timing and look.
@Observable @MainActor
final class NotchInteractionPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    var proximity = flag("proximity", true) { didSet { save(proximity, "proximity") } }
    var peek = flag("peek", false) { didSet { save(peek, "peek") } }
    var activationDelay = number("activationDelay", NotchInteractionConfig.standardActivation) {
        didSet { save(activationDelay, "activationDelay") }
    }
    var expandDelay = number("expandDelay", NotchInteractionConfig.standardExpand) {
        didSet { save(expandDelay, "expandDelay") }
    }
    var closeDelay = number("closeDelay", NotchInteractionConfig.standardClose) { didSet { save(closeDelay, "closeDelay") } }
    var spring = choice("spring", NotchSpringPreset.smooth) { didSet { save(spring.rawValue, "spring") } }
    var speed = number("speed", 1) { didSet { save(speed, "speed") } }
    var haptics = flag("haptics", true) { didSet { save(haptics, "haptics") } }
    var clickAction = choice("clickAction", NotchClickAction.expand) { didSet { save(clickAction.rawValue, "clickAction") } }
    var pressAndHold = flag("pressAndHold", true) { didSet { save(pressAndHold, "pressAndHold") } }
    var outsideClick = flag("outsideClick", true) { didSet { save(outsideClick, "outsideClick") } }
    var gestures = flag("gestures", true) { didSet { save(gestures, "gestures") } }
    var shortcut = choice("shortcut", NotchShortcut.off) { didSet { save(shortcut.rawValue, "shortcut") } }
    var dragToOpen = flag("dragToOpen", true) { didSet { save(dragToOpen, "dragToOpen") } }
    var appearance = choice("appearance", NotchAppearance.glass) { didSet { save(appearance.rawValue, "appearance") } }
    var cornerRadius = number("cornerRadius", Double(NotchCornerRadii.standard)) {
        didSet { save(cornerRadius, "cornerRadius") }
    }
    /// The module the notch opens to. Nil is automatic: the first visible module.
    var landing = optionalChoice("landing", NotchModule.self) { didSet { save(landing?.rawValue, "landing") } }
    /// Hide the closed tab unless a live or critical activity, or the completion cue, is showing.
    var onlyWithActivity = flag("onlyWithActivity", false) { didSet { save(onlyWithActivity, "onlyWithActivity") } }

    init() {}

    var radii: NotchCornerRadii { NotchCornerRadii(preference: CGFloat(cornerRadius)) }

    private func save(_ value: Any?, _ key: String) { defaults.set(value, forKey: "notch.interaction.\(key)") }

    private nonisolated static func flag(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: "notch.interaction.\(key)") as? Bool ?? fallback
    }

    private nonisolated static func number(_ key: String, _ fallback: Double) -> Double {
        let value = UserDefaults.standard.object(forKey: "notch.interaction.\(key)") as? Double ?? fallback
        return value.isFinite ? value : fallback
    }

    private nonisolated static func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        UserDefaults.standard.string(forKey: "notch.interaction.\(key)").flatMap(T.init(rawValue:)) ?? fallback
    }

    private nonisolated static func optionalChoice<T: RawRepresentable>(_ key: String, _: T.Type) -> T?
    where T.RawValue == String {
        UserDefaults.standard.string(forKey: "notch.interaction.\(key)").flatMap(T.init(rawValue:))
    }
}

// MARK: Settings

/// Settings → Notch → Hover, Click, Motion, Gestures and keyboard, and Appearance.
struct NotchInteractionSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?

    var body: some View {
        @Bindable var interaction = settings.interaction
        Section {
            Toggle("Expand on hover", isOn: $settings.hover)
            Toggle("Peek before expanding", isOn: $interaction.peek)
                .disabled(!settings.hover)
            NotchSecondsSlider(title: "Hover delay", value: $interaction.activationDelay,
                               range: NotchInteractionConfig.activationRange)
                .disabled(!settings.hover)
            NotchSecondsSlider(title: "Expand after peeking for", value: $interaction.expandDelay,
                               range: NotchInteractionConfig.expandRange)
                .disabled(!settings.hover || !interaction.peek)
            Toggle("Collapse hover preview when pointer leaves", isOn: $settings.collapseOnExit)
            NotchSecondsSlider(title: "Closing delay", value: $interaction.closeDelay, range: NotchInteractionConfig.closeRange)
            Toggle("Grow the tab as the pointer approaches", isOn: $interaction.proximity)
            Toggle("Haptic feedback when the notch opens", isOn: $interaction.haptics)
        } header: {
            Text("Hover")
        } footer: {
            SettingsFooter("Resting on the notch shows a peek of the module it opens to, or of the activity on the tab. Keep hovering to expand it fully. A peek always collapses when the pointer leaves.")
        }

        Section {
            Toggle("Expand and pin on click", isOn: $settings.click)
            Picker("Clicking the notch opens", selection: $interaction.clickAction) {
                Text("What it’s showing").tag(NotchClickAction.expand)
                Text("The landing module").tag(NotchClickAction.openLanding)
            }
            .disabled(!settings.click)
            Picker("Landing module", selection: $interaction.landing) {
                Text("Automatic (first module)").tag(nil as NotchModule?)
                ForEach(settings.modules) { Label($0.rawValue, systemImage: $0.icon).tag(Optional($0)) }
            }
            Toggle("Press and hold to expand", isOn: $interaction.pressAndHold)
            Toggle("Click outside to dismiss when not pinned", isOn: $interaction.outsideClick)
        } header: {
            Text("Click")
        } footer: {
            SettingsFooter("A pinned notch stays open until you click it again, press Esc while it’s active, or use the pin or collapse buttons. Right-click the notch for quick actions.")
        }

        Section("Motion") {
            Toggle("Animate changes", isOn: $settings.animated)
            Picker("Spring", selection: $interaction.spring) {
                Text("Snappy").tag(NotchSpringPreset.snappy)
                Text("Smooth").tag(NotchSpringPreset.smooth)
                Text("Relaxed").tag(NotchSpringPreset.relaxed)
            }
            .pickerStyle(.segmented)
            .disabled(!settings.animated)
            LabeledContent("Speed") {
                Slider(value: $interaction.speed, in: NotchSpringPreset.speedRange, step: 0.25) {
                    Text("Speed")
                } minimumValueLabel: {
                    Image(systemName: "tortoise").accessibilityLabel("Slower")
                } maximumValueLabel: {
                    Image(systemName: "hare").accessibilityLabel("Faster")
                }
                .labelsHidden()
                .accessibilityValue("\(interaction.speed.formatted(.number.precision(.fractionLength(2)))) times")
            }
            .disabled(!settings.animated)
        }

        Section {
            Toggle("Swipe and scroll gestures", isOn: $interaction.gestures)
            Toggle("Open Shelf when dragging files to the notch", isOn: $interaction.dragToOpen)
            Picker("Toggle notch shortcut", selection: $interaction.shortcut) {
                ForEach(NotchShortcut.allCases) { Text($0.title).tag($0) }
            }
            if let message = controller?.interaction.shortcutMessage {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(JColor.attention)
            }
        } header: {
            Text("Gestures and keyboard")
        } footer: {
            SettingsFooter("Swipe down with two fingers on the notch to open it and up to close it. Swipe sideways, or scroll over the module strip, to change modules. While the notch is active, ← and → and ⌘1 to ⌘9 change modules.")
        }

        Section {
            Picker("Floating notch style", selection: $interaction.appearance) {
                Text("Classic black").tag(NotchAppearance.black)
                Text("Liquid Glass").tag(NotchAppearance.glass)
                Text("Translucent").tag(NotchAppearance.translucent)
            }
            LabeledContent("Corner radius") {
                HStack {
                    Slider(value: $interaction.cornerRadius,
                           in: Double(NotchCornerRadii.range.lowerBound)...Double(NotchCornerRadii.range.upperBound),
                           step: 1) { Text("Corner radius") }
                        .labelsHidden()
                        .accessibilityValue("\(Int(interaction.cornerRadius)) points")
                    Text("\(Int(interaction.cornerRadius)) pt").monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        } header: {
            Text("Appearance")
        } footer: {
            SettingsFooter("The style applies on displays without a notch. Beside the hardware notch the panel stays black so it blends with the housing.")
        }
    }
}

/// A seconds slider with its value beside it.
private struct NotchSecondsSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<TimeInterval>

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: 0.02) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue(label)
                Text(label).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    private var label: String { "\(value.formatted(.number.precision(.fractionLength(2)))) s" }
}
