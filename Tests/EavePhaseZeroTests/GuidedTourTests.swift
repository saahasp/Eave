import CoreGraphics
import EaveDomain
import Testing

/// Guided tour (ADR 0030): plans, auto-advance and coach-mark geometry, with synthetic screens and targets.
struct GuidedTourTests {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let housing = CGRect(x: 663.5, y: 0, width: 185, height: 32)
    private let card = CGSize(width: 340, height: 190)

    // MARK: Plans

    private let modules = ["Focus", "Tasks", "Calendar", "Camera", "Shelf"]

    private func islandCards(_ options: GuidedTourOptions? = nil) -> [GuidedTourCard] {
        GuidedTourPlan.cards(options ?? GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space", modules: modules))
    }

    @Test func islandPlanWalksThroughEveryTabAndButton() {
        let cards = islandCards()
        #expect(cards.map(\.step) == [
            .notch, .pin, .module("Focus"), .module("Tasks"), .module("Calendar"), .module("Camera"), .module("Shelf"),
            .pinButton, .settingsButton, .collapse, .activities, .commandBar, .menuBar, .settings, .done,
        ])
        #expect(cards[0].trigger == .notchOpens && cards[0].target == .housing && cards[0].action == .showMe)
        #expect(cards[1].trigger == .pinned && cards[1].target == .panel && cards[1].action == .showMe)
        #expect(cards[1].message.contains("anywhere"))
        #expect(cards[2].target == .tab("Focus") && cards[2].notch == .open(module: "Focus"))
        #expect(cards[2].message.contains("Each icon"))
        #expect(cards[3].trigger == .manual && cards[3].message == GuidedTourPlan.moduleBlurbs["Tasks"])
        // The tour never turns the camera on by itself.
        #expect(cards[5].notch == .open(module: nil) && cards[5].target == .tab("Camera"))
        #expect(cards[7].target == .pinButton && cards[8].target == .settingsButton)
        #expect(cards[9].target == .collapseButton && cards[9].trigger == .notchCloses)
        #expect(cards[10].target == .ears && cards[10].notch == .closed
                && cards[10].illustration == .liveActivity(island: true))
        #expect(cards[11].trigger == .commandBarOpens && cards[11].keys == ["⌃", "⌥", "Space"])
        #expect(cards[11].message.contains("⌃⌥Space"))
        #expect(cards[12].target == .menuBar && cards[12].action == .openToday)
        #expect(cards[13].target == .menuBar && cards[13].message.contains("Settings"))
        #expect(cards.last?.step == .done && cards.last?.target == GuidedTourTarget.none)
    }

    @Test func everyGestureStepHasAWayForward() {
        for options in [
            GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space", modules: modules),
            GuidedTourOptions(surface: .floating, shortcut: nil, modules: modules, hover: false),
            GuidedTourOptions(surface: .island, shortcut: "⌃⌥J", modules: modules, hover: true, click: false),
            GuidedTourOptions(surface: .island, shortcut: nil, modules: [], hover: false, click: false, gestures: false,
                              pressAndHold: false),
        ] {
            for card in GuidedTourPlan.cards(options) where card.trigger == .notchOpens || card.trigger == .pinned {
                #expect(card.action == .showMe, "\(card.step) can be shown")
                #expect(card.hint != nil)
            }
        }
    }

    @Test func onlyEnabledModulesGetSteps() {
        let cards = islandCards(GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space", modules: ["Tasks", "Music"]))
        #expect(cards.compactMap(\.step.module) == ["Tasks", "Music"])
        #expect(cards.first { $0.step.module != nil }?.message.contains("Each icon") == true)
        let none = islandCards(GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space", modules: []))
        #expect(none.allSatisfy { $0.step.module == nil })
        #expect(none.contains { $0.step == .pinButton })
    }

    @Test func notchSettingsChangeHowTheFirstStepsAsk() {
        // Click to pin off: the pin step points at the pin button instead of the whole panel.
        let pinOnly = islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules, click: false))
        #expect(pinOnly[1].step == .pin && pinOnly[1].target == .pinButton && pinOnly[1].hint == "Click the pin")
        // Hover off: a click opens the notch pinned, so there's no preview to pin.
        let clickOnly = islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules, hover: false))
        #expect(clickOnly[0].hint == "Click the notch" && !clickOnly.contains { $0.step == .pin })
        // Neither: a swipe, else press and hold, else Show Me.
        let swipe = islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules, hover: false,
                                                  click: false))
        #expect(swipe[0].message.contains("Swipe down") && swipe[1].target == .pinButton)
        let hold = islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules, hover: false,
                                                 click: false, gestures: false))
        #expect(hold[0].message.contains("Press and hold"))
        let none = islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules, hover: false,
                                                 click: false, gestures: false, pressAndHold: false))
        #expect(none[0].message.contains("Show Me"))
    }

    @Test func floatingPlanPointsAtTheTab() {
        let cards = GuidedTourPlan.cards(surface: .floating, shortcut: "⌃⌥J", modules: modules)
        #expect(cards[0].target == .floatingTab && cards[1].message.contains("open tab"))
        #expect(cards.first { $0.step == .commandBar }?.keys == ["⌃", "⌥", "J"])
        #expect(cards.first { $0.step == .activities }?.illustration == .liveActivity(island: false))
    }

    @Test func offPlanOffersToTurnTheNotchOnAndSkipsNotchSteps() {
        let cards = GuidedTourPlan.cards(surface: .off, shortcut: nil, modules: modules)
        #expect(cards.map(\.step) == [.notch, .commandBar, .menuBar, .settings, .done])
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

    @Test func copyStaysShortAndPlain() {
        let cards = islandCards(GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space",
                                                  modules: Array(GuidedTourPlan.moduleBlurbs.keys)))
        for card in cards {
            #expect(card.title.count <= 28, "\(card.title)")
            #expect(card.message.count <= 150, "\(card.step): \(card.message.count) characters")
        }
    }

    // MARK: Sequencing

    private func islandState(_ signals: GuidedTourSignals = .init()) -> GuidedTourState {
        GuidedTourState(cards: islandCards(), signals: signals)
    }

    private func state(at step: GuidedTourStep, _ signals: GuidedTourSignals = .init()) -> GuidedTourState {
        var state = islandState(signals)
        while state.card.step != step { state.next(signals) }
        return state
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
        for _ in 0..<(state.cards.count - 1) { state.next(.init()) }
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
        #expect(state.waiting(.init()))
        let r8 = state.observe(.init())
        #expect(!r8)
        let r9 = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(r9)
        #expect(state.card.step == .pin)
        #expect(state.waiting(.init(notchOpen: true, module: "Focus")))
    }

    @Test func aStepWaitsForAFreshChangeNotTheStateItFound() {
        // The notch was already open when the tour began: opening doesn't count until it closes and opens again.
        var state = islandState(.init(notchOpen: true, module: "Focus"))
        #expect(!state.waiting(.init(notchOpen: true, module: "Focus")), "a step whose condition holds shows no hint")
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
        #expect(state.card.step == .module("Focus"))
    }

    @Test func aClickAnywhereThatPinsAdvancesThePinStep() {
        // The notch pins a preview clicked anywhere (ADR 0030); the tour only watches for the pin.
        var state = state(at: .pin, .init(notchOpen: true, module: "Focus"))
        let r = state.observe(.init(notchOpen: true, pinned: true, module: "Focus"))
        #expect(r && state.card.step == .module("Focus"))
    }

    @Test func oneClickThatOpensAndPinsPassesBothSteps() {
        // Clicking the closed notch before the hover delay opens it pinned: the pin step is already done.
        var state = islandState()
        let r = state.observe(.init(notchOpen: true, pinned: true, module: "Focus"))
        #expect(r)
        #expect(state.card.step == .module("Focus"))
    }

    @Test func nextAlwaysMovesOnFromAGestureStep() {
        var state = islandState()
        state.next(.init())
        #expect(state.card.step == .pin && state.waiting(.init()))
        state.next(.init())
        #expect(state.card.step == .module("Focus"))
    }

    @Test func clickingAnotherTabJumpsToItsStep() {
        var state = state(at: .module("Focus"), .init(notchOpen: true, pinned: true, module: "Focus"))
        // The tour switching to the step's own module isn't a jump.
        let same = state.observe(.init(notchOpen: true, pinned: true, module: "Focus"))
        #expect(!same)
        let jumped = state.observe(.init(notchOpen: true, pinned: true, module: "Shelf"))
        #expect(jumped && state.card.step == .module("Shelf"))
        let back = state.observe(.init(notchOpen: true, pinned: true, module: "Tasks"))
        #expect(back && state.card.step == .module("Tasks"))
        // Opening the notch again after it closed isn't a tab click.
        let closed = state.observe(.init())
        #expect(!closed)
        let reopened = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(!reopened && state.card.step == .module("Tasks"))
    }

    @Test func nextOnAModuleStepSwitchesToTheNextModule() {
        var state = state(at: .module("Focus"), .init(notchOpen: true, pinned: true, module: "Focus"))
        state.next(.init(notchOpen: true, pinned: true, module: "Focus"))
        #expect(state.card.step == .module("Tasks"))
        // The app shows what the step asks for; that change lands on the step it was made for.
        #expect(state.card.notch == .open(module: "Tasks"))
        let r = state.observe(.init(notchOpen: true, pinned: true, module: "Tasks"))
        #expect(!r && state.card.step == .module("Tasks"))
    }

    @Test func tabClicksOutsideTheModuleStepsDontJump() {
        var state = state(at: .pinButton, .init(notchOpen: true, pinned: true, module: "Shelf"))
        let r = state.observe(.init(notchOpen: true, pinned: true, module: "Tasks"))
        #expect(!r && state.card.step == .pinButton)
    }

    @Test func collapsingAdvancesTheCloseStep() {
        var state = state(at: .collapse, .init(notchOpen: true, pinned: true, module: "Shelf"))
        #expect(state.waiting(.init(notchOpen: true, pinned: true, module: "Shelf")))
        let r = state.observe(.init())
        #expect(r && state.card.step == .activities)
        #expect(state.card.trigger == .manual, "the ears step never waits for a gesture")
    }

    @Test func commandBarOpeningAdvances() {
        var state = state(at: .commandBar)
        let r19 = state.observe(.init(commandBarOpen: true))
        #expect(r19)
        #expect(state.card.step == .menuBar)
    }

    @Test func replanKeepsTheStepOrMovesToTheNextOne() {
        var state = GuidedTourState(cards: GuidedTourPlan.cards(surface: .off, shortcut: "⌃⌥Space"), signals: .init())
        state.replan(islandCards(), signals: .init())
        #expect(state.card.step == .notch && state.card.trigger == .notchOpens)
        state.next(.init())
        state.next(.init())
        state.next(.init())
        #expect(state.card.step == .module("Tasks"))
        // Tasks was hidden mid-tour: the tour continues at the module after it.
        state.replan(islandCards(GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space",
                                                   modules: ["Focus", "Calendar", "Shelf"])), signals: .init())
        #expect(state.card.step == .module("Calendar"))
        // The notch went away: no module steps, so the tour continues at the command bar.
        state.replan(GuidedTourPlan.cards(surface: .off, shortcut: "⌃⌥Space"), signals: .init())
        #expect(state.card.step == .commandBar)
    }

    @Test func replanningTheSameStepKeepsItsGestureArmed() {
        var state = islandState()
        let r = state.observe(.init())
        #expect(!r)
        // A setting changed while the first step waited; the step is the same, so its trigger stays armed.
        state.replan(islandCards(GuidedTourOptions(surface: .island, shortcut: nil, modules: modules)), signals: .init())
        let opened = state.observe(.init(notchOpen: true, module: "Focus"))
        #expect(opened && state.card.step == .pin)
    }

    // MARK: Open panel header

    @Test func headerTabsAndButtonsSitInTheRowBelowTheBandWhenTheEarsAreNarrow() {
        // A 440-point panel under a 185-point housing: the buttons don't fit the ear, so everything is in the row.
        let panel = CGRect(x: 536, y: 652, width: 440, height: 330)
        let header = GuidedTourHeader.layout(panel: panel, housingWidth: 185, housingHeight: 32, modules: 5)
        #expect(header.tabs.count == 5)
        let first = header.tabs[0]
        #expect(first.minX == panel.minX + 26 && first.width == 26)
        #expect(abs(header.tabs[1].minX - first.maxX - 14) < 0.001)
        // Below the band, top-down: band 32 + spacing 8, then a 30-point row with the 26-point tab centered.
        #expect(first.maxY == panel.maxY - 32 - 8 - 2)
        #expect(header.collapse.maxX == panel.maxX - 26 && header.collapse.width == 30)
        #expect(header.settings.maxX == header.collapse.minX - 4 && header.pin.maxX == header.settings.minX - 4)
        #expect(header.collapse.maxY == panel.maxY - 40)
        #expect(header.strip.contains(CGPoint(x: first.midX, y: first.midY)))
    }

    @Test func headerUsesTheBandsEarsWhenThereIsRoom() {
        let panel = CGRect(x: 300, y: 500, width: 760, height: 330)
        let header = GuidedTourHeader.layout(panel: panel, housingWidth: 185, housingHeight: 32, modules: 4)
        #expect(header.tabs[0].maxY == panel.maxY - 3, "centered in the 32-point band")
        #expect(header.collapse.maxY == panel.maxY - 1)
        // A privacy button pushes nothing on the trailing side: the pin stays third from the end.
        let privacy = GuidedTourHeader.layout(panel: panel, housingWidth: 185, housingHeight: 32, modules: 4,
                                              extraButtons: 1)
        #expect(privacy.pin == header.pin)
    }

    @Test func manyModulesNarrowTheTabSpacing() {
        let panel = CGRect(x: 536, y: 652, width: 440, height: 330)
        let header = GuidedTourHeader.layout(panel: panel, housingWidth: 185, housingHeight: 32, modules: 11)
        let last = try! #require(header.tabs.last)
        #expect(last.maxX <= header.pin.minX, "the tabs stay clear of the buttons")
        #expect(header.tabs[1].minX - header.tabs[0].maxX < 14)
    }

    @Test func floatingHeaderHasNoBand() {
        let panel = CGRect(x: 536, y: 600, width: 440, height: 300)
        let header = GuidedTourHeader.layout(panel: panel, housingWidth: 0, housingHeight: 0, modules: 3)
        #expect(header.tabs[0].minX == panel.minX + 20 && header.tabs[0].maxY == panel.maxY - 8 - 2)
        #expect(header.collapse.maxX == panel.maxX - 20)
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
