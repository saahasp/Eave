import CoreGraphics
import Foundation

// Owner: shell stream (Eave 2.6 · Notch Platform). The pure half of notch interaction: the stage state machine with
// its timings, swipe and wheel recognition, module navigation, proximity growth, corner radii and motion presets.
// `Sources/Eave/Notch.swift` feeds it pointer, click, key and gesture events and applies the stage it settles on.

/// How far the notch is open. Stages are ordered, so `stage >= .peek` means a panel shows.
public enum NotchStage: Int, Comparable, CaseIterable, Sendable {
    /// The closed tab at rest.
    case collapsed
    /// The closed tab, grown slightly because the pointer is approaching it.
    case compact
    /// A short hover preview: the top of the panel, revealed part way.
    case peek
    /// The full panel.
    case expanded

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var showsPanel: Bool { self >= .peek }
}

/// Where the pointer is, relative to the notch's surfaces.
public enum NotchPointer: Equatable, Sendable {
    case away
    /// Outside the tab but approaching it. The value is the proximity, above 0 and at most 1.
    case near(CGFloat)
    case tab
    case panel

    public var onNotch: Bool { self == .tab || self == .panel }

    public var isNear: Bool {
        if case let .near(value) = self { return value > 0 }
        return false
    }

    public var proximity: CGFloat {
        switch self {
        case .away, .panel: 0
        case let .near(value): value
        case .tab: 1
        }
    }
}

/// The single pending timer. Only one waits at a time; scheduling another replaces it.
public enum NotchInteractionTimer: Equatable, Sendable {
    /// Hover dwell on the tab, before the peek (or the full panel when peeking is off).
    case activate
    /// Continued hover while peeking, before the full panel.
    case expand
    /// The grace period after the pointer leaves an unpinned panel.
    case close
    /// Press and hold on the tab.
    case hold
}

public enum NotchSwipe: Equatable, Sendable {
    /// Directions are the fingers' motion, whatever the scrolling direction setting.
    case up, down, left, right
}

/// The configurable rules the machine follows. Defaults reproduce Eave 2.5 timing.
public struct NotchInteractionConfig: Equatable, Sendable {
    public var opensOnHover: Bool
    /// Show a peek before the full panel. Off opens the full panel straight after the activation delay.
    public var peeks: Bool
    /// Collapse an unpinned full panel when the pointer leaves. A peek always collapses when the pointer leaves.
    public var closesOnExit: Bool
    public var clickEnabled: Bool
    public var holdEnabled: Bool
    public var dismissesOnOutsideClick: Bool
    public var hapticsEnabled: Bool
    public var activationDelay: TimeInterval
    public var expandDelay: TimeInterval
    public var closeDelay: TimeInterval
    public var holdDuration: TimeInterval

    public static let activationRange: ClosedRange<TimeInterval> = 0...1
    public static let expandRange: ClosedRange<TimeInterval> = 0.2...2
    public static let closeRange: ClosedRange<TimeInterval> = 0...2
    public static let standardActivation: TimeInterval = 0.18
    public static let standardExpand: TimeInterval = 0.6
    public static let standardClose: TimeInterval = 0.26
    public static let standardHold: TimeInterval = 0.45

    public init(opensOnHover: Bool = true, peeks: Bool = true, closesOnExit: Bool = true, clickEnabled: Bool = true,
                holdEnabled: Bool = true, dismissesOnOutsideClick: Bool = true, hapticsEnabled: Bool = true,
                activationDelay: TimeInterval = Self.standardActivation, expandDelay: TimeInterval = Self.standardExpand,
                closeDelay: TimeInterval = Self.standardClose, holdDuration: TimeInterval = Self.standardHold) {
        self.opensOnHover = opensOnHover
        self.peeks = peeks
        self.closesOnExit = closesOnExit
        self.clickEnabled = clickEnabled
        self.holdEnabled = holdEnabled
        self.dismissesOnOutsideClick = dismissesOnOutsideClick
        self.hapticsEnabled = hapticsEnabled
        self.activationDelay = Self.clamp(activationDelay, Self.activationRange, Self.standardActivation)
        self.expandDelay = Self.clamp(expandDelay, Self.expandRange, Self.standardExpand)
        self.closeDelay = Self.clamp(closeDelay, Self.closeRange, Self.standardClose)
        self.holdDuration = Self.clamp(holdDuration, 0.2...1.5, Self.standardHold)
    }

    private static func clamp(_ value: TimeInterval, _ range: ClosedRange<TimeInterval>,
                              _ fallback: TimeInterval) -> TimeInterval {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

public enum NotchInteractionEvent: Equatable, Sendable {
    case pointer(NotchPointer)
    case timerFired(NotchInteractionTimer)
    /// A primary click on the tab, or on an activity that opens the module already showing.
    case click
    case pressBegan
    case pressEnded
    /// A click in another app or another window while a panel shows.
    case outsideClick
    case escape
    case swipe(NotchSwipe)
    /// A two-finger touch began on the closed tab while a track swipe is possible: hover waits until it ends.
    case swipeBegan
    /// The fingers lifted. `consumed` when the gesture skipped a track, so hover stays off until the pointer leaves.
    case swipeEnded(consumed: Bool)
    /// The global keyboard shortcut.
    case toggle
    /// Code outside the shell opened a module, such as an activity click, a file drag or `show(module:pinned:)`.
    case open(pinned: Bool)
    case pin(Bool)
    /// The collapse button, or a module that closes the notch.
    case dismiss
    /// The collapse animation finished.
    case retracted
    /// The panel was torn down without animation: a screen change, sleep or a setting that hides it.
    case reset
}

public enum NotchInteractionEffect: Equatable, Sendable {
    case schedule(NotchInteractionTimer, after: TimeInterval)
    case cancelTimer
    case haptic
}

/// Everything the machine remembers between events.
public struct NotchInteractionState: Equatable, Sendable {
    public private(set) var stage: NotchStage = .collapsed
    public private(set) var pinned = false
    /// Hover is ignored until the pointer leaves, after the person explicitly closed the notch under the pointer.
    public private(set) var suppressed = false
    public private(set) var pointer: NotchPointer = .away
    /// While a collapse animation runs, the stage it left, so returning the pointer reopens it.
    public private(set) var retracting: NotchStage?
    public private(set) var pending: NotchInteractionTimer?
    public private(set) var pressing = false
    /// Press and hold opened the panel, so the click that ends the press is consumed.
    public private(set) var holdOpened = false
    /// Two fingers rest on the closed tab for a possible track swipe, so the hover dwell waits.
    public private(set) var swiping = false

    public init() {}

    /// The stage the panel is showing or returning to.
    public var visibleStage: NotchStage { retracting ?? stage }
    public var collapsing: Bool { retracting != nil }

    /// Consumes the click that ends a press and hold. Returns true when the caller should ignore that click.
    public mutating func consumeHeldClick() -> Bool {
        guard holdOpened else { return false }
        holdOpened = false
        return true
    }

    /// Drops the pending timer without an effect, for a resize drag that takes over the pointer. The caller cancels
    /// its own timer and reports the pointer again when the drag ends.
    public mutating func cancelPending() { pending = nil }

    /// Applies one event and returns the side effects for the caller to run, in order.
    public mutating func handle(_ event: NotchInteractionEvent, config: NotchInteractionConfig) -> [NotchInteractionEffect] {
        var effects: [NotchInteractionEffect] = []
        switch event {
        case let .pointer(next):
            pointerMoved(to: next, config: config, effects: &effects)
        case let .timerFired(timer):
            guard pending == timer else { return [] }
            pending = nil
            fire(timer, config: config, effects: &effects)
        case .click:
            // A click always ends a press, even when the release never reached the press monitor.
            pressing = false
            if consumeHeldClick() { return [] }
            guard config.clickEnabled else {
                if pending == .hold { cancel(effects: &effects) }
                return effects
            }
            if stage == .expanded, pinned {
                collapse(suppressing: pointer.onNotch, effects: &effects)
            } else {
                open(pinned: true, effects: &effects)
            }
        case .pressBegan:
            pressing = true
            holdOpened = false
            if config.holdEnabled, stage < .expanded { schedule(.hold, after: config.holdDuration, effects: &effects) }
        case .pressEnded:
            pressing = false
            if pending == .hold {
                cancel(effects: &effects)
                if stage <= .compact, pointer == .tab, config.opensOnHover, !suppressed {
                    schedule(.activate, after: config.activationDelay, effects: &effects)
                }
            }
        case .outsideClick:
            guard config.dismissesOnOutsideClick, stage.showsPanel, !pinned else { return [] }
            collapse(suppressing: false, effects: &effects)
        case .escape:
            if stage.showsPanel || pending == .activate { collapse(suppressing: pointer.onNotch, effects: &effects) }
        case let .swipe(direction):
            switch direction {
            case .down where stage < .expanded:
                open(pinned: false, effects: &effects)
                if config.hapticsEnabled { effects.append(.haptic) }
            case .up where stage.showsPanel:
                collapse(suppressing: pointer.onNotch, effects: &effects)
            default: break
            }
        case .swipeBegan:
            guard stage <= .compact else { return [] }
            swiping = true
            if pending == .activate { cancel(effects: &effects) }
        case let .swipeEnded(consumed):
            guard swiping else { return [] }
            swiping = false
            if consumed {
                // The track changed under the pointer; opening now would cover what the person just did.
                suppressed = pointer.onNotch
            } else if stage <= .compact, pointer == .tab, config.opensOnHover, !suppressed, retracting == nil,
                      pending == nil {
                schedule(.activate, after: config.activationDelay, effects: &effects)
            }
        case .toggle:
            if stage.showsPanel { collapse(suppressing: pointer.onNotch, effects: &effects) }
            else { open(pinned: true, effects: &effects) }
        case let .open(pin):
            open(pinned: pin || (stage == .expanded && pinned), effects: &effects)
        case let .pin(pin):
            if pin {
                if stage < .expanded { open(pinned: true, effects: &effects) }
                else {
                    pinned = true
                    if pending == .close { cancel(effects: &effects) }
                }
            } else if stage == .expanded {
                pinned = false
                if !pointer.onNotch, config.closesOnExit { schedule(.close, after: config.closeDelay, effects: &effects) }
            }
        case .dismiss:
            if stage.showsPanel || pending != nil { collapse(suppressing: pointer.onNotch, effects: &effects) }
        case .retracted:
            retracting = nil
        case .reset:
            if pending != nil { effects.append(.cancelTimer) }
            let pointer = pointer
            self = NotchInteractionState()
            self.pointer = pointer
            stage = pointer.isNear ? .compact : .collapsed
        }
        return effects
    }

    private mutating func pointerMoved(to next: NotchPointer, config: NotchInteractionConfig,
                                       effects: inout [NotchInteractionEffect]) {
        pointer = next
        if !next.onNotch { suppressed = false }
        let hoverAllowed = config.opensOnHover && !suppressed

        if stage <= .compact {
            if let previous = retracting, next.onNotch, hoverAllowed {
                // The pointer came back while the panel was still closing: reopen it where it was, without a dwell.
                retracting = nil
                stage = previous
                if previous == .peek { schedule(.expand, after: config.expandDelay, effects: &effects) }
                return
            }
            stage = next.isNear ? .compact : .collapsed
            if next == .tab, hoverAllowed, retracting == nil, !swiping {
                if pending != .activate, pending != .hold {
                    schedule(.activate, after: config.activationDelay, effects: &effects)
                }
            } else if pending == .activate {
                cancel(effects: &effects)
            }
            return
        }

        if next.onNotch {
            if pending == .close { cancel(effects: &effects) }
            if stage == .peek, pending == nil, config.opensOnHover {
                schedule(.expand, after: config.expandDelay, effects: &effects)
            }
        } else if !pinned, stage == .peek || config.closesOnExit {
            if pending != .close { schedule(.close, after: config.closeDelay, effects: &effects) }
        } else if pending == .expand {
            cancel(effects: &effects)
        }
    }

    private mutating func fire(_ timer: NotchInteractionTimer, config: NotchInteractionConfig,
                               effects: inout [NotchInteractionEffect]) {
        switch timer {
        case .activate:
            guard stage <= .compact, pointer == .tab, config.opensOnHover, !suppressed, !swiping else { return }
            pinned = false
            retracting = nil
            if config.peeks {
                stage = .peek
                schedule(.expand, after: config.expandDelay, effects: &effects)
            } else {
                stage = .expanded
            }
            if config.hapticsEnabled { effects.append(.haptic) }
        case .expand:
            guard stage == .peek, pointer.onNotch else { return }
            stage = .expanded
        case .close:
            guard stage.showsPanel, !pinned, !pointer.onNotch, stage == .peek || config.closesOnExit else { return }
            collapse(suppressing: false, effects: &effects)
        case .hold:
            guard pressing, config.holdEnabled, stage < .expanded else { return }
            stage = .expanded
            pinned = false
            retracting = nil
            holdOpened = true
            if config.hapticsEnabled { effects.append(.haptic) }
        }
    }

    private mutating func open(pinned pin: Bool, effects: inout [NotchInteractionEffect]) {
        if pending != nil { cancel(effects: &effects) }
        stage = .expanded
        pinned = pin
        retracting = nil
        suppressed = false
        swiping = false
    }

    private mutating func collapse(suppressing: Bool, effects: inout [NotchInteractionEffect]) {
        if pending != nil { cancel(effects: &effects) }
        if stage.showsPanel { retracting = stage }
        stage = pointer.isNear ? .compact : .collapsed
        pinned = false
        suppressed = suppressing
    }

    private mutating func schedule(_ timer: NotchInteractionTimer, after delay: TimeInterval,
                                   effects: inout [NotchInteractionEffect]) {
        pending = timer
        effects.append(.schedule(timer, after: delay))
    }

    private mutating func cancel(effects: inout [NotchInteractionEffect]) {
        pending = nil
        effects.append(.cancelTimer)
    }
}

/// Turns trackpad scroll phases into one swipe per gesture.
public struct NotchSwipeRecognizer: Sendable {
    public static let threshold: CGFloat = 26
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var recognized = false

    public init() {}

    public mutating func begin() {
        dx = 0
        dy = 0
        recognized = false
    }

    /// Adds one scroll step in finger terms: positive `fingerX` is rightward and positive `fingerY` downward.
    /// Returns a swipe once per gesture, when one axis clearly dominates and passes the threshold.
    public mutating func add(fingerX: CGFloat, fingerY: CGFloat) -> NotchSwipe? {
        guard !recognized, fingerX.isFinite, fingerY.isFinite else { return nil }
        dx += fingerX
        dy += fingerY
        let horizontal = abs(dx)
        let vertical = abs(dy)
        if vertical >= Self.threshold, vertical > horizontal * 1.5 {
            recognized = true
            return dy > 0 ? .down : .up
        }
        if horizontal >= Self.threshold, horizontal > vertical * 1.5 {
            recognized = true
            return dx > 0 ? .right : .left
        }
        return nil
    }

    /// Finger motion from an AppKit scroll delta. With natural scrolling the delta already follows the fingers.
    public static func fingers(deltaX: CGFloat, deltaY: CGFloat, directionInverted: Bool) -> (x: CGFloat, y: CGFloat) {
        directionInverted ? (deltaX, deltaY) : (-deltaX, -deltaY)
    }
}

public enum NotchTrackSkip: Equatable, Sendable {
    case next, previous
}

// Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: the rubber band `x·18/(18+|x|·0.35)`, the 70-point
// commit and the 1.4 axis dominance (Veylit's island scroll handling in src/Island.swift). Here it works in finger
// terms and hands vertical gestures back to the open and close swipes.

/// A two-finger sideways swipe on the closed island while music plays: the island stretches toward the fingers with
/// growing resistance, and past ``commitDistance`` the gesture skips a track once. Fingers left go to the next track,
/// like turning a page (``NotchModuleNavigation/offset(for:)``).
public struct NotchTrackSwipe: Equatable, Sendable {
    /// Finger travel that skips a track.
    public static let commitDistance: CGFloat = 70
    /// The horizontal travel must be this many times the vertical travel to stretch.
    public static let dominance: CGFloat = 1.4
    /// The stretch never reaches this, however far the fingers go.
    public static var maximumStretch: CGFloat { softness / resistance }
    private static let softness: CGFloat = 18
    private static let resistance: CGFloat = 0.35

    public enum Step: Equatable, Sendable {
        /// Stretch the island by this many points: negative toward the left.
        case stretch(CGFloat)
        /// Skip once and spring back.
        case skip(NotchTrackSkip)
        /// Spring back without skipping.
        case release
    }

    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var stretching = false
    /// The gesture skipped or turned vertical; the rest of it is ignored.
    public private(set) var finished = true

    public init() {}

    public mutating func begin() {
        dx = 0
        dy = 0
        stretching = false
        finished = false
    }

    /// Adds one scroll step in finger terms (positive `fingerX` rightward, positive `fingerY` downward). Returns what
    /// the island should do, or nil when nothing changes.
    public mutating func add(fingerX: CGFloat, fingerY: CGFloat) -> Step? {
        guard !finished, fingerX.isFinite, fingerY.isFinite else { return nil }
        dx += fingerX
        dy += fingerY
        let horizontal = abs(dx)
        let vertical = abs(dy)
        if horizontal > vertical * Self.dominance {
            if horizontal > Self.commitDistance {
                finished = true
                stretching = false
                return .skip(dx < 0 ? .next : .previous)
            }
            stretching = true
            return .stretch(Self.stretch(for: dx))
        }
        // The same rule as ``NotchSwipeRecognizer``: once vertical clearly wins it opens or closes the notch instead.
        if vertical >= NotchSwipeRecognizer.threshold, vertical > horizontal * 1.5 {
            finished = true
            return release()
        }
        return nil
    }

    /// The fingers lifted or the gesture was cancelled.
    public mutating func end() -> Step? {
        finished = true
        return release()
    }

    private mutating func release() -> Step? {
        guard stretching else { return nil }
        stretching = false
        return .release
    }

    /// The rubber band: follows the fingers 1:1 at first, then resists more the further they go.
    public static func stretch(for distance: CGFloat) -> CGFloat {
        guard distance.isFinite else { return 0 }
        return distance * softness / (softness + abs(distance) * resistance)
    }

    /// The island's frame stretched by `amount`: the edge on that side moves out and the other edge stays.
    public static func stretched(_ frame: CGRect, by amount: CGFloat) -> CGRect {
        guard amount.isFinite, amount != 0 else { return frame }
        return CGRect(x: amount < 0 ? frame.minX + amount : frame.minX, y: frame.minY,
                      width: frame.width + abs(amount), height: frame.height)
    }
}

/// Moving between modules with arrows, ⌘1–9, swipes and the mouse wheel.
public enum NotchModuleNavigation {
    /// The module `offset` steps from `current`, stopping at the ends. Nil when there's nowhere to go.
    public static func neighbor<Module: Equatable>(of current: Module?, in modules: [Module], offset: Int) -> Module? {
        guard !modules.isEmpty, offset != 0 else { return nil }
        guard let current, let index = modules.firstIndex(of: current) else { return modules.first }
        let target = min(modules.count - 1, max(0, index + offset))
        return target == index ? nil : modules[target]
    }

    /// ⌘1 is the first visible module; ⌘9 is the ninth, or the last when there are fewer.
    public static func module<Module>(forDigit digit: Int, in modules: [Module]) -> Module? {
        guard (1...9).contains(digit), !modules.isEmpty else { return nil }
        if digit == 9 { return modules.count >= 9 ? modules[8] : modules.last }
        return modules.indices.contains(digit - 1) ? modules[digit - 1] : nil
    }

    /// A swipe's step through the modules: fingers left go forward, like turning a page.
    public static func offset(for swipe: NotchSwipe) -> Int {
        switch swipe {
        case .left: 1
        case .right: -1
        case .up, .down: 0
        }
    }

    /// A discrete mouse wheel click's step: wheel down (toward you) goes forward.
    public static func wheelOffset(deltaX: CGFloat, deltaY: CGFloat) -> Int {
        let delta = abs(deltaY) >= abs(deltaX) ? -deltaY : -deltaX
        guard delta.isFinite, abs(delta) >= 0.5 else { return 0 }
        return delta > 0 ? 1 : -1
    }
}

/// The closed tab's growth as the pointer approaches it.
public enum NotchProximity {
    /// The pointer starts to count from this far away, in points.
    public static let radius: CGFloat = 90
    /// Proximity changes in steps, so the tab's frame changes a few times per approach rather than on every move.
    public static let steps: CGFloat = 6
    public static let attachedGrowth = CGSize(width: 10, height: 3)
    public static let detachedGrowth = CGSize(width: 14, height: 4)
    /// Island (ADR 0022): half the width on each side of the housing, and the height downward.
    public static let islandGrowth = CGSize(width: 16, height: 8)

    /// 0 when the pointer is at least `radius` from the tab, rising to 1 at its edge, in sixths.
    public static func value(pointer: CGPoint, tab: CGRect, radius: CGFloat = Self.radius) -> CGFloat {
        guard pointer.x.isFinite, pointer.y.isFinite, !tab.isEmpty, radius > 0 else { return 0 }
        let dx = max(tab.minX - pointer.x, 0, pointer.x - tab.maxX)
        let dy = max(tab.minY - pointer.y, 0, pointer.y - tab.maxY)
        let distance = (dx * dx + dy * dy).squareRoot()
        let raw = max(0, 1 - distance / radius)
        return (raw * steps).rounded(.up) / steps
    }

    /// The tab grown by `proximity`. An attached tab keeps its edge at the housing and its top at the screen edge,
    /// grows outward no wider than `maximumWidth`, and grows down slightly. The island grows symmetrically about the
    /// housing center with its top pinned to the screen edge. A floating tab grows from its center.
    public static func grown(_ tab: CGRect, attachment: NotchGeometry.Attachment, proximity: CGFloat,
                             maximumWidth: CGFloat = .infinity) -> CGRect {
        let p = min(1, max(0, proximity.isFinite ? proximity : 0))
        guard p > 0, !tab.isEmpty else { return tab }
        let growth = switch attachment {
        case .detached: detachedGrowth
        case .island: islandGrowth
        case .left, .right: attachedGrowth
        }
        let width = max(tab.width, min(tab.width + growth.width * p, maximumWidth))
        let height = tab.height + growth.height * p
        let minY = tab.maxY - height
        switch attachment {
        case .right: return CGRect(x: tab.minX, y: minY, width: width, height: height)
        case .left: return CGRect(x: tab.maxX - width, y: minY, width: width, height: height)
        case .island, .detached: return CGRect(x: tab.midX - width / 2, y: minY, width: width, height: height)
        }
    }

    /// Whether a closed-tab frame change can ease rather than jump: the top edge stays and so does one side or the
    /// center (an island's ears changing width, or its proximity growth).
    public static func canMorph(from start: CGRect, to end: CGRect) -> Bool {
        start != end && abs(start.maxY - end.maxY) < 1
            && (abs(start.minX - end.minX) < 1 || abs(start.maxX - end.maxX) < 1 || abs(start.midX - end.midX) < 1)
    }

    /// The eased frame between two tab frames.
    public static func morph(from start: CGRect, to end: CGRect, fraction: CGFloat) -> CGRect {
        let t = min(1, max(0, fraction))
        let eased = t * t * (3 - 2 * t)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * eased }
        let minX = mix(start.minX, end.minX)
        let maxX = mix(start.maxX, end.maxX)
        let minY = mix(start.minY, end.minY)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: end.maxY - minY)
    }
}

/// Peek geometry: how much of the panel a peek reveals.
public enum NotchPeek {
    /// The module strip and the first lines of the module.
    public static let height: CGFloat = 96

    /// The reveal fraction that shows `height` points of a panel `expandedHeight` tall.
    public static func fraction(expandedHeight: CGFloat) -> CGFloat {
        guard expandedHeight.isFinite, expandedHeight > 0 else { return 1 }
        return min(1, max(0.05, height / expandedHeight))
    }

    /// Island (ADR 0022): the morph progress at which the island is `height` points taller than the housing, so a
    /// peek is `height + housingHeight` tall. `expandedHeight` is the open island's height, housing band included;
    /// the closed island is `housingHeight` tall. A peek is narrower too, part of the way along the same morph.
    public static func islandFraction(expandedHeight: CGFloat, housingHeight: CGFloat) -> CGFloat {
        let housing = housingHeight.isFinite ? max(0, housingHeight) : 0
        guard expandedHeight.isFinite, expandedHeight > housing else { return 1 }
        return min(1, max(0.05, height / (expandedHeight - housing)))
    }
}

/// What a click on the closed tab does.
public enum NotchClickAction: String, CaseIterable, Sendable {
    /// Expand what the tab or peek is showing: an activity's module, or the landing module.
    case expand
    /// Always open the landing module.
    case openLanding
}

/// How the panel looks where it floats rather than joining the hardware notch.
public enum NotchAppearance: String, CaseIterable, Sendable {
    case black
    case glass
    case translucent
}

/// Corner radii from the one corner radius preference, kept within limits the housing and tab heights allow.
/// The default preference reproduces 2.5: 12 points on attached corners, 21 on the floating panel, 15 on the
/// floating tab.
public struct NotchCornerRadii: Equatable, Sendable {
    public static let range: ClosedRange<CGFloat> = 4...24
    public static let standard: CGFloat = 12

    public let attachedPanel: CGFloat
    public let attachedTab: CGFloat
    public let detachedPanel: CGFloat
    public let detachedTab: CGFloat

    /// `tabHeight` is the closed tab's height; the tab's radius never exceeds half of it.
    public init(preference: CGFloat, tabHeight: CGFloat = 30) {
        let radius = preference.isFinite ? min(Self.range.upperBound, max(Self.range.lowerBound, preference)) : Self.standard
        let tabLimit = max(2, (tabHeight.isFinite ? tabHeight : 30) / 2)
        attachedPanel = radius
        attachedTab = min(radius, tabLimit)
        detachedPanel = radius + 9
        detachedTab = min(radius + 3, tabLimit)
    }
}

/// Reveal motion presets. `smooth` at normal speed is the 2.5 motion in ``NotchMotion``.
public enum NotchSpringPreset: String, CaseIterable, Sendable {
    case snappy
    case smooth
    case relaxed

    public static let speedRange: ClosedRange<Double> = 0.5...2

    var openDuration: TimeInterval {
        switch self {
        case .snappy: 0.24
        case .smooth: NotchMotion.openDuration
        case .relaxed: 0.5
        }
    }

    var closeDuration: TimeInterval {
        switch self {
        case .snappy: 0.14
        case .smooth: NotchMotion.closeDuration
        case .relaxed: 0.26
        }
    }

    var stiffness: Double {
        switch self {
        case .snappy: 8.6
        case .smooth: 7.4
        case .relaxed: 6.2
        }
    }

    var resize: TimeInterval {
        switch self {
        case .snappy: 0.16
        case .smooth: NotchMotion.resizeDuration
        case .relaxed: 0.3
        }
    }
}

/// One preset at one speed. The controller samples it on each display frame.
public struct NotchSpring: Equatable, Sendable {
    public let preset: NotchSpringPreset
    public let speed: Double

    public init(preset: NotchSpringPreset = .smooth, speed: Double = 1) {
        self.preset = preset
        self.speed = speed.isFinite ? min(NotchSpringPreset.speedRange.upperBound,
                                          max(NotchSpringPreset.speedRange.lowerBound, speed)) : 1
    }

    /// Module size and closed-tab width changes.
    public var resizeDuration: TimeInterval { preset.resize / speed }

    /// The time to travel from `start` to `target`, scaled by the distance, never under 0.08 s.
    public func duration(from start: CGFloat, to target: CGFloat) -> TimeInterval {
        let opening = target >= start
        let distance = Double(min(1, abs(target - start)))
        let full = (opening ? preset.openDuration : preset.closeDuration) / speed
        return max(0.08, distance * full)
    }

    /// Eased progress from 0 to 1: a critically damped spring opening, an ease-in-out closing.
    public func progress(elapsed: TimeInterval, duration: TimeInterval, opening: Bool) -> CGFloat {
        guard duration > 0 else { return 1 }
        let t = min(1, max(0, elapsed / duration))
        guard t < 1 else { return 1 }
        if opening {
            let k = preset.stiffness
            let x = k * t
            let end = 1 - (1 + k) * exp(-k)
            return CGFloat((1 - (1 + x) * exp(-x)) / end)
        }
        return CGFloat(t * t * (3 - 2 * t))
    }
}
