import CoreGraphics
import Foundation

// Guided tour (ADR 0030): the step plan, auto-advance rules and coach-mark geometry. Everything here is pure; the app
// resolves targets from the live notch, drives the notch for steps that show it, and draws the overlay
// (Sources/Eave/GuidedTour*.swift).

/// One stop on the tour. Module steps carry the module's identifier (`NotchModule.rawValue`, such as "Tasks").
public enum GuidedTourStep: Hashable, Sendable {
    case notch, pin
    case module(String)
    case pinButton, settingsButton, collapse, activities, commandBar, menuBar, settings, done

    /// The section's place in the tour, for replanning. Every module step shares one.
    public var rank: Int {
        switch self {
        case .notch: 0
        case .pin: 1
        case .module: 2
        case .pinButton: 3
        case .settingsButton: 4
        case .collapse: 5
        case .activities: 6
        case .commandBar: 7
        case .menuBar: 8
        case .settings: 9
        case .done: 10
        }
    }

    public var module: String? {
        if case let .module(module) = self { module } else { nil }
    }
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
    /// The whole open panel. Falls back to the housing while the panel is closed.
    case panel
    /// The open panel's module strip. Falls back to the housing while the panel is closed.
    case moduleStrip
    /// One module's icon in the open panel's strip, by identifier.
    case tab(String)
    /// The open panel's pin, settings and collapse buttons.
    case pinButton, settingsButton, collapseButton
    /// The island's ears beside the housing, or the floating tab.
    case ears
    /// The trailing part of the menu bar, where status items live (or the Eave item itself when it can be found).
    case menuBar
    /// Nothing: the card is centered and draws no arrow.
    case none
}

/// What moves a step on by itself. `manual` waits for Next. Module steps also follow a click on another tab.
public enum GuidedTourTrigger: Equatable, Sendable {
    case notchOpens, pinned, notchCloses, commandBarOpens, manual
}

/// A button a card can offer besides Back and Next.
public enum GuidedTourAction: Equatable, Sendable {
    /// Sets the notch on, the only setting the tour ever changes, and only on this button.
    case turnOnNotch
    /// Does the step's gesture for the person: opens the notch, or pins it.
    case showMe
    case openCommandBar, openToday

    public var title: String {
        switch self {
        case .turnOnNotch: "Turn On Notch"
        case .showMe: "Show Me"
        case .openCommandBar: "Open It for Me"
        case .openToday: "Open Today"
        }
    }
}

/// What the notch should be doing while a step shows. The app applies it whenever a step appears, and puts the notch
/// back as it found it when the tour ends.
public enum GuidedTourNotchNeed: Equatable, Sendable {
    /// Leave it to the person.
    case any
    /// Open and pinned, showing `module` (nil keeps whichever module shows, or the landing module).
    case open(module: String?)
    /// Closed, so the ears and the menu bar are in view.
    case closed
}

/// A small picture the card draws above its buttons.
public enum GuidedTourIllustration: Equatable, Sendable {
    case none
    /// The command bar shortcut's keys as keycaps.
    case keys([String])
    /// A closed notch growing ears with a timer, so the step shows a live activity even when none is running.
    case liveActivity(island: Bool)
}

/// One step's card: its words, target, trigger, optional action and what the notch should do.
public struct GuidedTourCard: Equatable, Sendable {
    public let step: GuidedTourStep
    public let title: String
    public let message: String
    /// What to try, shown with a pulsing dot while the step waits for it. Nil for manual steps.
    public let hint: String?
    public let target: GuidedTourTarget
    public let trigger: GuidedTourTrigger
    public let action: GuidedTourAction?
    public let notch: GuidedTourNotchNeed
    public let illustration: GuidedTourIllustration

    /// The command bar shortcut's keys, for the keycap illustration. Empty for other steps.
    public var keys: [String] {
        if case let .keys(keys) = illustration { keys } else { [] }
    }

    public init(step: GuidedTourStep, title: String, message: String, hint: String? = nil,
                target: GuidedTourTarget, trigger: GuidedTourTrigger = .manual, action: GuidedTourAction? = nil,
                notch: GuidedTourNotchNeed = .any, illustration: GuidedTourIllustration = .none) {
        self.step = step
        self.title = title
        self.message = message
        self.hint = hint
        self.target = target
        self.trigger = trigger
        self.action = action
        self.notch = notch
        self.illustration = illustration
    }
}

/// What the plan depends on: the surface, the shortcut, the visible modules and the person's notch settings.
public struct GuidedTourOptions: Equatable, Sendable {
    public var surface: GuidedTourSurface
    /// The command bar shortcut's title, nil when it is turned off.
    public var shortcut: String?
    /// The modules in the open notch's strip, in order (`NotchModule.rawValue`).
    public var modules: [String]
    /// **Expand on hover**.
    public var hover: Bool
    /// **Expand and pin on click**.
    public var click: Bool
    /// **Swipe and scroll gestures**.
    public var gestures: Bool
    /// **Press and hold to expand**.
    public var pressAndHold: Bool

    public init(surface: GuidedTourSurface, shortcut: String?, modules: [String] = [], hover: Bool = true,
                click: Bool = true, gestures: Bool = true, pressAndHold: Bool = true) {
        self.surface = surface
        self.shortcut = shortcut
        self.modules = modules
        self.hover = hover
        self.click = click
        self.gestures = gestures
        self.pressAndHold = pressAndHold
    }
}

public enum GuidedTourPlan {
    /// The safety timeout: with no step change or button press for this long, the tour ends by itself.
    public static let idleTimeout: TimeInterval = 240

    /// Modules the tour never opens by itself: Camera turns the camera on, so the person picks it.
    public static let notOpenedByTour: Set<String> = ["Camera"]

    /// One plain sentence per module, by identifier.
    public static let moduleBlurbs: [String: String] = [
        "Focus": "Start a focus timer and see how long is left.",
        "Tasks": "See what’s due and check things off.",
        "Calendar": "See what’s coming up today.",
        "Countdowns": "Count down to the days that matter.",
        "Music": "Play, pause and skip whatever’s playing.",
        "Camera": "A quick mirror before a call. The camera is on only while this is open.",
        "Shelf": "Drop files here to keep them handy for later.",
        "Clipboard": "Find something you copied earlier.",
        "Notes": "Jot down a quick note.",
        "System": "Check your battery, memory and other stats.",
        "Agents": "Follow what your coding agents are doing.",
    ]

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

    /// The cards for `surface` with every module and the default notch settings.
    public static func cards(surface: GuidedTourSurface, shortcut: String?, modules: [String] = []) -> [GuidedTourCard] {
        cards(GuidedTourOptions(surface: surface, shortcut: shortcut, modules: modules))
    }

    /// The cards for `options`. The `.off` plan skips the steps that need a visible notch and starts by offering to
    /// turn it on. Every gesture step also offers Show Me or Next, so nobody is stuck on a step they can't do.
    public static func cards(_ options: GuidedTourOptions) -> [GuidedTourCard] {
        let surface = options.surface
        let island = surface == .island
        let thing = island ? "notch" : "tab"
        var cards: [GuidedTourCard] = []
        switch surface {
        case .island, .floating:
            cards.append(openCard(options, thing: thing))
            if options.hover || !options.click {
                // With hover off and click on, the click that opens the notch also pins it, so there's nothing to pin.
                cards.append(options.click
                    ? GuidedTourCard(
                        step: .pin, title: "Click to keep it open",
                        message: "A preview closes when you move away. Click anywhere on the open \(thing) to keep it open.",
                        hint: "Click the open \(thing)", target: .panel, trigger: .pinned, action: .showMe)
                    : GuidedTourCard(
                        step: .pin, title: "Pin it to keep it open",
                        message: "A preview closes when you move away. Click the pin at the top right to keep it open.",
                        hint: "Click the pin", target: .pinButton, trigger: .pinned, action: .showMe))
            }
            for (position, module) in options.modules.enumerated() {
                let blurb = moduleBlurbs[module] ?? "One of your modules."
                let opens = !notOpenedByTour.contains(module)
                let message = position == 0
                    ? "Each icon up here is a module. \(blurb) Click any icon to jump to it, or press Next."
                    : opens ? blurb : "\(blurb) Click its icon to try it."
                cards.append(GuidedTourCard(
                    step: .module(module), title: module, message: message, target: .tab(module),
                    notch: .open(module: opens ? module : nil)))
            }
            cards.append(GuidedTourCard(
                step: .pinButton, title: "The pin",
                message: "It’s filled while the notch is pinned. Click it to let the notch close when you move away.",
                target: .pinButton, notch: .open(module: nil)))
            cards.append(GuidedTourCard(
                step: .settingsButton, title: "Notch settings",
                message: "Choose modules, hover and click behavior, and how the notch looks.",
                target: .settingsButton, notch: .open(module: nil)))
            cards.append(GuidedTourCard(
                step: .collapse, title: "Close it",
                message: "Click the up arrow at the top right to close the \(thing). Moving away closes it too once it isn’t pinned.",
                hint: "Click the up arrow", target: .collapseButton, trigger: .notchCloses, notch: .open(module: nil)))
            cards.append(GuidedTourCard(
                step: .activities, title: "Live activities",
                message: island
                    ? "When something is going on, like a timer, a meeting soon or music, it shows beside the camera. Click it to jump there."
                    : "When something is going on, like a timer, a meeting soon or music, it shows on the tab. Click it to jump there.",
                target: .ears, notch: .closed, illustration: .liveActivity(island: island)))
        case .off:
            cards.append(GuidedTourCard(
                step: .notch, title: "Turn on the notch",
                message: "Turn it on to see Eave at the top of your screen. On a Mac without a notch, it floats just below the menu bar.",
                target: .none, action: .turnOnNotch))
        }
        if let shortcut = options.shortcut {
            cards.append(GuidedTourCard(
                step: .commandBar, title: "The command bar",
                message: "Press \(shortcut) from any app to add a task, start a timer or jump anywhere in Eave.",
                hint: "Press \(shortcut)", target: .none, trigger: .commandBarOpens, action: .openCommandBar,
                illustration: .keys(keys(forShortcut: shortcut))))
        } else {
            cards.append(GuidedTourCard(
                step: .commandBar, title: "The command bar",
                message: "Add a task, start a timer or jump anywhere in Eave. Its shortcut is off; choose one in Settings → General.",
                target: .none, trigger: .commandBarOpens, action: .openCommandBar))
        }
        cards.append(GuidedTourCard(
            step: .menuBar, title: "Eave in the menu bar",
            message: "This icon shows your timer and what’s next. Click it for your day at a glance and the Today window.",
            target: .menuBar, action: .openToday))
        cards.append(GuidedTourCard(
            step: .settings, title: "Settings",
            message: "Click the Eave icon and choose Settings, or press ⌘, while Eave is in front.",
            target: .menuBar))
        cards.append(GuidedTourCard(
            step: .done, title: "You’re all set",
            message: "Run the tour again any time from Help → Take the Tour or the Eave menu bar icon.",
            target: .none))
        return cards
    }

    /// The first card: how this person opens the notch, from their hover and click settings.
    private static func openCard(_ options: GuidedTourOptions, thing: String) -> GuidedTourCard {
        let title = options.surface == .island ? "This is your notch" : "Your notch, floating"
        let lead = options.surface == .island
            ? "Eave lives around the camera."
            : "This display has no camera housing, so Eave floats below the menu bar."
        let message: String
        let hint: String
        if options.hover {
            message = "\(lead) Move your pointer onto it to open it."
            hint = "Move your pointer onto the \(thing)"
        } else if options.click {
            message = "\(lead) Click it to open it. It stays open until you click it again."
            hint = "Click the \(thing)"
        } else if options.gestures {
            message = "\(lead) Swipe down on it with two fingers to open it."
            hint = "Swipe down on the \(thing)"
        } else if options.pressAndHold {
            message = "\(lead) Press and hold it to open it."
            hint = "Press and hold the \(thing)"
        } else {
            message = "\(lead) Press Show Me to open it."
            hint = "Press Show Me"
        }
        return GuidedTourCard(step: .notch, title: title, message: message, hint: hint,
                              target: options.surface == .island ? .housing : .floatingTab, trigger: .notchOpens,
                              action: .showMe)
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
/// makes after the step appears, never on the state the step found. When a step completes by itself and the next
/// step's condition already holds (one click opened and pinned the notch), that step is passed over too. On a module
/// step, clicking another module's tab jumps to that module's step.
public struct GuidedTourState: Equatable, Sendable {
    public private(set) var cards: [GuidedTourCard]
    public private(set) var index = 0
    public private(set) var ending: GuidedTourEnding?
    /// The trigger's condition has been false since the step appeared, so it may fire.
    private var armed = false
    /// The module last seen open, for following tab clicks on module steps.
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

    /// Whether the card should still show its hint: its trigger hasn't fired and its condition doesn't hold.
    public func waiting(_ signals: GuidedTourSignals) -> Bool {
        card.trigger != .manual && !Self.holds(card.trigger, signals)
    }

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
        if signals.module != referenceModule {
            let previous = referenceModule
            referenceModule = signals.module
            // A click on another tab during the module steps jumps to that tab's step. Opening the notch from closed
            // isn't a tab click, so it never jumps.
            if previous != nil, let module = signals.module, card.step.module != nil, card.step.module != module,
               let target = cards.firstIndex(where: { $0.step == .module(module) }) {
                index = target
                enter(signals)
                return true
            }
        }
        let fired: Bool = switch card.trigger {
        case .manual: false
        case .notchOpens: arm(signals.notchOpen)
        case .pinned: arm(signals.pinned)
        case .notchCloses: arm(!signals.notchOpen)
        case .commandBarOpens: arm(signals.commandBarOpen)
        }
        guard fired else { return false }
        let moved = next(signals)
        // One gesture can finish the next step too, such as a click that opened the notch pinned.
        while moved, isRunning, !isLast, card.trigger != .manual, Self.holds(card.trigger, signals) {
            next(signals)
        }
        return moved
    }

    /// Swaps in a new plan (the notch was turned on, a module was shown or hidden, a display changed), keeping the
    /// current step when the new plan has it, else the first one that came after it.
    public mutating func replan(_ cards: [GuidedTourCard], signals: GuidedTourSignals) {
        guard !cards.isEmpty, isRunning, cards != self.cards else { return }
        let current = card.step
        let later = Set(self.cards[(index + 1)...].map(\.step))
        let next = cards.firstIndex { $0.step == current }
            ?? cards.firstIndex { later.contains($0.step) || $0.step.rank > current.rank }
            ?? cards.count - 1
        let same = cards[next] == card
        self.cards = cards
        index = next
        // The same card keeps its armed trigger, so a replan never swallows a gesture in progress.
        if !same { enter(signals) }
    }

    private mutating func enter(_ signals: GuidedTourSignals) {
        referenceModule = signals.module
        armed = card.trigger != .manual && !Self.holds(card.trigger, signals)
    }

    private static func holds(_ trigger: GuidedTourTrigger, _ signals: GuidedTourSignals) -> Bool {
        switch trigger {
        case .notchOpens: signals.notchOpen
        case .pinned: signals.pinned
        case .notchCloses: !signals.notchOpen
        case .commandBarOpens: signals.commandBarOpen
        case .manual: false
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

// MARK: Open panel header

/// Where the open panel's module icons and its pin, settings and collapse buttons sit, so the tour can point at each.
/// It mirrors the header layout in `NotchContent` (Sources/Eave/NotchContent.swift): tabs 26 points square and 14
/// apart, 30-point buttons 4 apart, in the housing band's ears when they fit, else in a row below the band.
public struct GuidedTourHeader: Equatable, Sendable {
    public var tabs: [CGRect]
    public var pin: CGRect
    public var settings: CGRect
    public var collapse: CGRect
    /// The band and row that hold the tabs.
    public var strip: CGRect

    static let tabSize: CGFloat = 26
    static let tabSpacing: CGFloat = 14
    static let buttonSize: CGFloat = 30
    static let buttonSpacing: CGFloat = 4
    static let housingGap: CGFloat = 8
    static let panelInset: CGFloat = 26
    static let shoulder: CGFloat = 6
    static let sectionSpacing: CGFloat = 8
    static let floatingTop: CGFloat = 8

    /// The header's rectangles in screen coordinates (bottom-left origin) for an open panel at `panel`.
    /// `housingHeight` is 0 without a housing band. `extraButtons` counts the privacy button when it shows.
    public static func layout(panel: CGRect, housingWidth: CGFloat, housingHeight: CGFloat, modules: Int,
                              extraButtons: Int = 0) -> GuidedTourHeader {
        let band = housingHeight > 0
        let inset = panelInset - (band ? 0 : shoulder)
        let count = CGFloat(max(1, modules))
        let tabsWidth = count * tabSize + (count - 1) * tabSpacing
        let buttonCount = CGFloat(3 + extraButtons)
        let buttonsWidth = buttonCount * buttonSize + (buttonCount - 1) * buttonSpacing
        let content = panel.width - 2 * inset
        let ear = band ? (content - housingWidth) / 2 - housingGap : 0
        let buttonsInBand = band && ear >= buttonsWidth
        let tabsInBand = buttonsInBand && ear >= tabsWidth
        let row = content - (buttonsInBand ? 0 : buttonsWidth + housingGap)
        let spacing = tabsInBand || count < 2 ? tabSpacing
            : min(tabSpacing, max(2, (row - count * tabSize) / (count - 1)))
        let tabWidth = tabsInBand ? tabSize : max(18, min(tabSize, (row - (count - 1) * spacing) / count))

        // In the panel's top-left space.
        let rowTop = band ? housingHeight + sectionSpacing : floatingTop
        let rowHeight = buttonsInBand ? tabSize : buttonSize
        let tabTop = tabsInBand ? (housingHeight - tabSize) / 2 : rowTop + (rowHeight - tabSize) / 2
        let buttonTop = buttonsInBand ? (housingHeight - buttonSize) / 2 : rowTop
        var tabs: [CGRect] = []
        for index in 0..<max(0, modules) {
            tabs.append(CGRect(x: inset + CGFloat(index) * (tabWidth + spacing), y: tabTop, width: tabWidth,
                               height: tabSize))
        }
        func button(_ fromTrailing: Int) -> CGRect {
            let maxX = inset + content - CGFloat(fromTrailing) * (buttonSize + buttonSpacing)
            return CGRect(x: maxX - buttonSize, y: buttonTop, width: buttonSize, height: buttonSize)
        }
        let stripBottom = tabsInBand ? housingHeight : rowTop + rowHeight
        let strip = CGRect(x: 0, y: 0, width: panel.width, height: stripBottom + 4)
        func screen(_ rect: CGRect) -> CGRect {
            CGRect(x: panel.minX + rect.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        return GuidedTourHeader(tabs: tabs.map(screen), pin: screen(button(2)), settings: screen(button(1)),
                                collapse: screen(button(0)), strip: screen(strip))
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
