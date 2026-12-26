import AppKit
import EaveDomain
import EavePlatform
import SwiftUI

/// Settings → Notifications: deadline nudge preferences, upcoming nudges and a test nudge (ADR 0010).
struct NudgeSettingsView: View {
    let model: ProductivityModel
    let nudges: NudgeCoordinator
    @State private var testResult: String?
    @State private var confirmingReset = false

    private var settings: NudgeSettings { model.state.effectiveNudges }
    private var calendar: Calendar { .autoupdatingCurrent }

    var body: some View {
        Form {
            permission
            Section {
                Toggle("Heads-up before deadlines", isOn: binding(\.headsUp))
                Picker("Lead time", selection: binding(\.leadMinutes)) {
                    ForEach(Self.leadChoices, id: \.self) { Text(Self.leadLabel($0)).tag($0) }
                }
                .disabled(!settings.headsUp)
                Toggle("Final reminder 3 hours before timed deadlines", isOn: binding(\.finalReminder))
                Toggle("Morning summary", isOn: binding(\.morningSummary))
                Picker("Morning time", selection: binding(\.morningMinute)) {
                    ForEach(Array(stride(from: 5 * 60, through: 12 * 60, by: 15)), id: \.self) { Text(Self.time($0)).tag($0) }
                }
                .disabled(!settings.morningSummary)
            } header: {
                Text("Deadline nudges")
            } footer: {
                SettingsFooter("Covers Google Tasks and Canvas assignments. The morning summary is sent only when something is due in the next two days or an event starts before noon.")
            }
            Section {
                Toggle("Suggest focus in the notch", isOn: binding(\.studyGapNotch))
                Toggle("Notify when a study window opens", isOn: binding(\.studyGapNotification))
            } header: {
                Text("Study windows")
            } footer: {
                SettingsFooter("In study hours, when an open window of at least 30 minutes has started and something is due within three days.")
            }
            Section {
                Picker("Daily limit", selection: binding(\.dailyCap)) {
                    ForEach(Array(NudgeSettings.capRange), id: \.self) { Text($0 == 1 ? "1 nudge" : "\($0) nudges").tag($0) }
                }
                Toggle("Custom quiet hours", isOn: Binding(
                    get: { settings.customQuietHours != nil },
                    set: { custom in
                        let study = model.state.effectiveStudyHours
                        model.editNudges { $0.customQuietHours = custom ? QuietHours(outside: study) : nil }
                    }
                ))
                if let quiet = settings.customQuietHours {
                    quietPicker("Quiet from", minute: quiet.startMinute) { QuietHours(startMinute: $0, endMinute: quiet.endMinute) }
                    quietPicker("Until", minute: quiet.endMinute) { QuietHours(startMinute: quiet.startMinute, endMinute: $0) }
                } else {
                    let quiet = settings.quietHours(study: model.state.effectiveStudyHours)
                    LabeledContent("Quiet hours", value: "Outside study hours, \(Self.time(quiet.startMinute))–\(Self.time(quiet.endMinute))")
                }
                Toggle("Show titles in notifications", isOn: binding(\.showsTitles))
                pause
            } header: {
                Text("Limits and privacy")
            } footer: {
                SettingsFooter("Nudges wait until quiet hours or a running focus session end. With titles off, notifications say only what kind of item is due and when. macOS Show Previews still applies.")
            }
            Section {
                if nudges.upcoming.isEmpty {
                    Label("No nudges scheduled", systemImage: "bell.slash").foregroundStyle(.secondary)
                } else {
                    ForEach(nudges.upcoming.prefix(12), id: \.identifier) { nudge in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(nudge.title).font(JFont.body.weight(.medium))
                                Spacer()
                                Text(nudge.fireDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                    .font(JFont.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Text(nudge.body).font(JFont.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if nudges.upcoming.count > 12 {
                        Text("And \(nudges.upcoming.count - 12) more").font(JFont.caption).foregroundStyle(.secondary)
                    }
                }
                if nudges.failed {
                    Label("macOS couldn’t schedule some nudges.", systemImage: "exclamationmark.triangle")
                        .font(JFont.secondary).foregroundStyle(.secondary)
                }
                Button("Send a Test Nudge") {
                    Task {
                        let result = await nudges.sendTest()
                        testResult = result?.canSchedule == true ? "A test nudge arrives in 5 seconds."
                            : "Notifications are off for Eave."
                    }
                }
                if let testResult { Text(testResult).font(JFont.secondary).foregroundStyle(.secondary) }
            } header: {
                Text("Upcoming nudges")
            } footer: {
                SettingsFooter("What Eave has asked macOS to deliver next. The list updates when deadlines, settings or quiet hours change.")
            }
            Section {
                Button("Reset Notification Settings to Defaults…") { confirmingReset = true }
                    .disabled(settings == NudgeSettings())
                    .confirmationDialog("Reset notification settings to their defaults?", isPresented: $confirmingReset) {
                        Button("Reset Notification Settings", role: .destructive) {
                            model.editNudges { $0 = NudgeSettings() }
                            testResult = nil
                        }
                    } message: {
                        Text("Nudge timing, limits, quiet hours and privacy return to their defaults, and a pause for today ends. Accounts, deadlines and the macOS permission are kept.")
                    }
            } footer: {
                SettingsFooter("Resets only this tab. Focus settings, focus history and accounts are not affected.")
            }
        }
        .formStyle(.grouped)
        .onAppear { nudges.schedule() }
    }

    @ViewBuilder private var permission: some View {
        switch nudges.authorization {
        case .denied?:
            Section {
                LabeledContent {
                    Button("Open Notification Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                } label: {
                    Label("Notifications are off for Eave", systemImage: "bell.slash.fill")
                }
            } footer: {
                SettingsFooter("Nudges stay off until you allow them in System Settings → Notifications. The notch suggestion still works.")
            }
        case .notDetermined?:
            Section {
                LabeledContent {
                    Button("Allow Notifications…") { Task { await nudges.requestAuthorization() } }
                        .buttonStyle(.borderedProminent)
                } label: {
                    Label("Notifications not yet allowed", systemImage: "bell.badge")
                }
            } footer: {
                SettingsFooter("Eave needs permission to show deadline nudges and the morning summary. macOS asks once.")
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var pause: some View {
        let today = GoogleDay(.now, in: calendar.timeZone)
        if settings.isPaused(on: today) {
            LabeledContent("Paused for today") {
                Button("Resume Nudges") { model.editNudges { $0.pausedDay = nil } }
            }
        } else {
            Button("Pause Nudges for Today") { model.editNudges { $0.pausedDay = today.rawValue } }
        }
    }

    private func quietPicker(_ title: String, minute: Int, make: @escaping (Int) -> QuietHours?) -> some View {
        Picker(title, selection: Binding(
            get: { minute },
            set: { value in if let quiet = make(value) { model.editNudges { $0.customQuietHours = quiet } } }
        )) {
            ForEach(Array(stride(from: 0, to: 24 * 60, by: 30)), id: \.self) { Text(Self.time($0)).tag($0) }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<NudgeSettings, Value>) -> Binding<Value> {
        Binding {
            model.state.effectiveNudges[keyPath: keyPath]
        } set: { value in
            model.editNudges { $0[keyPath: keyPath] = value }
        }
    }

    private static let leadChoices = NudgeSettings.leadChoices

    private static func leadLabel(_ minutes: Int) -> String {
        switch minutes {
        case 1440: "1 day before"
        case 2880: "2 days before"
        default: "\(minutes / 60) hour\(minutes == 60 ? "" : "s") before"
        }
    }

    static func time(_ minute: Int) -> String {
        let date = Calendar(identifier: .gregorian).date(from: .init(hour: minute / 60, minute: minute % 60)) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}
