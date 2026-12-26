import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, shell stream: the interaction state machine, gestures, navigation, proximity growth,
// corner radii and motion presets.

/// Applies one event; a free function so `#expect` doesn't take the state apart.
private func send(_ state: inout NotchInteractionState, _ event: NotchInteractionEvent,
                  _ config: NotchInteractionConfig) -> [NotchInteractionEffect] {
    state.handle(event, config: config)
}

@Suite struct NotchInteractionMachineTests {
    let config = NotchInteractionConfig()

    /// Feeds events in order and returns the final state and every effect.
    func run(_ events: [NotchInteractionEvent], config: NotchInteractionConfig? = nil,
             from start: NotchInteractionState = .init()) -> (NotchInteractionState, [NotchInteractionEffect]) {
        var state = start
        var effects: [NotchInteractionEffect] = []
        for event in events { effects += state.handle(event, config: config ?? self.config) }
        return (state, effects)
    }

    @Test func approachingGrowsTheTabThenDwellPeeksWithAHapticAndContinuedHoverExpands() {
        var (state, effects) = run([.pointer(.near(0.5))])
        #expect(state.stage == .compact)
        #expect(effects.isEmpty)

        effects = state.handle(.pointer(.tab), config: config)
        #expect(effects == [.schedule(.activate, after: NotchInteractionConfig.standardActivation)])
        // Repeated pointer reports don't restart the dwell.
        #expect(send(&state, .pointer(.tab), config).isEmpty)

        effects = state.handle(.timerFired(.activate), config: config)
        #expect(state.stage == .peek)
        #expect(!state.pinned)
        #expect(effects == [.schedule(.expand, after: NotchInteractionConfig.standardExpand), .haptic])

        effects = state.handle(.timerFired(.expand), config: config)
        #expect(state.stage == .expanded)
        #expect(!state.pinned)
        #expect(effects.isEmpty)
    }

    @Test func withPeekingOffTheDwellOpensTheFullPanel() {
        let config = NotchInteractionConfig(peeks: false, hapticsEnabled: false, activationDelay: 0.4)
        let (state, effects) = run([.pointer(.tab), .timerFired(.activate)], config: config)
        #expect(state.stage == .expanded)
        #expect(effects == [.schedule(.activate, after: 0.4)])
    }

    @Test func hoverOffNeverActivatesButClickStillPins() {
        let config = NotchInteractionConfig(opensOnHover: false)
        var (state, effects) = run([.pointer(.tab)], config: config)
        #expect(effects.isEmpty)
        #expect(state.stage == .collapsed)
        effects = state.handle(.click, config: config)
        #expect(state.stage == .expanded)
        #expect(state.pinned)
    }

    @Test func leavingBeforeTheDwellCancelsIt() {
        let (state, effects) = run([.pointer(.tab), .pointer(.near(0.3)), .timerFired(.activate)])
        #expect(state.stage == .compact)
        #expect(effects.last == .cancelTimer)
    }

    @Test func aPeekCollapsesWhenThePointerLeavesEvenWithCollapseOnExitOff() {
        let config = NotchInteractionConfig(closesOnExit: false, closeDelay: 0.5)
        var (state, effects) = run([.pointer(.tab), .timerFired(.activate), .pointer(.away)], config: config)
        #expect(effects.last == .schedule(.close, after: 0.5))
        effects = state.handle(.timerFired(.close), config: config)
        #expect(state.stage == .collapsed)
        #expect(state.retracting == .peek)
        #expect(state.visibleStage == .peek)
        #expect(!state.suppressed)
    }

    @Test func returningDuringTheGraceKeepsThePanelAndReturningDuringTheCollapseReopensIt() {
        var (state, _) = run([.pointer(.tab), .timerFired(.activate), .timerFired(.expand), .pointer(.away)])
        #expect(state.pending == .close)
        _ = state.handle(.pointer(.panel), config: config)
        #expect(state.pending == nil)
        #expect(state.stage == .expanded)

        _ = state.handle(.pointer(.away), config: config)
        _ = state.handle(.timerFired(.close), config: config)
        #expect(state.collapsing)
        _ = state.handle(.pointer(.panel), config: config)
        #expect(state.stage == .expanded)
        #expect(!state.collapsing)
    }

    @Test func anUnpinnedFullPanelStaysWhenCollapseOnExitIsOff() {
        let config = NotchInteractionConfig(closesOnExit: false)
        let (state, effects) = run([.pointer(.tab), .timerFired(.activate), .timerFired(.expand), .pointer(.away)],
                                   config: config)
        #expect(state.stage == .expanded)
        #expect(!effects.contains(.schedule(.close, after: config.closeDelay)))
    }

    @Test func clickPinsAndAPinnedPanelIgnoresLeavingAndOutsideClicks() {
        var (state, _) = run([.pointer(.tab), .click])
        #expect(state.stage == .expanded)
        #expect(state.pinned)
        #expect(send(&state, .pointer(.away), config).isEmpty)
        #expect(send(&state, .outsideClick, config).isEmpty)
        #expect(state.stage == .expanded)
    }

    @Test func outsideClickDismissesAnUnpinnedPanelUnlessTurnedOff() {
        var (state, _) = run([.pointer(.tab), .timerFired(.activate)])
        _ = state.handle(.outsideClick, config: config)
        #expect(state.stage == .collapsed)

        let keep = NotchInteractionConfig(dismissesOnOutsideClick: false)
        (state, _) = run([.pointer(.tab), .timerFired(.activate)], config: keep)
        _ = state.handle(.outsideClick, config: keep)
        #expect(state.stage == .peek)
    }

    @Test func clickingAPinnedPanelClosesItAndSuppressesHoverUntilThePointerLeaves() {
        var (state, _) = run([.pointer(.tab), .click, .click])
        #expect(state.stage == .collapsed)
        #expect(state.suppressed)
        #expect(send(&state, .pointer(.tab), config).isEmpty)
        _ = state.handle(.pointer(.away), config: config)
        #expect(!state.suppressed)
        _ = state.handle(.retracted, config: config)
        #expect(send(&state, .pointer(.tab), config) == [.schedule(.activate, after: config.activationDelay)])
    }

    @Test func clickingWhenClickIsOffDoesNothing() {
        let config = NotchInteractionConfig(clickEnabled: false)
        let (state, effects) = run([.click], config: config)
        #expect(state.stage == .collapsed)
        #expect(effects.isEmpty)
    }

    @Test func pressAndHoldExpandsUnpinnedAndConsumesTheReleaseClick() {
        var (state, effects) = run([.pointer(.tab), .pressBegan])
        #expect(effects.last == .schedule(.hold, after: NotchInteractionConfig.standardHold))
        effects = state.handle(.timerFired(.hold), config: config)
        #expect(state.stage == .expanded)
        #expect(!state.pinned)
        #expect(effects == [.haptic])
        _ = state.handle(.pressEnded, config: config)
        #expect(send(&state, .click, config).isEmpty)
        #expect(state.stage == .expanded)
        #expect(!state.pinned)
        // The next click is a real click again.
        _ = state.handle(.click, config: config)
        #expect(state.pinned)
    }

    @Test func aShortPressIsAClickAndResumesTheHoverDwell() {
        var (state, effects) = run([.pointer(.tab), .pressBegan, .pressEnded])
        #expect(effects.suffix(2) == [.cancelTimer, .schedule(.activate, after: config.activationDelay)])
        let consumed = state.consumeHeldClick()
        #expect(!consumed)
        _ = state.handle(.click, config: config)
        #expect(state.pinned)
    }

    @Test func escapeCollapsesAndCancelsAPendingDwell() {
        var (state, effects) = run([.pointer(.tab), .escape])
        #expect(effects.last == .cancelTimer)
        #expect(state.suppressed)
        (state, _) = run([.pointer(.tab), .click, .escape])
        #expect(state.stage == .collapsed)
        #expect(state.retracting == .expanded)
    }

    @Test func swipeDownOpensAndSwipeUpCloses() {
        var (state, effects) = run([.pointer(.tab), .swipe(.down)])
        #expect(state.stage == .expanded)
        #expect(!state.pinned)
        #expect(effects.last == .haptic)
        _ = state.handle(.swipe(.up), config: config)
        #expect(state.stage == .collapsed)
        // Sideways swipes are module navigation, not stage changes.
        #expect(send(&state, .swipe(.left), config).isEmpty)
    }

    @Test func theShortcutTogglesAPinnedPanel() {
        var (state, _) = run([.toggle])
        #expect(state.stage == .expanded)
        #expect(state.pinned)
        _ = state.handle(.toggle, config: config)
        #expect(state.stage == .collapsed)
        #expect(!state.suppressed)
    }

    @Test func openKeepsAnExistingPinAndPinTogglesWithoutClosing() {
        var (state, _) = run([.click, .open(pinned: false)])
        #expect(state.pinned)
        _ = state.handle(.pin(false), config: config)
        #expect(state.stage == .expanded)
        #expect(state.pending == .close)
        _ = state.handle(.pin(true), config: config)
        #expect(state.pending == nil)
        #expect(state.pinned)
    }

    @Test func staleTimersAreIgnored() {
        var (state, _) = run([.pointer(.tab), .pointer(.away)])
        #expect(send(&state, .timerFired(.activate), config).isEmpty)
        #expect(state.stage == .collapsed)
        #expect(send(&state, .timerFired(.close), config).isEmpty)
    }

    @Test func resetCollapsesAtOnceAndKeepsThePointer() {
        var (state, _) = run([.pointer(.tab), .click, .escape])
        let effects = state.handle(.reset, config: config)
        #expect(effects.isEmpty)
        #expect(state.stage == .collapsed)
        #expect(!state.collapsing)
        #expect(!state.suppressed)
        #expect(state.pointer == .tab)
    }

    @Test func configClampsTimings() {
        let config = NotchInteractionConfig(activationDelay: -1, expandDelay: 10, closeDelay: .nan)
        #expect(config.activationDelay == 0)
        #expect(config.expandDelay == 2)
        #expect(config.closeDelay == NotchInteractionConfig.standardClose)
    }
}

@Suite struct NotchGestureTests {
    @Test func aSwipeIsRecognizedOncePerGestureOnItsDominantAxis() {
        var swipe = NotchSwipeRecognizer()
        swipe.begin()
        #expect(swipe.add(fingerX: 4, fingerY: 10) == nil)
        #expect(swipe.add(fingerX: 2, fingerY: 20) == .down)
        #expect(swipe.add(fingerX: 0, fingerY: 40) == nil)
        swipe.begin()
        #expect(swipe.add(fingerX: -30, fingerY: 4) == .left)
        swipe.begin()
        // A diagonal that never clearly favors one axis isn't a swipe.
        #expect(swipe.add(fingerX: 30, fingerY: -30) == nil)
    }

    @Test func fingerDirectionFollowsTheScrollingSetting() {
        let natural = NotchSwipeRecognizer.fingers(deltaX: 3, deltaY: -5, directionInverted: true)
        #expect(natural.x == 3 && natural.y == -5)
        let classic = NotchSwipeRecognizer.fingers(deltaX: 3, deltaY: -5, directionInverted: false)
        #expect(classic.x == -3 && classic.y == 5)
    }

    @Test func navigationStopsAtTheEndsAndDigitsPickModules() {
        let modules = ["Focus", "Tasks", "Calendar"]
        #expect(NotchModuleNavigation.neighbor(of: "Focus", in: modules, offset: 1) == "Tasks")
        #expect(NotchModuleNavigation.neighbor(of: "Focus", in: modules, offset: -1) == nil)
        #expect(NotchModuleNavigation.neighbor(of: "Calendar", in: modules, offset: 5) == nil)
        #expect(NotchModuleNavigation.neighbor(of: "Notes", in: modules, offset: 1) == "Focus")
        #expect(NotchModuleNavigation.module(forDigit: 2, in: modules) == "Tasks")
        #expect(NotchModuleNavigation.module(forDigit: 4, in: modules) == nil)
        #expect(NotchModuleNavigation.module(forDigit: 9, in: modules) == "Calendar")
        #expect(NotchModuleNavigation.module(forDigit: 0, in: modules) == nil)
        #expect(NotchModuleNavigation.offset(for: .left) == 1)
        #expect(NotchModuleNavigation.offset(for: .right) == -1)
        #expect(NotchModuleNavigation.wheelOffset(deltaX: 0, deltaY: -1) == 1)
        #expect(NotchModuleNavigation.wheelOffset(deltaX: 0, deltaY: 2) == -1)
        #expect(NotchModuleNavigation.wheelOffset(deltaX: 0, deltaY: 0.1) == 0)
    }
}

@Suite struct NotchShellGeometryTests {
    let tab = CGRect(x: 800, y: 950, width: 112, height: 32)

    @Test func proximityRisesInStepsAsThePointerApproaches() {
        #expect(NotchProximity.value(pointer: CGPoint(x: 850, y: 700), tab: tab) == 0)
        #expect(NotchProximity.value(pointer: CGPoint(x: 850, y: 960), tab: tab) == 1)
        let near = NotchProximity.value(pointer: CGPoint(x: 850, y: 950 - 30), tab: tab)
        #expect(near > 0.5 && near < 1)
        #expect((near * NotchProximity.steps).rounded() == near * NotchProximity.steps)
        let farther = NotchProximity.value(pointer: CGPoint(x: 850, y: 950 - 60), tab: tab)
        #expect(farther < near)
    }

    @Test func anAttachedTabGrowsAwayFromTheHousingWithinItsRoom() {
        let right = NotchProximity.grown(tab, attachment: .right, proximity: 1)
        #expect(right.minX == tab.minX)
        #expect(right.maxY == tab.maxY)
        #expect(right.width == tab.width + NotchProximity.attachedGrowth.width)
        #expect(right.height == tab.height + NotchProximity.attachedGrowth.height)
        let left = NotchProximity.grown(tab, attachment: .left, proximity: 1, maximumWidth: 116)
        #expect(left.maxX == tab.maxX)
        #expect(left.width == 116)
        let detached = NotchProximity.grown(tab, attachment: .detached, proximity: 0.5)
        #expect(detached.midX == tab.midX)
        #expect(NotchProximity.grown(tab, attachment: .right, proximity: 0) == tab)
        #expect(NotchProximity.canMorph(from: tab, to: right))
        #expect(NotchProximity.canMorph(from: tab, to: left))
        let halfway = NotchProximity.morph(from: tab, to: right, fraction: 0.5)
        #expect(halfway.minX == tab.minX && halfway.maxY == tab.maxY)
        #expect(NotchProximity.morph(from: tab, to: right, fraction: 1) == right)
    }

    @Test func aSideChangeDoesNotMorph() {
        let other = CGRect(x: 600, y: 950, width: 80, height: 32)
        #expect(!NotchProximity.canMorph(from: tab, to: other))
        #expect(!NotchProximity.canMorph(from: tab, to: tab))
    }

    @Test func aPeekRevealsTheStripAndTheFirstLines() {
        #expect(NotchPeek.fraction(expandedHeight: 192) == 0.5)
        #expect(NotchPeek.fraction(expandedHeight: 60) == 1)
        #expect(NotchPeek.fraction(expandedHeight: 0) == 1)
    }

    @Test func cornerRadiiDefaultToTheReleasedShapesAndStayWithinLimits() {
        let standard = NotchCornerRadii(preference: NotchCornerRadii.standard, tabHeight: 32)
        #expect(standard.attachedPanel == 12)
        #expect(standard.attachedTab == 12)
        #expect(standard.detachedPanel == 21)
        #expect(NotchCornerRadii(preference: 12, tabHeight: 30).detachedTab == 15)
        let large = NotchCornerRadii(preference: 100, tabHeight: 30)
        #expect(large.attachedPanel == NotchCornerRadii.range.upperBound)
        #expect(large.attachedTab == 15)
        #expect(large.detachedTab == 15)
        #expect(NotchCornerRadii(preference: -5).attachedPanel == NotchCornerRadii.range.lowerBound)
        #expect(NotchCornerRadii(preference: .nan).attachedPanel == NotchCornerRadii.standard)
    }
}

@Suite struct NotchSpringTests {
    @Test func smoothAtNormalSpeedIsTheReleasedMotion() {
        let spring = NotchSpring()
        #expect(spring.duration(from: 0, to: 1) == NotchMotion.duration(from: 0, opening: true))
        #expect(spring.duration(from: 1, to: 0) == NotchMotion.duration(from: 1, opening: false))
        #expect(spring.resizeDuration == NotchMotion.resizeDuration)
        for step in 0...20 {
            let elapsed = NotchMotion.openDuration * Double(step) / 20
            #expect(abs(spring.progress(elapsed: elapsed, duration: NotchMotion.openDuration, opening: true)
                        - NotchMotion.progress(elapsed: elapsed, duration: NotchMotion.openDuration, opening: true)) < 1e-9)
        }
    }

    @Test(arguments: NotchSpringPreset.allCases)
    func everyPresetRisesMonotonicallyAndEndsExactly(preset: NotchSpringPreset) {
        let spring = NotchSpring(preset: preset)
        let duration = spring.duration(from: 0, to: 1)
        var previous: CGFloat = 0
        for step in 0...40 {
            let value = spring.progress(elapsed: duration * Double(step) / 40, duration: duration, opening: true)
            #expect(value >= previous)
            #expect(value <= 1)
            previous = value
        }
        #expect(previous == 1)
    }

    @Test func presetsAndSpeedOrderTheDurations() {
        let snappy = NotchSpring(preset: .snappy).duration(from: 0, to: 1)
        let smooth = NotchSpring(preset: .smooth).duration(from: 0, to: 1)
        let relaxed = NotchSpring(preset: .relaxed).duration(from: 0, to: 1)
        #expect(snappy < smooth && smooth < relaxed)
        #expect(NotchSpring(speed: 2).duration(from: 0, to: 1) == smooth / 2)
        #expect(NotchSpring(speed: 10).speed == 2)
        // A peek-to-full morph is a partial distance.
        #expect(NotchSpring().duration(from: 0.5, to: 1) == NotchMotion.openDuration / 2)
        #expect(NotchSpring().duration(from: 0.99, to: 1) == 0.08)
    }
}

/// The closed island's sideways track swipe: the rubber band, the skip and the hover hold while fingers rest.
@Suite struct NotchTrackSwipeTests {
    let config = NotchInteractionConfig()

    @Test func theRubberBandFollowsTheFingersThenResists() {
        #expect(NotchTrackSwipe.stretch(for: 0) == 0)
        // Early travel follows the fingers closely, and the band is symmetric.
        #expect(abs(NotchTrackSwipe.stretch(for: 4) - 4 * 18 / (18 + 4 * 0.35)) < 0.0001)
        #expect(NotchTrackSwipe.stretch(for: -30) == -NotchTrackSwipe.stretch(for: 30))
        // Each extra point of travel adds less stretch, and it never reaches the maximum.
        let near = NotchTrackSwipe.stretch(for: 20), far = NotchTrackSwipe.stretch(for: 40)
        #expect(far > near && far - near < near)
        #expect(NotchTrackSwipe.stretch(for: 10_000) < NotchTrackSwipe.maximumStretch)
        #expect(NotchTrackSwipe.stretch(for: .nan) == 0)
    }

    @Test func fingersLeftPastTheThresholdSkipToTheNextTrackOnce() {
        var swipe = NotchTrackSwipe()
        swipe.begin()
        guard case let .stretch(first)? = swipe.add(fingerX: -30, fingerY: 2) else {
            Issue.record("expected a stretch")
            return
        }
        #expect(first < 0)
        guard case let .stretch(second)? = swipe.add(fingerX: -30, fingerY: 0) else {
            Issue.record("expected a stretch")
            return
        }
        #expect(second < first)
        #expect(swipe.add(fingerX: -15, fingerY: 0) == .skip(.next))
        #expect(swipe.finished)
        // The rest of the gesture does nothing, and lifting the fingers needs no release.
        #expect(swipe.add(fingerX: -60, fingerY: 0) == nil)
        #expect(swipe.end() == nil)
    }

    @Test func fingersRightSkipToThePreviousTrack() {
        var swipe = NotchTrackSwipe()
        swipe.begin()
        #expect(swipe.add(fingerX: 71, fingerY: 0) == .skip(.previous))
    }

    @Test func liftingBeforeTheThresholdSpringsBackWithoutSkipping() {
        var swipe = NotchTrackSwipe()
        swipe.begin()
        _ = swipe.add(fingerX: 40, fingerY: 0)
        #expect(swipe.end() == .release)
        #expect(swipe.finished)
    }

    @Test func aVerticalGestureIsLeftToTheOpenAndCloseSwipes() {
        var swipe = NotchTrackSwipe()
        swipe.begin()
        // A small sideways start stretches, then the fingers clearly go down: the band lets go.
        #expect(swipe.add(fingerX: 6, fingerY: 1) != nil)
        #expect(swipe.add(fingerX: 0, fingerY: 30) == .release)
        #expect(swipe.add(fingerX: 80, fingerY: 0) == nil)
        swipe.begin()
        // A diagonal holds still: neither a stretch nor a release.
        #expect(swipe.add(fingerX: 20, fingerY: 20) == nil)
        #expect(swipe.end() == nil)
    }

    @Test func anUnstartedSwipeIsFinished() {
        var swipe = NotchTrackSwipe()
        #expect(swipe.finished)
        #expect(swipe.add(fingerX: -80, fingerY: 0) == nil)
    }

    @Test func stretchingMovesOnlyTheEdgeOnTheSwipeSide() {
        let frame = CGRect(x: 100, y: 0, width: 260, height: 32)
        #expect(NotchTrackSwipe.stretched(frame, by: 20) == CGRect(x: 100, y: 0, width: 280, height: 32))
        #expect(NotchTrackSwipe.stretched(frame, by: -20) == CGRect(x: 80, y: 0, width: 280, height: 32))
        #expect(NotchTrackSwipe.stretched(frame, by: 0) == frame)
        #expect(NotchTrackSwipe.stretched(frame, by: .infinity) == frame)
    }

    @Test func restingFingersHoldTheHoverDwellUntilTheyLift() {
        var state = NotchInteractionState()
        _ = state.handle(.pointer(.tab), config: config)
        #expect(state.pending == .activate)
        #expect(state.handle(.swipeBegan, config: config) == [.cancelTimer])
        #expect(state.swiping)
        // Moving over the tab while the fingers rest doesn't restart the dwell, and a stale timer does nothing.
        #expect(state.handle(.pointer(.near(0.8)), config: config).isEmpty)
        #expect(state.handle(.pointer(.tab), config: config).isEmpty)
        #expect(state.handle(.timerFired(.activate), config: config).isEmpty)
        #expect(state.stage == .collapsed)
        // Lifting without a skip resumes the dwell.
        #expect(state.handle(.swipeEnded(consumed: false), config: config)
            == [.schedule(.activate, after: NotchInteractionConfig.standardActivation)])
        #expect(!state.swiping)
    }

    @Test func aSkipKeepsTheIslandClosedUntilThePointerLeaves() {
        var state = NotchInteractionState()
        _ = state.handle(.pointer(.tab), config: config)
        _ = state.handle(.swipeBegan, config: config)
        #expect(state.handle(.swipeEnded(consumed: true), config: config).isEmpty)
        #expect(state.suppressed)
        #expect(state.handle(.pointer(.tab), config: config).isEmpty)
        _ = state.handle(.pointer(.away), config: config)
        #expect(!state.suppressed)
        #expect(state.handle(.pointer(.tab), config: config) == [.schedule(.activate, after: config.activationDelay)])
    }

    @Test func aSwipeDownStillOpensAndAnOpenPanelIgnoresTheHold() {
        var state = NotchInteractionState()
        _ = state.handle(.pointer(.tab), config: config)
        _ = state.handle(.swipeBegan, config: config)
        _ = state.handle(.swipe(.down), config: config)
        #expect(state.stage == .expanded)
        #expect(!state.swiping)
        #expect(state.handle(.swipeEnded(consumed: false), config: config).isEmpty)
        #expect(state.handle(.swipeBegan, config: config).isEmpty)
        #expect(!state.swiping)
    }
}
