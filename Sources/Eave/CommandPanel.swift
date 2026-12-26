import AppKit
import Carbon.HIToolbox
import EavePlatform
import Observation
import OSLog
import SwiftUI

/// Shortcut, activation and restoration events for the manual cross-app check in docs/eave-2.1.1.md.
/// Entries contain only shortcut names, status codes and Booleans.
private let commandBarLog = Logger(subsystem: AppIdentity.bundleIdentifier, category: "CommandBar")

@MainActor @Observable
final class CommandPanelController: NSObject, NSWindowDelegate {
    enum Shortcut: String, CaseIterable, Identifiable {
        case standard, alternate, letter, disabled
        var id: Self { self }
        var title: String {
            switch self {
            case .standard: "⌃⌥Space"
            case .alternate: "⌃⌥⇧Space"
            case .letter: "⌃⌥J"
            case .disabled: "Off"
            }
        }
        var key: UInt32 { UInt32(self == .letter ? kVK_ANSI_J : kVK_Space) }
        var modifiers: UInt32 { UInt32(controlKey | optionKey | (self == .alternate ? shiftKey : 0)) }
    }

    private(set) var shortcut = Shortcut(rawValue: UserDefaults.standard.string(forKey: "command-bar.shortcut") ?? "") ?? .standard
    private(set) var registrationMessage: String?
    private(set) var recents = UserDefaults.standard.stringArray(forKey: "command-bar.recent-commands") ?? []
    @ObservationIgnored var content: (() -> AnyView)?
    @ObservationIgnored var keyHandler: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    @ObservationIgnored private var panel: CommandPanel?
    @ObservationIgnored private var previousApplication: NSRunningApplication?
    @ObservationIgnored private var registration: EventHotKeyRef?
    @ObservationIgnored private var eventHandler: EventHandlerRef?
    @ObservationIgnored private var shortcutID: UInt32 = 0
    @ObservationIgnored var commitTask: Task<Void, Never>?
    var isCommitting: Bool { commitTask != nil }
    /// Whether the command bar's panel is on screen. Observable, for the guided tour (ADR 0030).
    private(set) var isShowing = false
    /// The command bar's frame while it shows, for the guided tour's spotlight.
    var frameOnScreen: CGRect? { panel?.frame }

    func start() {
        guard eventHandler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x4A525653 else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                let controller = Unmanaged<CommandPanelController>.fromOpaque(pointer).takeUnretainedValue()
                guard id.id == controller.shortcutID else { return OSStatus(eventNotHandledErr) }
                commandBarLog.info("Shortcut received; Eave active: \(NSApp.isActive, privacy: .public)")
                controller.toggle()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else {
            commandBarLog.error("Hotkey handler installation failed: \(status, privacy: .public)")
            registrationMessage = "The system shortcut is unavailable. Open the command bar from Eave."
            return
        }
        setShortcut(shortcut)
    }

    func setShortcut(_ choice: Shortcut) {
        if choice == shortcut && registration != nil { return }
        var next: EventHotKeyRef?
        if choice != .disabled {
            guard eventHandler != nil else { return }
            let id = EventHotKeyID(signature: 0x4A525653, id: shortcutID &+ 1)
            let result = RegisterEventHotKey(choice.key, choice.modifiers, id, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &next)
            guard result == noErr, next != nil else {
                commandBarLog.error("Registering \(choice.rawValue, privacy: .public) failed: \(result, privacy: .public)")
                registrationMessage = "\(choice.title) is unavailable. Try another shortcut."
                return
            }
            shortcutID = id.id
        }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        shortcut = choice
        registrationMessage = nil
        commandBarLog.info("Shortcut set to \(choice.rawValue, privacy: .public)")
        UserDefaults.standard.set(choice.rawValue, forKey: "command-bar.shortcut")
    }

    func stop() {
        dismiss(restore: false)
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        registration = nil
        eventHandler = nil
    }

    func record(_ commandID: String) {
        recents.removeAll { $0 == commandID }
        recents.insert(commandID, at: 0)
        recents = Array(recents.prefix(6))
        UserDefaults.standard.set(recents, forKey: "command-bar.recent-commands")
    }

    func toggle() {
        if panel != nil { dismiss() } else { show() }
    }

    func show() {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        guard let content else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApplication = frontmost?.processIdentifier == NSRunningApplication.current.processIdentifier ? nil : frontmost
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 660)
        let size = NSSize(width: min(670, frame.width - 32), height: min(455, frame.height - 36))
        let panel = CommandPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .fullSizeContentView, .utilityWindow],
                                 backing: .buffered, defer: false)
        panel.title = "Eave Command Bar"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        // The SwiftUI content draws a full-bleed Liquid Glass background (2.5); the window clips it to its corners.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.delegate = self
        panel.routeKey = { [weak self] event in
            guard let self else { return false }
            if event.isARepeat && (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)) { return true }
            return keyHandler?(event.keyCode, event.modifierFlags.intersection(.deviceIndependentFlagsMask)) ?? false
        }
        let appearance = WorkspaceAppearance(rawValue: UserDefaults.standard.string(forKey: "workspace.appearance") ?? "") ?? .system
        let host = NSHostingView(rootView: content().preferredColorScheme(appearance.colorScheme))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - min(105, (frame.height - size.height) / 2)))
        self.panel = panel
        isShowing = true
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        let fromOtherApp = previousApplication != nil
        Task { [weak self, weak panel] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, let panel, self.panel === panel else { return }
            commandBarLog.info("""
                Panel shown from another app: \(fromOtherApp, privacy: .public); \
                Eave active: \(NSApp.isActive, privacy: .public); panel key: \(panel.isKeyWindow, privacy: .public)
                """)
        }
    }

    func dismiss(restore: Bool = true) {
        guard let old = panel, !isCommitting else { return }
        panel = nil
        isShowing = false
        keyHandler = nil
        old.delegate = nil
        old.orderOut(nil)
        old.contentView = nil
        let previous = previousApplication
        previousApplication = nil
        if restore && NSApp.isActive && previous?.isTerminated == false {
            let restored = previous?.activate() ?? false
            commandBarLog.info("Restored previous app: \(restored, privacy: .public)")
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        Task { [weak self] in
            guard let self, let panel else { return }
            if !NSApp.isActive || (NSApp.keyWindow.map { $0 !== panel && !($0 is NSPanel) } ?? false) {
                dismiss(restore: false)
            }
        }
    }
}

private final class CommandPanel: NSPanel {
    var routeKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, routeKey?(event) == true { return }
        super.sendEvent(event)
    }
}

struct CommandShortcutSetting: View {
    let controller: CommandPanelController

    var body: some View {
        Picker("Command bar", selection: Binding(get: { controller.shortcut }, set: controller.setShortcut)) {
            ForEach(CommandPanelController.Shortcut.allCases) { shortcut in
                Text(shortcut.title).tag(shortcut)
            }
        }
        if let message = controller.registrationMessage {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
