import Foundation
import EaveDomain
import Observation
import SwiftUI

// Owner: peeks (ADR 0023). Peek preferences, stored under "notch.peek.<name>", and their section in Settings → Notch,
// shown by `NotchActivitySettings` (NotchActivityProviders.swift).

/// Which peeks show. Reach it as `settings.activity.peeks`.
@Observable @MainActor
final class NotchPeekPreferences {
    @ObservationIgnored private let defaults: UserDefaults

    /// Every peek, on or off together.
    var enabled: Bool { didSet { defaults.set(enabled, forKey: Self.key("enabled")) } }
    private var kinds: [NotchPeekKind: Bool]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.key("enabled")) as? Bool ?? true
        kinds = Dictionary(uniqueKeysWithValues: NotchPeekKind.allCases.map { kind in
            (kind, defaults.object(forKey: Self.key(kind.rawValue)) as? Bool ?? kind.enabledByDefault)
        })
    }

    /// The kind's own toggle, regardless of `enabled`.
    func wants(_ kind: NotchPeekKind) -> Bool { kinds[kind] ?? kind.enabledByDefault }

    /// Whether peeks of this kind show: `enabled` and the kind's toggle.
    func isOn(_ kind: NotchPeekKind) -> Bool { enabled && wants(kind) }

    func set(_ kind: NotchPeekKind, _ on: Bool) {
        kinds[kind] = on
        defaults.set(on, forKey: Self.key(kind.rawValue))
    }

    func binding(_ kind: NotchPeekKind) -> Binding<Bool> {
        Binding(get: { self.wants(kind) }, set: { self.set(kind, $0) })
    }

    private static func key(_ name: String) -> String { "notch.peek.\(name)" }
}

extension NotchPeekKind {
    var settingsTitle: String {
        switch self {
        case .taskCompleted: "Completing a task"
        case .meeting: "Meetings starting"
        case .agent: "Agent runs that finish or need you"
        case .track: "Track changes"
        case .connectivity: "Going offline and back online"
        case .audioOutput: "Audio output changes"
        case .deadline: "Deadline countdowns"
        case .welcomeBack: "Welcome back"
        }
    }

    var settingsNote: String? {
        switch self {
        case .taskCompleted: "Google tasks you complete in Eave."
        case .meeting: "A minute before and as a timed event starts."
        case .agent: nil
        case .track: "Needs “Show what’s playing on the closed notch” on."
        case .connectivity: "Back online also sends queued Google changes right away."
        case .audioOutput: "Headphones, AirPods, speakers or a display, with the device's name."
        case .deadline: "Tasks, reminders and Canvas items 60 and 15 minutes before a timed deadline, and at 11 PM for ones due that day. Skipped while nudges are paused."
        case .welcomeBack: "After the Mac wakes or unlocks: the next meeting within 3 hours, or the top task."
        }
    }
}

/// Settings → Notch → Peeks.
struct NotchPeekSettingsSection: View {
    let preferences: NotchPeekPreferences

    var body: some View {
        @Bindable var preferences = preferences
        Section("Peeks") {
            Toggle("Show peeks", isOn: $preferences.enabled)
            Text("The closed notch widens for a few seconds to show an event, then returns. Peeks wait while the panel is open, and show icons only while privacy mode is on.")
                .font(JFont.caption).foregroundStyle(.secondary)
            ForEach(NotchPeekKind.allCases, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(kind.settingsTitle, isOn: preferences.binding(kind))
                    if let note = kind.settingsNote {
                        Text(note).font(JFont.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!preferences.enabled)
            }
        }
    }
}
