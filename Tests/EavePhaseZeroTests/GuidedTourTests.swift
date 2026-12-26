import CoreGraphics
import EaveDomain
import Testing

/// Guided tour (ADR 0030): plans, auto-advance and coach-mark geometry, with synthetic screens and targets.
struct GuidedTourTests {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let housing = CGRect(x: 663.5, y: 0, width: 185, height: 32)
    private let card = CGSize(width: 340, height: 190)

    // MARK: Plans

    @Test func islandPlanRunsThroughEverySeven() {
        let cards = GuidedTourPlan.cards(surface: .island, shortcut: "⌃⌥Space")
        #expect(cards.map(\.step) == GuidedTourStep.allCases)
        #expect(cards.first?.trigger == .notchOpens)
        #expect(cards.first?.target == .housing)
        #expect(cards[1].trigger == .pinned)
        #expect(cards[2].trigger == .moduleChanges && cards[2].target == .moduleStrip)
        #expect(cards[3].target == .ears && cards[3].trigger == .manual)
        #expect(cards[4].trigger == .commandBarOpens && cards[4].keys == ["⌃", "⌥", "Space"])
        #expect(cards[4].message.contains("⌃⌥Space"))
        #expect(cards[5].target == .menuBar && cards[5].action == .openToday)
        #expect(cards.last?.step == .done && cards.last?.target == GuidedTourTarget.none)
    }

    @Test func floatingPlanPointsAtTheTab() {
        let cards = GuidedTourPlan.cards(surface: .floating, shortcut: "⌃⌥J")
        #expect(cards.map(\.step) == GuidedTourStep.allCases)
        #expect(cards[0].target == .floatingTab && cards[1].target == .floatingTab)
        #expect(cards[4].keys == ["⌃", "⌥", "J"])
    }

    @Test func offPlanOffersToTurnTheNotchOnAndSkipsNotchSteps() {
        let cards = GuidedTourPlan.cards(surface: .off, shortcut: nil)
        #expect(cards.map(\.step) == [.notch, .commandBar, .menuBar, .done])
        #expect(cards[0].action == .turnOnNotch && cards[0].target == GuidedTourTarget.none)
        #expect(cards[1].keys.isEmpty && cards[1].message.contains("Settings"))
    }

    @Test func surfaceFollowsSettingsAndPlacement() {
        #expect(GuidedTourSurface.resolve(enabled: false, placed: true, island: true) == .off)
        #expect(GuidedTourSurface.resolve(enabled: true, placed: false, island: true) == .off)
        #expect(GuidedTourSurface.resolve(enabled: true, placed: true, island: true) == .island)
        #expect(GuidedTourSurface.resolve(enabled: true, placed: true, island: false) == .floating)
    }

    @Test func shortcutKeysSplitModifiers() {
        #expect(GuidedTourPlan.keys(forShortcut: "⌃⌥⇧Space") == ["⌃", "⌥", "⇧", "Space"])
        #expect(GuidedTourPlan.keys(forShortcut: "F5") == ["F5"])
        #expect(GuidedTourPlan.keys(forShortcut: "").isEmpty)
    }

    // MARK: Sequencing

    private func islandState(_ signals: GuidedTourSignals = .init()) -> GuidedTourState {
        GuidedTourState(cards: GuidedTourPlan.cards(surface: .island, shortcut: "⌃⌥Space"), signals: signals)
    }

    @Test func nextBackAndFinish() {
        var state = islandState()
        #expect(state.isFirst)
        let r1 = state.back(.init())
        #expect(!r1)
        let r2 = state.next(.init())
        #expect(r2)
        #expect(state.card.step == .pin)
        let r3 = state.back(.init())
        #expect(r3)
        #expect(state.card.step == .notch)
        for _ in 0..<6 { state.next(.init()) }
        #expect(state.isLast && state.card.step == .done)
        let r4 = state.next(.init())
        #expect(!r4)
        #expect(state.ending == .finished && !state.isRunning)
        let r5 = state.next(.init())
        #expect(!r5)
        let r6 = state.observe(.init(notchOpen: true))
        #expect(!r6)
    }

    @Test func skipEndsOnceAndKeepsTheFirstReason() {
        var state = islandState()
        state.end(.skipped)
        state.end(.timedOut)
        #expect(state.ending == .skipped)
        let r7 = state.next(.init())
        #expect(!r7)
    }

    @Test func openingTheNotchAdvancesTheFirstStep() {
        var state = islandState()
        let r8 = state.observe(.init())
        #expect(!r8)
        let r9 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(r9)
        #expect(state.card.step == .pin)
    }

    @Test func aStepWaitsForAFreshChangeNotTheStateItFound() {
        // The notch was already open when the tour began: opening doesn't count until it closes and opens again.
        var state = islandState(.init(notchOpen: true, module: "Focus"))
        let r10 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(!r10)
        let r11 = state.observe(.init())
        #expect(!r11)
        let r12 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(r12)
        #expect(state.card.step == .pin)
        // Entered while open and unpinned, so a pin fires straight away.
        let r13 = state.observe(.init(notchOpen: true, pinned: true, module: "Focus"))
        #expect(r13)
        #expect(state.card.step == .modules)
    }

    @Test func moduleChangeNeedsADifferentModule() {
        var state = islandState()
        state.next(.init())
        state.next(.init())
        #expect(state.card.step == .modules)
        // Closed on entry: the first module seen becomes the reference.
        let r14 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(!r14)
        let r15 = state.observe(.init())
        #expect(!r15)
        let r16 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(!r16)
        let r17 = state.observe(.init(notchOpen: true, pinned: true, module: "Tasks"))
        #expect(r17)
        #expect(state.card.step == .activities)
        // Manual steps never move by themselves.
        let r18 = state.observe(.init(notchOpen: true, pinned: true, module: "Music", commandBarOpen: true))
        #expect(!r18)
    }

    @Test func commandBarOpeningAdvances() {
        var state = islandState()
        for _ in 0..<4 { state.next(.init()) }
        #expect(state.card.step == .commandBar)
        let r19 = state.observe(.init(commandBarOpen: true))
        #expect(r19)
        #expect(state.card.step == .menuBar)
    }

    @Test func replanKeepsTheStepOrMovesToTheNextOne() {
        var state = GuidedTourState(cards: GuidedTourPlan.cards(surface: .off, shortcut: "⌃⌥Space"), signals: .init())
        state.replan(GuidedTourPlan.cards(surface: .island, shortcut: "⌃⌥Space"), signals: .init())
        #expect(state.card.step == .notch && state.card.trigger == .notchOpens)
        state.next(.init())
        state.next(.init())
        #expect(state.card.step == .modules)
        // The notch went away mid-tour: Switch modules isn't in the new plan, so the tour continues at the command bar.
        state.replan(GuidedTourPlan.cards(surface: .off, shortcut: "⌃⌥Space"), signals: .init())
        #expect(state.card.step == .commandBar)
    }

    // MARK: Placement

    private func checkPlacement(_ placement: GuidedTourLayout.Placement, target: CGRect, avoiding: CGRect? = nil,
                                bounds: CGRect, sourceLocation: SourceLocation = #_sourceLocation) {
        let inner = bounds.insetBy(dx: GuidedTourLayout.margin - 0.5, dy: GuidedTourLayout.margin - 0.5)
        #expect(inner.contains(placement.card), "card \(placement.card) leaves \(bounds)", sourceLocation: sourceLocation)
        let keepOut = avoiding.map { $0.union(target) } ?? target
        #expect(!placement.card.intersects(keepOut), "card \(placement.card) covers \(keepOut)",
                sourceLocation: sourceLocation)
        if let arrow = placement.arrow {
            #expect(!placement.card.contains(arrow.end), sourceLocation: sourceLocation)
            #expect(!target.contains(arrow.end), "the arrow stops short of the target", sourceLocation: sourceLocation)
            let distance = hypot(arrow.end.x - arrow.end.x.clamped(target.minX, target.maxX),
                                 arrow.end.y - nearestY(arrow.end.y, target))
            #expect(distance < 40, "the arrow ends next to the target", sourceLocation: sourceLocation)
        }
    }

    private func nearestY(_ y: CGFloat, _ rect: CGRect) -> CGFloat { min(max(y, rect.minY), rect.maxY) }

    @Test func notchCardSitsBelowTheHousingLeaningIn() {
        let placement = GuidedTourLayout.place(card: card, target: housing, in: laptop)
        #expect(placement.side == .below)
        #expect(placement.card.minY >= housing.maxY + GuidedTourLayout.gap)
        #expect(placement.card.midX > housing.midX, "the card leans aside so the arrow curves")
        checkPlacement(placement, target: housing, bounds: laptop)
        let arrow = try! #require(placement.arrow)
        #expect(arrow.start.y < placement.card.minY && arrow.end.y > housing.maxY)
        #expect(abs(arrow.headAngle + .pi / 2) < 0.35, "the head points up into the housing")
    }

    @Test func openPanelTabsPutTheCardBesideThePanel() {
        let panel = CGRect(x: 536, y: 0, width: 440, height: 330)
        let strip = CGRect(x: 536, y: 0, width: 440, height: 78)
        let placement = GuidedTourLayout.place(card: card, target: strip, avoiding: panel, in: laptop,
                                               preferred: [.trailing, .leading, .below])
        #expect(placement.side == .trailing)
        checkPlacement(placement, target: strip, avoiding: panel, bounds: laptop)
        let arrow = try! #require(placement.arrow)
        #expect(abs(arrow.headAngle - .pi) < 0.35, "the head points left into the strip")
    }

    @Test func narrowScreenFallsBackToAnotherSide() {
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
        let panel = CGRect(x: 180, y: 0, width: 440, height: 330)
        let strip = CGRect(x: 180, y: 0, width: 440, height: 70)
        let placement = GuidedTourLayout.place(card: card, target: strip, avoiding: panel, in: narrow,
                                               preferred: [.trailing, .leading, .below])
        #expect(placement.side == .below)
        checkPlacement(placement, target: strip, avoiding: panel, bounds: narrow)
    }

    @Test func targetsNearEveryEdgeKeepTheCardOnScreen() {
        let corners = [
            CGRect(x: 1250, y: 0, width: 250, height: 24),      // menu bar trailing
            CGRect(x: 4, y: 0, width: 80, height: 24),          // leading menu bar
            CGRect(x: 1400, y: 900, width: 100, height: 70),    // bottom trailing
            CGRect(x: 0, y: 880, width: 60, height: 100),       // bottom leading
            CGRect(x: 1480, y: 400, width: 32, height: 40),     // trailing edge
        ]
        for target in corners {
            let placement = GuidedTourLayout.place(card: card, target: target, in: laptop)
            checkPlacement(placement, target: target, bounds: laptop)
        }
    }

    @Test func menuBarTargetPlacesTheCardBelowTowardTheCenter() {
        let target = GuidedTourSpace.local(GuidedTourSpace.menuBarTrailing(screen: laptop, height: 32), in: laptop)
        #expect(target.minY == 0 && target.maxX <= laptop.maxX)
        let placement = GuidedTourLayout.place(card: card, target: target, in: laptop)
        #expect(placement.side == .below)
        #expect(placement.card.midX < target.midX)
        checkPlacement(placement, target: target, bounds: laptop)
    }

    @Test func aTargetCoveringTheScreenStillKeepsTheCardInside() {
        let huge = laptop.insetBy(dx: 10, dy: 10)
        let placement = GuidedTourLayout.place(card: card, target: huge, in: laptop)
        let inner = laptop.insetBy(dx: GuidedTourLayout.margin - 0.5, dy: GuidedTourLayout.margin - 0.5)
        #expect(inner.contains(placement.card))
        #expect(placement.card.size == card)
    }

    @Test func aCardLargerThanTheScreenShrinksToFit() {
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 160)
        let placement = GuidedTourLayout.place(card: card, target: nil, in: tiny)
        #expect(placement.side == .center && placement.arrow == nil)
        #expect(placement.card.width <= tiny.width - 2 * GuidedTourLayout.margin + 0.001)
        #expect(tiny.contains(placement.card))
    }

    @Test func noTargetCentersTheCard() {
        let placement = GuidedTourLayout.place(card: card, target: nil, in: laptop)
        #expect(placement.side == .center && placement.arrow == nil)
        #expect(abs(placement.card.midX - laptop.midX) < 0.5)
        #expect(placement.card.midY < laptop.midY)
    }

    @Test func offsetScreensAreHandledInLocalSpace() {
        // A second display above and to the left of the main one, as AppKit reports it.
        let external = CGRect(x: -1920, y: 982, width: 1920, height: 1080)
        let item = CGRect(x: -300, y: external.maxY - 24, width: 30, height: 24)
        let local = GuidedTourSpace.local(item, in: external)
        #expect(local == CGRect(x: 1620, y: 0, width: 30, height: 24))
        #expect(GuidedTourSpace.screen(local, in: external) == item)
    }

    // MARK: Arrows

    @Test func arrowCurvesAndStaysBetweenItsEnds() {
        let placement = GuidedTourLayout.place(card: card, target: housing, in: laptop)
        let arrow = try! #require(placement.arrow)
        #expect(arrow.point(at: 0) == arrow.start && arrow.point(at: 1) == arrow.end)
        // A curve: the middle is off the straight line between the ends.
        let middle = arrow.point(at: 0.5)
        let straight = CGPoint(x: (arrow.start.x + arrow.end.x) / 2, y: (arrow.start.y + arrow.end.y) / 2)
        #expect(hypot(middle.x - straight.x, middle.y - straight.y) > 6)
        // It never dips into the card it leaves.
        for step in 1...10 {
            #expect(!placement.card.insetBy(dx: 2, dy: 2).contains(arrow.point(at: CGFloat(step) / 10)))
        }
    }

    @Test func spotlightRadiusSuitsTheTarget() {
        #expect(GuidedTourLayout.spotlightRadius(for: CGSize(width: 185, height: 32)) == 16)
        #expect(GuidedTourLayout.spotlightRadius(for: CGSize(width: 440, height: 330)) == 22)
        #expect(GuidedTourLayout.spotlightRadius(for: CGSize(width: 8, height: 8)) == 10)
    }
}

private extension CGFloat {
    func clamped(_ low: CGFloat, _ high: CGFloat) -> CGFloat { Swift.min(Swift.max(self, low), high) }
}
