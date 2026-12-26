import AppKit
import EaveDomain
import EavePlatform
import SwiftUI

// First-run setup (ADR 0027): Add More. One screen of optional cards (Canvas, Apple Reminders, Notifications, Weather
// and Music), each opening in place. A card asks macOS for its permission only when its own button is pressed.

extension SetupExtra {
    var tint: Color {
        switch self {
        case .canvas: JColor.canvas
        case .reminders: JColor.reminders
        case .notifications: Color(nsColor: .systemRed)
        case .weather: Color(nsColor: .systemYellow)
        case .music: Color(nsColor: .systemPink)
        }
    }
}

extension SetupServices {
    /// Whether an extra is on, for its card's check and the island.
    func isOn(_ extra: SetupExtra) -> Bool {
        switch extra {
        case .canvas: canvas.connected
        case .reminders: reminders.permission == .available
        case .notifications: nudges.authorization == .authorized || nudges.authorization == .provisional
        case .weather: notch.calendar.weather
        case .music: !notch.hidden.contains(.music)
        }
    }

    /// An extra's status in words. Nil when it's simply not added yet.
    func status(_ extra: SetupExtra) -> SetupStatus? {
        switch extra {
        case .canvas:
            if canvas.connecting { return .working("Connecting") }
            return canvas.connected ? .on("Connected") : nil
        case .reminders:
            if reminders.requesting { return .working("Asking…") }
            switch reminders.permission {
            case .available: return .on("Allowed")
            case .denied, .restricted: return .attention("Off in System Settings")
            case .unrequested: return nil
            }
        case .notifications:
            switch nudges.authorization {
            case .authorized?, .provisional?: return .on("Allowed")
            case .denied?: return .attention("Off in System Settings")
            default: return nil
            }
        case .weather:
            guard notch.calendar.weather else { return nil }
            switch notch.controller?.weather.status {
            case .needsPermission?: return .attention("Needs location")
            case .denied?: return .attention("Location is off")
            default: return .on("On")
            }
        case .music:
            return isOn(.music) ? .on(notch.player.map { "On · \($0.rawValue)" } ?? "On") : nil
        }
    }
}

struct SetupExtrasStep: View {
    let setup: SetupCoordinator
    let services: SetupServices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SetupQuickPage(title: "Add more",
                       subtitle: "Optional. Open any card to turn it on. macOS asks for permission only when you do.") {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: JSpace.s) {
                        ForEach(Array(SetupExtra.allCases.enumerated()), id: \.element) { index, extra in
                            SetupExtraCard(extra: extra, setup: setup, services: services)
                                .id(extra)
                                .setupEntrance(index + 1)
                        }
                    }
                    .padding(.bottom, JSpace.m)
                }
                .scrollIndicators(.automatic)
                .scrollContentBackground(.hidden)
                // A card cut off by the footer fades out instead of ending on a hard edge.
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                // Keep an opened card in view, riding the same spring as the card.
                .onChange(of: setup.expandedExtra) { _, extra in
                    guard let extra else { return }
                    withAnimation(SetupMotion.card(reduceMotion: reduceMotion)) { proxy.scrollTo(extra, anchor: .bottom) }
                }
                .onAppear {
                    if let extra = setup.expandedExtra { proxy.scrollTo(extra, anchor: .bottom) }
                }
            }
        }
    }
}

/// One card: a header that opens it, with the extra's state, and its controls in place below.
private struct SetupExtraCard: View {
    let extra: SetupExtra
    let setup: SetupCoordinator
    let services: SetupServices
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let expanded = setup.expandedExtra == extra
        let on = services.isOn(extra)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                setup.toggle(extra, reduceMotion: reduceMotion)
            } label: {
                HStack(spacing: JSpace.m) {
                    SetupTile(symbol: extra.symbol, tint: extra.tint, size: 28)
                        .symbolEffect(.bounce, value: on)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(extra.title).font(JFont.body.weight(.semibold))
                        Text(extra.detail).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: JSpace.s)
                    if let status = services.status(extra) {
                        SetupStatusLabel(status: status).transition(.opacity)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .padding(.horizontal, JSpace.m)
                .frame(height: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(extra.title)
            .accessibilityValue(services.status(extra)?.text ?? "Not added")
            .accessibilityHint(expanded ? "Closes this card" : "Opens this card")
            if expanded {
                SetupExtraDetail(extra: extra, setup: setup, services: services)
                    .padding(.horizontal, JSpace.m)
                    .padding(.leading, 28 + JSpace.m)
                    .padding(.bottom, JSpace.m)
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -6)))
            }
        }
        .background {
            RoundedRectangle(cornerRadius: JRadius.row + 4)
                .fill(expanded ? extra.tint.opacity(contrast == .increased ? 0.14 : 0.07)
                      : Color.primary.opacity(hovered ? 0.06 : 0.04))
        }
        .overlay {
            RoundedRectangle(cornerRadius: JRadius.row + 4)
                .strokeBorder(expanded ? extra.tint.opacity(0.35) : Color.primary.opacity(contrast == .increased ? 0.45 : 0.07))
        }
        .clipShape(.rect(cornerRadius: JRadius.row + 4))
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
        .animation(.easeInOut(duration: 0.2), value: on)
    }
}

/// A card's open part: one sentence on what it's for, then its one control.
private struct SetupExtraDetail: View {
    let extra: SetupExtra
    let setup: SetupCoordinator
    let services: SetupServices

    var body: some View {
        switch extra {
        case .canvas: SetupCanvasDetail(setup: setup, canvas: services.canvas)
        case .reminders: reminders
        case .notifications: SetupNotificationsDetail(nudges: services.nudges)
        case .weather: weather
        case .music: SetupMusicDetail(notch: services.notch)
        }
    }

    private var reminders: some View {
        let access = services.reminders
        return SetupDetailRow(text: "Shows your Reminders lists with your tasks. Choose which lists in Settings → Lists.") {
            switch access.permission {
            case .unrequested:
                Button("Allow Access…", action: access.requestAccess)
                    .buttonStyle(.borderedProminent)
                    .disabled(access.requesting)
            case .denied, .restricted:
                SetupOpenSettingsButton(url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
            case .available:
                EmptyView()
            }
        }
    }

    private var weather: some View {
        let notch = services.notch
        return SetupDetailRow(text: "Uses your approximate location, about 1 km, and the free Open-Meteo forecast. macOS asks for location when you turn it on.") {
            HStack(spacing: JSpace.s) {
                if notch.calendar.weather, let weather = notch.controller?.weather {
                    WeatherLocationButton(weather: weather)
                }
                Toggle("Weather", isOn: Binding(get: { notch.calendar.weather }, set: { on in
                    if let weather = notch.controller?.weather { weather.setEnabled(on) } else { notch.calendar.weather = on }
                }))
                .labelsHidden()
                .toggleStyle(.eaveSwitch)
                .accessibilityLabel("Show weather")
            }
        }
    }
}

/// A sentence with a trailing control, for the open cards.
private struct SetupDetailRow<Control: View>: View {
    let text: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: JSpace.m) {
            Text(text).font(JFont.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            control.fixedSize()
        }
    }
}

private struct SetupOpenSettingsButton: View {
    let url: String

    var body: some View {
        Button("Open System Settings…") {
            if let url = URL(string: url) { NSWorkspace.shared.open(url) }
        }
    }
}

private struct SetupNotificationsDetail: View {
    let nudges: NudgeCoordinator
    @State private var requesting = false

    var body: some View {
        SetupDetailRow(text: "So meeting alerts, finished focus sessions and deadline nudges can reach you. macOS asks once.") {
            switch nudges.authorization {
            case .notDetermined?, nil:
                Button("Allow Notifications…") {
                    requesting = true
                    Task {
                        await nudges.requestAuthorization()
                        requesting = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(requesting)
            case .denied?:
                SetupOpenSettingsButton(url: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
            default:
                EmptyView()
            }
        }
    }
}

private struct SetupMusicDetail: View {
    @Bindable var notch: NotchPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            Text("Play, pause and skip from the notch. macOS asks the first time Eave reads your player.")
                .font(JFont.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: JSpace.m) {
                Picker("Player", selection: Binding(get: { notch.player }, set: { player in
                    notch.player = player
                    notch.hidden.remove(.music)
                })) {
                    Text("Automatic").tag(nil as NotchPlayer?)
                    ForEach(NotchPlayer.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                Spacer(minLength: 0)
                HStack(spacing: JSpace.s) {
                    Text("Show Music").font(JFont.caption).foregroundStyle(.secondary)
                    Toggle("Show Music", isOn: Binding(get: { !notch.hidden.contains(.music) }, set: { on in
                        if on { notch.hidden.remove(.music) } else { notch.hidden.insert(.music) }
                    }))
                    .labelsHidden()
                    .toggleStyle(.eaveSwitch)
                    .controlSize(.small)
                }
                .fixedSize()
            }
        }
    }
}

// MARK: Canvas

/// The Canvas card: where to find the feed in three animated steps, then the link with live validation.
private struct SetupCanvasDetail: View {
    @Bindable var setup: SetupCoordinator
    let canvas: CanvasConnection
    @FocusState private var focused: Bool

    var body: some View {
        if canvas.connected {
            SetupDetailRow(text: "Connected to \(canvas.host ?? "Canvas"). Eave only reads the feed and never changes Canvas.") {
                SetupStatusLabel(status: canvas.refreshing ? .working("Syncing") : .on("Connected"))
            }
        } else {
            VStack(alignment: .leading, spacing: JSpace.m) {
                SetupCanvasHowTo(beat: setup.beat)
                HStack(spacing: JSpace.s) {
                    SecureField("Calendar Feed URL", text: $setup.canvasDraft, prompt: Text("Paste the Calendar Feed link"))
                        .textContentType(.URL)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit(connect)
                    Button(canvas.connecting ? "Connecting…" : "Connect", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(canvas.connecting || validation.valid == false || setup.canvasDraft.isEmpty)
                }
                if let line = canvas.connectMessage.map({ ($0, false) }) ?? validation.line {
                    Label(line.0, systemImage: line.1 ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(JFont.caption)
                        .foregroundStyle(line.1 ? JColor.complete : JColor.attention)
                        .contentTransition(.opacity)
                        .transition(.opacity)
                }
                Text("Calendar Feed is at the bottom right of the Calendar page. The link is private: Eave keeps it in your Keychain and only reads it.")
                    .font(JFont.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .animation(.easeInOut(duration: 0.2), value: validation.line?.0)
        }
    }

    /// Checks the link as it's typed, without a network request. Connect fetches it once to confirm.
    private var validation: (valid: Bool?, line: (String, Bool)?) {
        let text = setup.canvasDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (nil, nil) }
        do {
            let feed = try CanvasFeedURL(text)
            return (true, ("Looks right: a feed from \(feed.host)", true))
        } catch {
            let message = switch error {
            case .empty: "Paste the Calendar Feed link."
            case .notHTTPS: "The link should start with https://"
            case .invalidHost: "That address doesn’t have a valid Canvas host."
            case .notCanvasFeed: "That isn’t a Calendar Feed link yet. It ends in .ics."
            }
            return (false, (message, false))
        }
    }

    private func connect() {
        guard validation.valid == true else { return }
        let text = setup.canvasDraft
        Task {
            if await canvas.connect(text) { setup.canvasDraft = "" }
        }
    }
}

/// Canvas → Calendar → Calendar Feed, drawn as a tiny Canvas page whose highlight walks through the three steps.
private struct SetupCanvasHowTo: View {
    let beat: Int
    @Environment(\.colorScheme) private var scheme

    private static let steps = ["Open Calendar in Canvas", "Click Calendar Feed", "Copy the link"]

    var body: some View {
        let stage = beat % 3
        VStack(alignment: .leading, spacing: 6) {
            // The three steps, the current one in bold.
            HStack(spacing: 5) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, title in
                    if index > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary) }
                    Text("\(index + 1) \(title)")
                        .fontWeight(index == stage ? .semibold : .regular)
                        .foregroundStyle(index == stage ? AnyShapeStyle(JColor.canvas) : AnyShapeStyle(.secondary))
                }
            }
            .font(JFont.caption)
            page(stage)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: stage)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In Canvas, open Calendar, click Calendar Feed at the bottom right of the page, and copy the link.")
    }

    private func page(_ stage: Int) -> some View {
        HStack(spacing: JSpace.m) {
            // Canvas's left navigation, with Calendar highlighted on the first step.
            VStack(spacing: 5) {
                ForEach(Array(["person.crop.circle", "speedometer", "book.closed", "calendar"].enumerated()), id: \.offset) { index, symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(index == 3 && stage == 0 ? JColor.canvas : .white.opacity(0.75))
                        .frame(width: 22, height: 16)
                        .background {
                            if index == 3 && stage == 0 {
                                RoundedRectangle(cornerRadius: 4).fill(.white)
                            }
                        }
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(maxHeight: .infinity)
            .background(Color(red: 0.15, green: 0.2, blue: 0.27))
            // The calendar page, with Calendar Feed at the bottom right of its sidebar.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Calendar").font(.system(size: 10, weight: .bold))
                    Spacer()
                    Capsule().fill(.secondary.opacity(0.3)).frame(width: 40, height: 6)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 2) {
                        ForEach(0..<3, id: \.self) { _ in
                            HStack(spacing: 2) {
                                ForEach(0..<7, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 1).fill(.secondary.opacity(0.14)).frame(width: 11, height: 9)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(.secondary.opacity(0.25)).frame(width: 54, height: 5)
                        Capsule().fill(.secondary.opacity(0.25)).frame(width: 40, height: 5)
                        Label("Calendar Feed", systemImage: "link")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(stage == 1 ? .white : JColor.canvas)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background {
                                if stage == 1 { Capsule().fill(JColor.canvas) }
                            }
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The feed link, copied on the third step.
            VStack(alignment: .leading, spacing: 4) {
                Text("Calendar Feed").font(.system(size: 9, weight: .bold))
                Text("https://school.example.edu/feeds/calendars/user_example.ics")
                    .font(.system(size: 8, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(4)
                    .background(.secondary.opacity(stage == 2 ? 0.22 : 0.1), in: .rect(cornerRadius: 3))
                Label(stage == 2 ? "Copied" : "Copy the link", systemImage: stage == 2 ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(stage == 2 ? JColor.complete : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(7)
            .frame(width: 150)
            .background(scheme == .dark ? Color(white: 0.2) : .white, in: .rect(cornerRadius: 6))
            .shadow(color: .black.opacity(stage == 2 ? 0.2 : 0.06), radius: stage == 2 ? 6 : 2, y: 2)
            .scaleEffect(stage == 2 ? 1 : 0.97)
            .padding(.trailing, 8)
        }
        .frame(height: 84)
        .background(scheme == .dark ? Color(white: 0.13) : Color(white: 0.97))
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)) }
    }
}
