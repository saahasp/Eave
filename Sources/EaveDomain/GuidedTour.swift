import CoreGraphics
import Foundation

// Guided tour (ADR 0030): the step plan, auto-advance rules and coach-mark geometry. Everything here is pure; the app
// resolves targets from the live notch and draws the overlay (Sources/Eave/GuidedTour*.swift).

/// One stop on the tour, in order.
public enum GuidedTourStep: String, CaseIterable, Sendable {
    case notch, pin, modules, activities, commandBar, menuBar, done
}

/// How the notch can be shown on this Mac right now, which decides the plan.
public enum GuidedTourSurface: Equatable, Sendable {
    /// A display with a camera housing: the island (ADR 0022).
    case island
    /// The notch is on but placed on a display without a housing: the floating tab and panel.
    case floating
    /// The notch is off, or no display can show it.
    case off

    public static func resolve(enabled: Bool, placed: Bool, island: Bool) -> Self {
        guard enabled, placed else { return .off }
        return island ? .island : .floating
    }
}

/// What a step's coach mark points at. The app turns each into a screen rectangle.
public enum GuidedTourTarget: Equatable, Sendable {
    /// The camera housing, or the closed island around it.
    case housing
    /// The floating tab below the menu bar on a display without a housing.
    case floatingTab
    /// The open panel's module strip. Falls back to the housing while the panel is closed.
    case moduleStrip
    /// The island's ears beside the housing, or the floating tab.
    case ears
    /// The trailing part of the menu bar, where status items live (or the Eave item itself when it can be found).
    case menuBar
    /// Nothing: the card is centered and draws no arrow.
    case none
}

/// What moves a step on by itself. `manual` waits for Next.
public enum GuidedTourTrigger: Equatable, Sendable {
    case notchOpens, pinned, moduleChanges, commandBarOpens, manual
}

/// A button a card can offer besides Back and Next.
public enum GuidedTourAction: Equatable, Sendable {
    case turnOnNotch, openCommandBar, openToday

    public var title: String {
        switch self {
        case .turnOnNotch: "Turn On Notch"
        case .openCommandBar: "Open It for Me"
        case .openToday: "Open Today"
        }
    }
}

/// One step's card: its words, target, trigger and optional action.
public struct GuidedTourCard: Equatable, Sendable {
    public let step: GuidedTourStep
    public let title: String
    public let message: String
    /// What to try, shown with a pulsing dot while the step waits for it. Nil for manual steps.
    public let hint: String?
    public let target: GuidedTourTarget
    public let trigger: GuidedTourTrigger
    public let action: GuidedTourAction?
    /// The command bar shortcut's keys, for the keycap illustration. Empty for other steps.
    public let keys: [String]

    public init(step: GuidedTourStep, title: String, message: String, hint: String? = nil,
                target: GuidedTourTarget, trigger: GuidedTourTrigger = .manual, action: GuidedTourAction? = nil,
                keys: [String] = []) {
        self.step = step
        self.title = title
        self.message = message
        self.hint = hint
        self.target = target
        self.trigger = trigger
        self.action = action
        self.keys = keys
    }
}

public enum GuidedTourPlan {
    /// The safety timeout: with no step change or button press for this long, the tour ends by itself.
    public static let idleTimeout: TimeInterval = 240

    /// Splits a shortcut title such as "⌃⌥Space" into keycaps: one per modifier glyph, then the key.
    public static func keys(forShortcut title: String) -> [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var keys: [String] = []
        var rest = Substring(title)
        while let first = rest.first, modifiers.contains(first) {
            keys.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { keys.append(String(rest)) }
        return keys
    }

    /// The cards for `surface`. `shortcut` is the command bar shortcut's title, nil when it is turned off.
    /// The `.off` plan skips the steps that need a visible notch and starts by offering to turn it on.
    public static func cards(surface: GuidedTourSurface, shortcut: String?) -> [GuidedTourCard] {
        var cards: [GuidedTourCard] = []
        switch surface {
        case .island:
            cards.append(GuidedTourCard(
                step: .notch, title: "This is your notch",
                message: "Eave lives around the camera. Move your pointer here to open it.",
                hint: "Move your pointer onto the notch", target: .housing, trigger: .notchOpens))
            cards.append(GuidedTourCard(
                step: .pin, title: "Click to keep it open",
                message: "A hover preview closes when you move away. Click the notch to pin it open, and click again to close it.",
                hint: "Click the notch", target: .housing, trigger: .pinned))
        case .floating:
            cards.append(GuidedTourCard(
                step: .notch, title: "Your notch, floating",
                message: "This display has no camera housing, so Eave floats just below the menu bar. Move your pointer onto it to open it.",
                hint: "Move your pointer onto the tab", target: .floatingTab, trigger: .notchOpens))
            cards.append(GuidedTourCard(
                step: .pin, title: "Click to keep it open",
                message: "A hover preview closes when you move away. Click the tab to pin it open, and click again to close it.",
                hint: "Click the tab", target: .floatingTab, trigger: .pinned))
        case .off:
            cards.append(GuidedTourCard(
                step: .notch, title: "Turn on the notch",
                message: "Turn it on to see Eave at the top of your screen. On a Mac without a notch, it floats just below the menu bar.",
                target: .none, action: .turnOnNotch))
        }
        if surface != .off {
            cards.append(GuidedTourCard(
                step: .modules, title: "Switch modules",
                message: "Each tab is a module: Focus, Tasks, Calendar, Music and more. Click a tab, scroll sideways, or press ⌘1–9 while it’s open.",
                hint: "Pick another tab in the notch", target: .moduleStrip, trigger: .moduleChanges))
            cards.append(GuidedTourCard(
                step: .activities, title: "Live activities",
                message: surface == .island
                    ? "While something is happening the notch grows ears beside the camera: a timer ring, your next meeting, battery time left, or what’s playing."
                    : "While something is happening the tab shows it: a timer ring, your next meeting, battery time left, or what’s playing.",
                target: .ears))
        }
        if let shortcut {
            cards.append(GuidedTourCard(
                step: .commandBar, title: "The command bar",
                message: "Press \(shortcut) from any app to add a task, start a timer or jump anywhere in Eave.",
                hint: "Press \(shortcut)", target: .none, trigger: .commandBarOpens, action: .openCommandBar,
                keys: keys(forShortcut: shortcut)))
        } else {
            cards.append(GuidedTourCard(
                step: .commandBar, title: "The command bar",
                message: "Add a task, start a timer or jump anywhere in Eave. Its shortcut is off; choose one in Settings → General.",
                target: .none, trigger: .commandBarOpens, action: .openCommandBar))
        }
        cards.append(GuidedTourCard(
            step: .menuBar, title: "Menu bar and Today",
            message: "Look for the Eave icon in your menu bar: your timer, what’s next and what’s due. Open Eave from it for the Today window and your whole day.",
            target: .menuBar, action: .openToday))
        cards.append(GuidedTourCard(
            step: .done, title: "You’re ready",
            message: "That’s the tour. Run it again any time from Help → Take the Tour or the Eave menu bar icon.",
            target: .none))
        return cards
    }
}

/// What the tour can observe of the real app.
public struct GuidedTourSignals: Equatable, Sendable {
    public var notchOpen: Bool
    public var pinned: Bool
    /// The open module's identifier, nil while closed.
    public var module: String?
    public var commandBarOpen: Bool

    public init(notchOpen: Bool = false, pinned: Bool = false, module: String? = nil, commandBarOpen: Bool = false) {
        self.notchOpen = notchOpen
        self.pinned = pinned
        self.module = module
        self.commandBarOpen = commandBarOpen
    }
}

/// Why the tour ended.
public enum GuidedTourEnding: Equatable, Sendable {
    case finished, skipped, timedOut, cancelled
}

/// The tour's progress: which card shows, and whether its trigger has fired. A trigger fires on a change the person
/// makes after the step appears, never on the state the step found: a step that opens on an already pinned notch
/// waits for it to be unpinned and pinned again, or for Next.
public struct GuidedTourState: Equatable, Sendable {
    public private(set) var cards: [GuidedTourCard]
    public private(set) var index = 0
    public private(set) var ending: GuidedTourEnding?
    /// The trigger's condition has been false since the step appeared, so it may fire.
    private var armed = false
    /// The module the step first saw open, for `moduleChanges`.
    private var referenceModule: String?

    public init(cards: [GuidedTourCard], signals: GuidedTourSignals) {
        precondition(!cards.isEmpty, "A tour needs at least one card")
        self.cards = cards
        enter(signals)
    }

    public var card: GuidedTourCard { cards[index] }
    public var isFirst: Bool { index == 0 }
    public var isLast: Bool { index == cards.count - 1 }
    public var isRunning: Bool { ending == nil }

    /// Moves on, or finishes after the last card. Returns false once the tour has ended.
    @discardableResult
    public mutating func next(_ signals: GuidedTourSignals) -> Bool {
        guard isRunning else { return false }
        if isLast {
            ending = .finished
            return false
        }
        index += 1
        enter(signals)
        return true
    }

    @discardableResult
    public mutating func back(_ signals: GuidedTourSignals) -> Bool {
        guard isRunning, index > 0 else { return false }
        index -= 1
        enter(signals)
        return true
    }

    public mutating func end(_ reason: GuidedTourEnding) {
        if ending == nil { ending = reason }
    }

    /// Applies new signals. Returns true when they completed the current step and the tour moved on by itself.
    @discardableResult
    public mutating func observe(_ signals: GuidedTourSignals) -> Bool {
        guard isRunning else { return false }
        let fired: Bool
        switch card.trigger {
        case .manual:
            fired = false
        case .notchOpens:
            fired = arm(signals.notchOpen)
        case .pinned:
            fired = arm(signals.pinned)
        case .commandBarOpens:
            fired = arm(signals.commandBarOpen)
        case .moduleChanges:
            if let module = signals.module {
                if let reference = referenceModule { fired = module != reference } else {
                    referenceModule = module
                    fired = false
                }
            } else {
                fired = false
            }
        }
        guard fired else { return false }
        return next(signals)
    }

    /// Swaps in a new plan (the notch was turned on, or a display changed), keeping the current step when the new plan
    /// has it, else the nearest step after it.
    public mutating func replan(_ cards: [GuidedTourCard], signals: GuidedTourSignals) {
        guard !cards.isEmpty, isRunning, cards != self.cards else { return }
        let current = card.step
        let order = GuidedTourStep.allCases
        let position = order.firstIndex(of: current) ?? 0
        let next = cards.firstIndex { $0.step == current }
            ?? cards.firstIndex { (order.firstIndex(of: $0.step) ?? 0) > position }
            ?? cards.count - 1
        self.cards = cards
        index = next
        enter(signals)
    }

    private mutating func enter(_ signals: GuidedTourSignals) {
        referenceModule = signals.module
        armed = switch card.trigger {
        case .notchOpens: !signals.notchOpen
        case .pinned: !signals.pinned
        case .commandBarOpens: !signals.commandBarOpen
        case .moduleChanges, .manual: false
        }
    }

    /// For a Boolean trigger: true when the condition holds after having been false during this step.
    private mutating func arm(_ condition: Bool) -> Bool {
        if !condition {
            armed = true
            return false
        }
        return armed
    }
}

// MARK: Geometry

/// Coach-mark geometry in a top-left-origin space (the overlay's), in points.
public enum GuidedTourLayout {
    /// Where a card sits relative to its target.
    public enum Side: Equatable, Sendable { case below, above, leading, trailing, center }

    /// The card's frame, its side, and the arrow from it to the target (nil when centered).
    public struct Placement: Equatable, Sendable {
        public let card: CGRect
        public let side: Side
        public let arrow: GuidedTourArrow?
    }

    /// The card never comes closer than this to the bounds' edges.
    public static let margin: CGFloat = 20
    /// Room between the target (or the region it avoids) and the card, which the arrow spans.
    public static let gap: CGFloat = 84
    /// The arrow stops this far short of the target.
    public static let arrowClearance: CGFloat = 10

    /// Places a card of `size` in `bounds` so it doesn't cover `target` or `avoiding` (both grown by a few points),
    /// trying `preferred` sides in order. A card is always kept inside the bounds' margins; when no side fits without
    /// overlap, the side that covers the least wins. Without a target the card is centered a little above the middle.
    public static func place(card size: CGSize, target: CGRect?, avoiding: CGRect? = nil, in bounds: CGRect,
                             preferred: [Side] = [.below, .trailing, .leading, .above]) -> Placement {
        let size = CGSize(width: min(size.width, max(1, bounds.width - 2 * margin)),
                          height: min(size.height, max(1, bounds.height - 2 * margin)))
        guard let target, !target.isNull, target.width.isFinite, target.height.isFinite else {
            let card = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 - bounds.height * 0.06,
                              width: size.width, height: size.height)
            return Placement(card: clamp(card, to: bounds), side: .center, arrow: nil)
        }
        let keepOut = (avoiding.map { $0.union(target) } ?? target).insetBy(dx: -8, dy: -8)
        var best: (rect: CGRect, side: Side, overlap: CGFloat)?
        for side in preferred where side != .center {
            let rect = clamp(candidate(side, size: size, target: target, keepOut: keepOut, bounds: bounds), to: bounds)
            let overlap = area(rect.intersection(keepOut))
            if overlap == 0 {
                best = (rect, side, 0)
                break
            }
            if best == nil || overlap < best!.overlap { best = (rect, side, overlap) }
        }
        let chosen = best!
        return Placement(card: chosen.rect, side: chosen.side, arrow: arrow(from: chosen.rect, to: target, side: chosen.side))
    }

    /// The card's frame on `side`, before clamping. Below and above, the card leans toward the bounds' center, so the
    /// arrow curves in rather than dropping straight.
    static func candidate(_ side: Side, size: CGSize, target: CGRect, keepOut: CGRect, bounds: CGRect) -> CGRect {
        let lean: CGFloat = target.midX <= bounds.midX + 1 ? 1 : -1
        let lateral = min(size.width * 0.36, 140) * lean
        switch side {
        case .below:
            return CGRect(x: target.midX - size.width / 2 + lateral, y: keepOut.maxY + gap,
                          width: size.width, height: size.height)
        case .above:
            return CGRect(x: target.midX - size.width / 2 + lateral, y: keepOut.minY - gap - size.height,
                          width: size.width, height: size.height)
        case .trailing:
            return CGRect(x: keepOut.maxX + gap, y: target.midY - size.height * 0.2,
                          width: size.width, height: size.height)
        case .leading:
            return CGRect(x: keepOut.minX - gap - size.width, y: target.midY - size.height * 0.2,
                          width: size.width, height: size.height)
        case .center:
            return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
    }

    /// `rect` moved, not resized, to lie inside `bounds` inset by ``margin`` (or centered when it can't fit).
    public static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let inner = bounds.insetBy(dx: margin, dy: margin)
        func axis(_ origin: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if length >= high - low { return low + (high - low - length) / 2 }
            return min(max(origin, low), high - length)
        }
        return CGRect(x: axis(rect.minX, rect.width, inner.minX, inner.maxX),
                      y: axis(rect.minY, rect.height, inner.minY, inner.maxY),
                      width: rect.width, height: rect.height)
    }

    /// A hand-drawn-feeling curve from the card's edge facing the target to just short of the target, bowed to one
    /// side. Its end tangent points into the target, for the arrowhead.
    public static func arrow(from card: CGRect, to target: CGRect, side: Side) -> GuidedTourArrow {
        func clamped(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            low > high ? (low + high) / 2 : min(max(value, low), high)
        }
        let inset: CGFloat = 36
        let start: CGPoint
        let end: CGPoint
        switch side {
        case .below:
            start = CGPoint(x: clamped(target.midX, card.minX + inset, card.maxX - inset), y: card.minY - 6)
            end = CGPoint(x: clamped(card.midX, target.minX + 6, target.maxX - 6) * 0.25 + target.midX * 0.75,
                          y: target.maxY + arrowClearance)
        case .above:
            start = CGPoint(x: clamped(target.midX, card.minX + inset, card.maxX - inset), y: card.maxY + 6)
            end = CGPoint(x: clamped(card.midX, target.minX + 6, target.maxX - 6) * 0.25 + target.midX * 0.75,
                          y: target.minY - arrowClearance)
        case .trailing:
            start = CGPoint(x: card.minX - 6, y: clamped(target.midY, card.minY + 24, card.maxY - 24))
            end = CGPoint(x: target.maxX + arrowClearance, y: target.midY)
        case .leading:
            start = CGPoint(x: card.maxX + 6, y: clamped(target.midY, card.minY + 24, card.maxY - 24))
            end = CGPoint(x: target.minX - arrowClearance, y: target.midY)
        case .center:
            start = CGPoint(x: card.midX, y: card.minY)
            end = CGPoint(x: target.midX, y: target.maxY + arrowClearance)
        }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(1, (dx * dx + dy * dy).squareRoot())
        // The second control lies on the target's approach axis, so the head arrives square to the target's edge.
        let approach: CGPoint = switch side {
        case .below, .center: CGPoint(x: 0, y: 1)
        case .above: CGPoint(x: 0, y: -1)
        case .trailing: CGPoint(x: 1, y: 0)
        case .leading: CGPoint(x: -1, y: 0)
        }
        let reach = min(length * 0.45, 120)
        let control2 = CGPoint(x: end.x + approach.x * reach, y: end.y + approach.y * reach)
        // The first control bows to the same side of the straight line as the second, so the curve is one smooth arc
        // (a C, never an S), like a stroke drawn with one flick of the wrist.
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let lean = normal.x * (control2.x - start.x) + normal.y * (control2.y - start.y)
        let bow = min(length * 0.3, 80) * (lean < -0.5 ? -1 : 1)
        let control1 = CGPoint(x: start.x + dx * 0.25 + normal.x * bow, y: start.y + dy * 0.25 + normal.y * bow)
        return GuidedTourArrow(start: start, control1: control1, control2: control2, end: end)
    }

    /// The spotlight's corner radius for a target of `size`: round for small things, gentle for panels.
    public static func spotlightRadius(for size: CGSize) -> CGFloat {
        min(22, max(10, min(size.width, size.height) / 2))
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull || rect.isEmpty ? 0 : rect.width * rect.height
    }
}

/// A cubic Bézier from the card to the target.
public struct GuidedTourArrow: Equatable, Sendable {
    public var start: CGPoint
    public var control1: CGPoint
    public var control2: CGPoint
    public var end: CGPoint

    public init(start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
        self.start = start
        self.control1 = control1
        self.control2 = control2
        self.end = end
    }

    /// The direction of travel at the end, in radians (0 points right, π/2 points down in the top-left space).
    public var headAngle: CGFloat {
        let from = control2 == end ? control1 : control2
        return atan2(end.y - from.y, end.x - from.x)
    }

    /// A point on the curve at `t` in 0…1.
    public func point(at t: CGFloat) -> CGPoint {
        let t = min(1, max(0, t))
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                       y: a * start.y + b * control1.y + c * control2.y + d * end.y)
    }
}

/// Screen rectangles (bottom-left origin, y up, as AppKit gives them) to and from the overlay's top-left space.
public enum GuidedTourSpace {
    /// `rect` in `screen`'s top-left local space.
    public static func local(_ rect: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A local rectangle back in screen coordinates.
    public static func screen(_ rect: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: rect.minX + screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The menu bar's trailing area, where status items live, in screen coordinates: up to 300 points left of the
    /// screen's trailing edge, `height` tall at the top.
    public static func menuBarTrailing(screen: CGRect, height: CGFloat) -> CGRect {
        let height = max(22, height)
        let width = min(300, screen.width * 0.3)
        return CGRect(x: screen.maxX - width - 6, y: screen.maxY - height, width: width, height: height)
    }

    /// The island's ears: the housing grown by `ear` on each side, at the housing's height.
    public static func ears(housing: CGRect, ear: CGFloat = 92) -> CGRect {
        housing.insetBy(dx: -ear, dy: 0)
    }
}
