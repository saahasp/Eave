import EaveDomain
import SwiftUI

// Owner: shell stream (Eave 2.6 · Notch Platform). Settings → Notch. Each stream's section is a view in its own
// file (ADR 0017), so streams don't edit this one.

struct NotchSettingsView: View {
    @Bindable var settings: NotchPreferences
    @State private var sizing: NotchModule = .focus
    @AppStorage("settings.notch.page") private var page: Page = .basics
    private var controller: NotchController? { settings.controller }

    /// Settings → Notch in five short pages instead of one long scroll.
    enum Page: String, CaseIterable, Identifiable {
        case basics = "Basics", behavior = "Behavior", activities = "Activities", modules = "Modules", privacy = "Privacy"
        var id: Self { self }
        var footer: String {
            switch self {
            case .basics: "Turn the notch on, choose where it appears and which modules it shows."
            case .behavior: "How the notch responds to hovering, clicking, gestures and the keyboard, and how it looks."
            case .activities: "What the closed notch shows on its own: timers, meetings, battery, peeks and their priority."
            case .modules: "Options for each module you see when the notch is open."
            case .privacy: "What the notch hides while you share your screen, in screenshots and behind Touch ID."
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Page", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } footer: {
                SettingsFooter(page.footer)
            }
            switch page {
            case .basics:
                basics
                modules
                panelSize
            case .behavior:
                NotchInteractionSettings(settings: settings, controller: controller)
            case .activities:
                NotchActivitySettings(settings: settings, controller: controller)
            case .modules:
                // One section per 2.6 stream, each defined in that stream's own file (ADR 0017).
                NotchCalendarSettings(settings: settings, controller: controller)
                NotchFocusToolsSettings(settings: settings, controller: controller)
                NotchShelfSettings(settings: settings, controller: controller)
                NotchClipboardSettings(settings: settings, controller: controller)
                NotchMediaSystemSettings(settings: settings, controller: controller)
                NotchAgentsSettings(settings: settings, controller: controller)
            case .privacy:
                NotchPrivacySettings(settings: settings, controller: controller)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var basics: some View {
        @Bindable var interaction = settings.interaction
            Section {
                Toggle("Enable notch", isOn: $settings.enabled)
                Toggle("Show on an external or unnotched display", isOn: $settings.external)
                Toggle("Show in full-screen Spaces", isOn: $settings.fullScreen)
                Toggle("Show only when an activity is running", isOn: $interaction.onlyWithActivity)
                if let controller, let until = controller.presentation.hiddenUntil {
                    LabeledContent("Hidden until \(until.formatted(date: .omitted, time: .shortened))") {
                        Button("Show Now") { controller.showAgain() }
                    }
                }
            } header: {
                Text("Notch")
            } footer: {
                SettingsFooter("With “Show only when an activity is running”, the closed tab appears for a running timer, a completed timer, or another live activity. The shortcut and file drags still open the notch.")
            }
    }

    /// Visibility, order, the landing module and each module's size in one list.
    private var modules: some View {
        Section {
            ForEach(settings.order) { module in
                HStack(spacing: JSpace.s) {
                    Toggle(isOn: Binding(get: { !settings.hidden.contains(module) }, set: {
                        if $0 { settings.hidden.remove(module) } else { settings.hidden.insert(module) }
                    })) { Label(module.rawValue, systemImage: module.icon) }
                    Spacer()
                    if landing == module {
                        JChip(text: "Opens first", color: JColor.accent, symbol: "arrow.down.right.circle")
                    }
                    Text(sizeSummary(module)).font(JFont.caption).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel("Size, \(sizeSummary(module))")
                    move(module, direction: -1)
                    move(module, direction: 1)
                }
            }
            .onMove { from, to in settings.order.move(fromOffsets: from, toOffset: to) }
            Picker("Preferred music app", selection: $settings.player) {
                Text("Automatic").tag(nil as NotchPlayer?)
                ForEach(NotchPlayer.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            Text("Manage shared quick timer presets in Focus settings.").font(JFont.caption).foregroundStyle(.secondary)
        } header: {
            Text("Modules")
        } footer: {
            SettingsFooter("Turn modules on or off and drag or use the arrows to reorder them. The strip shows them in this order, and ⌘1 to ⌘9 follow it. Each module's own options are on the Modules page above.")
        }
    }

    /// Width and height for one module at a time, with the automatic size explained.
    private var panelSize: some View {
        let custom = settings.sizes[sizing.rawValue]
        let natural = sizing.naturalSize
        // Every module opens at one shared width (ADR 0022, "Open panel"); the height is per module.
        let width = NotchPanelSizing.openWidth(saved: settings.openWidth)
        let height = custom?.height ?? controller?.requestedHeight(for: sizing) ?? natural.height
        return Section {
            Picker("Module", selection: $sizing) {
                ForEach(settings.order) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }
            NotchSizeSlider(title: "Width", value: width, range: NotchPanelSize.minimumWidth...820) { value in
                settings.openWidth = value
            }
            NotchSizeSlider(title: "Height", value: height, range: max(NotchPanelSize.minimumHeight,
                                                                     sizing.layout.minimumHeight)...640) { value in
                settings.sizes[sizing.rawValue] = NotchPanelSize(width: width, height: value)
            }
            HStack {
                Text(custom == nil ? "Automatic: fits its content" : "Custom size")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Use Automatic Size") { settings.sizes[sizing.rawValue] = nil }
                    .disabled(custom == nil)
                    .accessibilityLabel("Reset \(sizing.rawValue) to automatic size")
                Button("Reset All") {
                    settings.sizes.removeAll()
                    settings.openWidth = nil
                }
                    .disabled(settings.sizes.isEmpty && settings.openWidth == nil)
                    .accessibilityLabel("Reset every module to automatic size")
            }
        } header: {
            Text("Expanded panel size")
        } footer: {
            SettingsFooter("Every module opens at the same width, and each at a height that fits its content. The width applies to all modules; the height is saved for the chosen module. Set them here, or drag a bottom corner of the open panel. The panel never grows past the screen’s safe area, and a peek shows only its top.")
        }
    }

    /// The module a click opens, matching `NotchController.landingModule(forHover: false)`.
    private var landing: NotchModule? {
        settings.interaction.landing.flatMap { settings.modules.contains($0) ? $0 : nil } ?? settings.modules.first
    }

    private func sizeSummary(_ module: NotchModule) -> String {
        guard let size = settings.sizes[module.rawValue] else { return "Automatic" }
        return "\(Int(NotchPanelSizing.openWidth(saved: settings.openWidth))) × \(Int(size.height))"
    }

    private func move(_ module: NotchModule, direction: Int) -> some View {
        let index = settings.order.firstIndex(of: module) ?? 0
        let target = index + direction
        return Button {
            if settings.order.indices.contains(target) { settings.order.swapAt(index, target) }
        } label: { Image(systemName: direction < 0 ? "chevron.up" : "chevron.down") }
            .buttonStyle(.borderless)
            .disabled(!settings.order.indices.contains(target))
            .accessibilityLabel("Move \(module.rawValue) \(direction < 0 ? "up" : "down")")
    }
}

/// A points slider that writes only when the person moves it, so viewing a size never saves one.
private struct NotchSizeSlider: View {
    let title: String
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let set: (CGFloat) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { Double(min(range.upperBound, max(range.lowerBound, value))) },
                                      set: { set(CGFloat($0)) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 10) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue("\(Int(value)) points")
                Text("\(Int(value)) pt").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 52, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}
