import AppKit
import EaveDomain
import Observation
import SwiftUI

// Owner: live activities stream (Eave 2.6 · Notch Platform). The live activities contract from ADR 0017. Other
// streams conform to `NotchActivityProvider` in their own files and register in NotchActivityRegistry.swift. Changes to
// these types affect every stream: coordinate them through the primary agent.

/// One thing the closed notch tab can show, such as the running timer, the deadline count or an agent run.
///
/// Activities are values. A provider rebuilds them from its own observable state each time `activities` is read, and
/// the tab renders them without provider views where it can: `Content` covers a symbol, a small badge symbol, text,
/// an image and an app icon. Use `.live` only for content that changes faster than once a minute, like timer digits.
struct NotchActivity: Identifiable, Sendable {
    typealias Priority = NotchActivityPriority
    typealias Width = NotchActivityLayout.Width

    /// A compact content slot. Text is one line and shrinks to 80 % before it truncates.
    enum Content: Sendable {
        /// An SF Symbol at the tab's text size.
        case symbol(String, tint: Color? = nil)
        /// A 9-point bold SF Symbol beside a count, such as the overdue mark. Its gap to the next slot is 4 points.
        case badge(String, tint: Color? = nil)
        case text(String, tint: Color? = nil)
        /// A 16-point image, such as album art. Keep it small; it is drawn every time the tab renders.
        case image(CGImage)
        /// The icon of an installed app, such as the agent's host app.
        case appIcon(bundleID: String)
        /// Arbitrary SwiftUI content, for values that tick (timer digits). The closure runs on the main actor each
        /// time the tab renders, so it must be cheap, and the view must observe only the state it shows: anything it
        /// reads re-renders just this slot, not the whole tab. Prefer the cases above.
        case live(NotchLiveContent)
    }

    enum Style: Sendable {
        /// The tab's callout semibold text.
        case standard
        /// Caption bold, for a headline that needs the room, such as "Focus complete".
        case headline
    }

    /// Unique within its provider. The center namespaces it with the provider ID.
    let id: String
    /// The provider that published it. ``NotchActivityCenter`` fills it in.
    var source = ""
    var priority: Priority
    /// The attached width it needs on its own. See ``NotchActivityLayout/Width``.
    var width: Width
    var leading: Content
    var trailing: Content?
    /// A shorter trailing form for when the full one doesn't fit the activity's share of the tab, such as "4" for
    /// "4 due" beside another activity. Without one, the trailing text shrinks to 80 % and then truncates.
    var compactTrailing: Content?
    /// Secondary text shown only on the wider floating tab of an unnotched display, such as "Short break".
    var detail: String?
    var style: Style = .standard
    /// What VoiceOver reads for this activity. Describe the state, and avoid values that change every second.
    var accessibilityLabel: String
    /// 0...1, drawn as a 2-point line under the content. A snapshot: providers rebuild it when it changes, so leave it
    /// nil for anything that moves more than once a minute and draw the progress in `.live` content instead.
    var progress: Double?
    var progressTint: Color?
    /// The module a click opens. Nil, or a module the person has hidden, makes the click behave like a tab click.
    var module: NotchModule?
    /// When it began or last changed meaningfully; newer activities lead within a priority. Keep it stable between
    /// reads, never `Date.now`, or the order flickers.
    var updated: Date
    /// The tab stops showing it after this moment. The tab re-evaluates at least once a minute, so a provider that
    /// needs an exact end (a 4-second charging flash) also clears it from its own state with a one-shot timer.
    var expires: Date?
    /// Inline controls, shown while the pointer rests on the activity (Pause, +5 min and Stop for the timer, Join for a
    /// meeting, Dismiss for an alert) and offered to VoiceOver as actions. As many as fit show, in order.
    var actions: [Action]
    /// Which ears it uses on the closed island (ADR 0022). `.split` puts `leading` left of the housing and `trailing`
    /// right of it; `.trailing` puts both on the right, as for the camera and microphone indicator.
    var island: NotchIslandLayout.Placement = .split

    /// One inline control on the hovered tab.
    struct Action: Identifiable, Sendable {
        let id: String
        /// Read by VoiceOver and shown as help, such as "Pause focus" or "Join Design review".
        let title: String
        let symbol: String
        /// Short visible text beside the symbol, such as "Join". Nil draws the symbol alone.
        var label: String?
        /// The accent-filled primary control, such as Join.
        var prominent = false
        let perform: @MainActor @Sendable () -> Void

        init(id: String, title: String, symbol: String, label: String? = nil, prominent: Bool = false,
             perform: @escaping @MainActor @Sendable () -> Void) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.label = label
            self.prominent = prominent
            self.perform = perform
        }

        var width: NotchActivityLayout.ControlWidth { label == nil ? .icon : .labelled }

        /// Dismiss, for alerts.
        static func dismiss(_ subject: String, perform: @escaping @MainActor @Sendable () -> Void) -> Self {
            Self(id: "dismiss", title: "Dismiss \(subject)", symbol: "xmark", perform: perform)
        }
    }

    init(id: String, priority: Priority, width: Width, leading: Content, trailing: Content? = nil,
         compactTrailing: Content? = nil, detail: String? = nil, style: Style = .standard, accessibilityLabel: String, progress: Double? = nil,
         progressTint: Color? = nil, module: NotchModule? = nil, updated: Date, expires: Date? = nil,
         actions: [Action] = [], island: NotchIslandLayout.Placement = .split) {
        self.id = id
        self.priority = priority
        self.width = width
        self.leading = leading
        self.trailing = trailing
        self.compactTrailing = compactTrailing
        self.detail = detail
        self.style = style
        self.accessibilityLabel = accessibilityLabel
        self.progress = progress
        self.progressTint = progressTint
        self.module = module
        self.updated = updated
        self.expires = expires
        self.actions = actions
        self.island = island
    }

    /// The identifier across every provider.
    var key: String { "\(source)/\(id)" }

    var entry: NotchActivityLayout.Entry {
        .init(id: key, priority: priority, width: width, updated: updated, expires: expires)
    }

    var islandItem: NotchIslandLayout.Item {
        .init(id: key, priority: priority, width: width, hasTrailing: trailing != nil, placement: island)
    }
}

/// A documented escape hatch for ``NotchActivity/Content/live(_:)``.
struct NotchLiveContent: Sendable {
    let render: @MainActor @Sendable () -> AnyView

    init<V: View>(@ViewBuilder _ content: @escaping @MainActor @Sendable () -> V) {
        render = { AnyView(content()) }
    }
}

/// Publishes activities for the closed tab.
///
/// Conform an `@Observable` class (or a plain class whose `activities` reads only observable state, as the built-in
/// providers do). `activities` is computed on the main actor whenever the tab renders, and SwiftUI observation
/// re-renders the tab when anything it read changes, so derive it from state and keep it cheap. Don't start work from
/// the getter. A provider must not retain ``NotchController`` strongly.
@MainActor
protocol NotchActivityProvider: AnyObject {
    /// Stable and unique, such as "eave.timer" or "eave.shelf".
    var providerID: String { get }
    var activities: [NotchActivity] { get }
}

/// The merged activities of every registered provider, and the closed tab's choice among them.
///
/// A provider that watches the system (audio devices, power) also conforms to ``NotchService``: the center forwards
/// `notchDidStart()` and `notchDidStop()` to it, so it starts nothing in gallery renders or while the notch is stopped.
@Observable @MainActor
final class NotchActivityCenter {
    private(set) var providers: [any NotchActivityProvider] = []
    /// Transient peeks on the closed island (ADR 0023). Also registered as the `eave.peek` provider.
    let peeks = NotchPeekCenter()
    @ObservationIgnored private var started = false

    /// Adds a provider, replacing any with the same ID.
    func register(_ provider: any NotchActivityProvider) {
        unregister(provider.providerID)
        providers.append(provider)
        if started { (provider as? any NotchService)?.notchDidStart() }
    }

    func unregister(_ providerID: String) {
        for provider in providers where provider.providerID == providerID {
            if started { (provider as? any NotchService)?.notchDidStop() }
        }
        providers.removeAll { $0.providerID == providerID }
    }

    /// Called by ``NotchController/start()`` and ``NotchController/stop()``.
    func notchDidStart() {
        guard !started else { return }
        started = true
        for case let service as any NotchService in providers { service.notchDidStart() }
        peeks.notchDidStart()
    }

    func notchDidStop() {
        guard started else { return }
        started = false
        for case let service as any NotchService in providers { service.notchDidStop() }
        peeks.notchDidStop()
    }

    /// Every current activity: highest priority first, then the most recent.
    func activities(at now: Date) -> [NotchActivity] {
        let all = merged()
        let byKey = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return NotchActivityLayout.ordered(all.map(\.entry), now: now).compactMap { byKey[$0.id] }
    }

    /// What the closed tab shows. See ``NotchActivityLayout/resolve(_:now:cue:cuePending:preview:previewReserved:maximumWidth:)``.
    func compactLayout(at now: Date, cue: Bool, cuePending: Bool, preview: () -> Bool, previewReserved: Bool,
                       maximumWidth: CGFloat) -> NotchCompactLayout {
        let all = merged()
        let byKey = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let selection = NotchActivityLayout.resolve(all.map(\.entry), now: now, cue: cue, cuePending: cuePending,
                                                    preview: preview, previewReserved: previewReserved,
                                                    maximumWidth: maximumWidth)
        return NotchCompactLayout(selection: selection, activities: selection.shown.compactMap { byKey[$0.id] })
    }

    /// What the closed island shows (ADR 0022). The tab kind (cue, activities, preview or idle) follows the same
    /// priorities as the side tab; the activities and ear widths come from ``NotchIslandLayout/resolve(_:maximumEar:)``.
    /// - Parameter maximumEar: the widest either ear may be.
    func islandLayout(at now: Date, cue: Bool, cuePending: Bool, preview: () -> Bool, previewReserved: Bool,
                      maximumEar: CGFloat) -> NotchIslandCompact {
        let all = merged()
        let byKey = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = all.map(\.entry)
        // Which activities share the tab and the side tab's width don't decide anything here; only the tab kind does.
        let legacy = NotchActivityLayout.resolve(entries, now: now, cue: cue, cuePending: cuePending, preview: preview,
                                                 previewReserved: previewReserved)
        guard case .activities = legacy.tab else {
            return NotchIslandCompact(tab: legacy.tab, selection: .empty, primary: nil, secondary: nil,
                                      detachedWidth: legacy.detachedWidth)
        }
        let ordered = NotchActivityLayout.ordered(entries, now: now).compactMap { byKey[$0.id] }
        let selection = NotchIslandLayout.resolve(ordered.map(\.islandItem), maximumEar: maximumEar)
        return NotchIslandCompact(tab: legacy.tab, selection: selection,
                                  primary: selection.primary.flatMap { byKey[$0.id] },
                                  secondary: selection.secondary.flatMap { byKey[$0.id] },
                                  detachedWidth: legacy.detachedWidth)
    }

    private func merged() -> [NotchActivity] {
        providers.flatMap { provider in
            provider.activities.map { activity in
                var activity = activity
                activity.source = provider.providerID
                return activity
            }
        }
    }
}

struct NotchCompactLayout {
    let selection: NotchActivityLayout.Selection
    /// The shown activities, leading first.
    let activities: [NotchActivity]
}

/// The closed island's content (ADR 0022): the tab kind, and for `.activities` the primary activity split across the
/// ears and the second activity's glyph beside it.
struct NotchIslandCompact {
    let tab: NotchActivityLayout.Tab
    /// `.empty` unless `tab` is `.activities`.
    let selection: NotchIslandLayout.Selection
    let primary: NotchActivity?
    let secondary: NotchActivity?
    /// The floating tab's width, kept for the unnotched fallback.
    let detachedWidth: CGFloat
}

/// What the closed tab reports to the controller after each change.
struct NotchCompactStrip: Equatable {
    /// The side tab's width. On the island it is the whole island, `leadingWidth + housingWidth + trailingWidth`.
    var width: CGFloat
    var detachedWidth: CGFloat
    /// The timer digits are on screen, so the display clock must tick (2.5 display-clock rule).
    var showsTimer: Bool
    /// The pointer rests on an activity that shows inline controls. The hover preview waits while it's true, so the
    /// controls stay usable; a click still opens the activity's module.
    var holdsHover = false
    /// Island (ADR 0022): the widths of the left and right ears beside the housing. Zero for the legacy side tab, and
    /// both zero on the island when nothing shows, so it hides in the hardware. From ``NotchIslandLayout``, each at
    /// most `NotchPresentation.compactMaximumWidth`. The island spans from `leadingWidth` left of the housing's left
    /// edge to `trailingWidth` right of its right edge; the ears may differ.
    var leadingWidth: CGFloat = 0
    var trailingWidth: CGFloat = 0

    static let empty = NotchCompactStrip(width: NotchActivityLayout.Width.minimal.rawValue,
                                         detachedWidth: NotchActivityLayout.detachedWidth, showsTimer: false)
}
