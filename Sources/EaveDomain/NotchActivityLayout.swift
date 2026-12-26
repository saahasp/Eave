import CoreGraphics
import Foundation

// Owner: live activities stream (Eave 2.6 · Notch Platform). The pure half of the activities contract in ADR 0017:
// ordering, which activities the closed tab shows, and the tab's width. `Sources/Eave/NotchActivities.swift` holds
// the app half (the activity value, providers and the center).

/// How strongly a live activity claims the closed notch tab (ADR 0017).
public enum NotchActivityPriority: Int, Comparable, CaseIterable, Sendable {
    /// A background signal, such as the deadline count or the weather. Shown only while nothing critical or live is.
    case ambient
    /// Something ongoing that the person started: the focus timer, playback, a stopwatch or an agent run.
    case live
    /// Needs attention now: a completed timer waiting for the next step, a meeting about to start, low battery.
    case critical

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum NotchActivityLayout {
    /// The attached tab width an activity needs on its own, including the tab's side padding. The values are the
    /// widths ADR 0001 and ADR 0003 already validated beside the hardware housing.
    public enum Width: CGFloat, CaseIterable, Sendable {
        /// A symbol or a short number: the task badge.
        case minimal = 32
        /// A small symbol and a short label, such as "2 due".
        case short = 72
        /// A symbol and timer digits, or a short title.
        case standard = 112
        /// A headline such as "Focus complete".
        case wide = 156
    }

    /// The closed tab never shows more than two activities side by side.
    public static let maximumShown = 2
    /// The widest attached tab that two activities may make, so the tab covers few menu bar status items.
    public static let maximumCombinedWidth: CGFloat = 228
    /// The completion cue's attached width.
    public static let cueWidth: CGFloat = 156
    /// The width the opt-in calendar preview reserves while nothing live shows, even before an event loads.
    public static let previewWidth: CGFloat = Width.standard.rawValue
    /// The floating tab's width on an unnotched display, for one activity or none, and for two.
    public static let detachedWidth: CGFloat = 196
    public static let detachedPairWidth: CGFloat = 300

    /// One activity, reduced to what ordering and layout need.
    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: String
        public let priority: NotchActivityPriority
        public let width: Width
        /// When the activity began or last changed meaningfully. Stable between renders; never "now".
        public let updated: Date
        public let expires: Date?

        public init(id: String, priority: NotchActivityPriority, width: Width, updated: Date, expires: Date? = nil) {
            self.id = id
            self.priority = priority
            self.width = width
            self.updated = updated
            self.expires = expires
        }

        public func isCurrent(at now: Date) -> Bool { expires.map { $0 > now } ?? true }
    }

    /// What the closed tab shows, in priority order: the completion cue, critical and live activities, the opt-in
    /// calendar preview, ambient activities, then the idle task badge (ADR 0001, ADR 0004, ADR 0017).
    public enum Tab: Equatable, Sendable {
        case cue
        case activities([String])
        case preview
        case idle
    }

    public struct Selection: Equatable, Sendable {
        public let tab: Tab
        /// The activities on the tab, leading first. Empty unless `tab` is `.activities`.
        public let shown: [Entry]
        /// The attached tab width.
        public let width: CGFloat
        /// The floating tab width on an unnotched display.
        public let detachedWidth: CGFloat
        /// Current activities of the shown tier (critical and live together, or ambient) that didn't fit. Ambient
        /// activities waiting behind live work aren't counted.
        public var overflow = 0
        /// The "+N" badge for `overflow` is drawn, at the tab's outer edge. `width` includes its room.
        public var showsOverflow = false
    }

    /// Current activities, highest priority first, then the most recently updated, then by identifier so the order
    /// never flickers. Expired activities are dropped.
    public static func ordered(_ entries: [Entry], now: Date) -> [Entry] {
        entries.filter { $0.isCurrent(at: now) }.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.updated != rhs.updated { return lhs.updated > rhs.updated }
            return lhs.id < rhs.id
        }
    }

    /// The activities that share the tab. Critical and live activities share it with each other, and ambient
    /// activities only with each other. The second activity shows only when both fit within `maximumWidth`, which is
    /// the widest tab that still attaches beside the housing (``NotchGeometry/maximumCompactWidth(screen:topInset:left:right:)``),
    /// and within ``maximumCombinedWidth``. The first always shows; geometry falls back as before if it doesn't fit.
    public static func strip(_ entries: [Entry], now: Date, maximumWidth: CGFloat = .infinity) -> [Entry] {
        strip(tier: tier(entries, now: now), maximumWidth: maximumWidth)
    }

    /// The current activities that may share the tab with the first: its own tier, in order.
    private static func tier(_ entries: [Entry], now: Date) -> [Entry] {
        let ordered = ordered(entries, now: now)
        guard let first = ordered.first else { return [] }
        return ordered.filter { ($0.priority == .ambient) == (first.priority == .ambient) }
    }

    private static func strip(tier: [Entry], maximumWidth: CGFloat) -> [Entry] {
        guard let first = tier.first else { return [] }
        guard tier.count > 1 else { return [first] }
        let second = tier[1]
        let fits = first.width.rawValue + second.width.rawValue <= min(maximumWidth, maximumCombinedWidth)
        return fits ? Array(tier.prefix(maximumShown)) : [first]
    }

    /// Chooses the closed tab's content and width.
    /// - Parameters:
    ///   - cue: the completion cue is displayed (the tab is closed and a cue is pending).
    ///   - cuePending: a completion cue exists, displayed or not. It reserves ``cueWidth``.
    ///   - preview: whether the opt-in calendar preview has an event. Evaluated only when no critical or live activity
    ///     claims the tab.
    ///   - previewReserved: the calendar preview preference is on.
    ///   - maximumWidth: the widest tab that still attaches beside the housing; infinite when unnotched.
    public static func resolve(_ entries: [Entry], now: Date, cue: Bool, cuePending: Bool, preview: () -> Bool,
                               previewReserved: Bool, maximumWidth: CGFloat = .infinity) -> Selection {
        let tier = tier(entries, now: now)
        let chosen = strip(tier: tier, maximumWidth: maximumWidth)
        let tab: Tab
        if cue {
            tab = .cue
        } else if let first = chosen.first, first.priority != .ambient {
            tab = .activities(chosen.map(\.id))
        } else if previewReserved && preview() {
            tab = .preview
        } else if !chosen.isEmpty {
            tab = .activities(chosen.map(\.id))
        } else {
            tab = .idle
        }
        let shown = if case .activities = tab { chosen } else { [Entry]() }
        var width = compactWidth(shown: shown.map(\.width), cue: cue || cuePending, previewReserved: previewReserved)
        let overflow = shown.isEmpty ? 0 : tier.count - shown.count
        // The badge takes room of its own, and only while the tab still attaches and stays within the combined cap.
        let needed = shown.reduce(0) { $0 + $1.width.rawValue } + overflowBadgeWidth
        let showsOverflow = overflow > 0 && needed <= min(maximumWidth, maximumCombinedWidth)
        if showsOverflow { width = max(width, needed) }
        return Selection(tab: tab, shown: shown, width: width,
                         detachedWidth: shown.count > 1 ? detachedPairWidth : detachedWidth,
                         overflow: overflow, showsOverflow: showsOverflow)
    }

    /// The room the "+N" badge takes beside the activities.
    public static let overflowBadgeWidth: CGFloat = 20

    /// The width an inline control needs on the hovered tab, including its gap.
    public enum ControlWidth: CGFloat, Sendable {
        /// A symbol button, such as Pause or Dismiss.
        case icon = 26
        /// A short labelled button, such as Join.
        case labelled = 56
    }

    /// The widest the tab grows while the pointer rests on an activity with inline controls.
    public static let maximumHoverWidth: CGFloat = 280

    /// The hovered tab: one activity and the inline controls that fit beside it.
    public struct Hover: Equatable, Sendable {
        /// How many of the requested controls show, from the first. Zero means the tab doesn't expand.
        public let controls: Int
        public let width: CGFloat
        public let detachedWidth: CGFloat
    }

    /// Expands the hovered activity into inline controls, in order, as many as fit within `maximumWidth` (the widest
    /// tab that still attaches beside the housing) and ``maximumHoverWidth``. The other activity steps aside while
    /// the pointer stays.
    public static func hover(_ width: Width, controls: [ControlWidth], maximumWidth: CGFloat = .infinity) -> Hover {
        let limit = min(maximumWidth, maximumHoverWidth)
        var total = width.rawValue
        var count = 0
        for control in controls {
            guard total + control.rawValue <= limit else { break }
            total += control.rawValue
            count += 1
        }
        let extra = total - width.rawValue
        return Hover(controls: count, width: total, detachedWidth: min(detachedPairWidth, detachedWidth + extra))
    }

    /// The attached tab width. It only grows for content that needs it, so text stays wholly visible beside the
    /// housing (ADR 0001, ADR 0003). With the built-in activities it matches ``NotchAgenda/compactWidth(cue:completedWaiting:timer:calendarPreference:deadlines:)``.
    public static func compactWidth(shown: [Width], cue: Bool, previewReserved: Bool) -> CGFloat {
        let activities = shown.prefix(maximumShown).reduce(0) { $0 + $1.rawValue }
        return max(cue ? cueWidth : 0, previewReserved ? previewWidth : 0, activities, Width.minimal.rawValue)
    }

    /// The compact tab frame part way through a width change. Each edge eases independently, so the edge anchored to
    /// the housing stays fixed and only the outer edge moves.
    public static func compactTransition(from start: CGRect, to end: CGRect, fraction: CGFloat) -> CGRect {
        let t = min(1, max(0, fraction))
        let eased = t * t * (3 - 2 * t)
        let minX = start.minX + (end.minX - start.minX) * eased
        let maxX = start.maxX + (end.maxX - start.maxX) * eased
        return CGRect(x: minX, y: end.minY, width: maxX - minX, height: end.height)
    }

    /// Whether a compact frame change can animate: same row and the same anchored edge. A change of side jumps.
    public static func canAnimateCompact(from start: CGRect, to end: CGRect) -> Bool {
        start != end && abs(start.minY - end.minY) < 1 && abs(start.height - end.height) < 1
            && (abs(start.minX - end.minX) < 1 || abs(start.maxX - end.maxX) < 1)
    }
}

