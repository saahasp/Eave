import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Island notch (ADR 0022): which activities show in the left and right ears, and how wide each ear is. Synthetic
// activity identifiers only.

@Suite struct NotchIslandLayoutTests {
    typealias Layout = NotchIslandLayout

    // Built-in activity shapes, reduced to what the layout reads.
    let timer = Layout.Item(id: "eave.timer/digits", priority: .live, width: .standard, hasTrailing: true)
    let music = Layout.Item(id: "eave.media/nowPlaying", priority: .ambient, width: .short, hasTrailing: true)
    let meeting = Layout.Item(id: "eave.system/meeting", priority: .critical, width: .standard, hasTrailing: true)
    let agent = Layout.Item(id: "eave.agents/agent", priority: .live, width: .standard, hasTrailing: true)
    let stopwatch = Layout.Item(id: "eave.focusTools/stopwatch", priority: .live, width: .standard, hasTrailing: true)
    let devices = Layout.Item(id: "eave.system/devices", priority: .live, width: .short, hasTrailing: true,
                              placement: .trailing)
    let moon = Layout.Item(id: "eave.system/focus-mode", priority: .ambient, width: .minimal, hasTrailing: false)
    let headline = Layout.Item(id: "eave.timer/waiting", priority: .critical, width: .wide, hasTrailing: true)
    let deadlines = Layout.Item(id: "eave.deadlines/due", priority: .ambient, width: .short, hasTrailing: true)

    @Test func noActivityHidesTheIslandInTheHardware() {
        let selection = Layout.resolve([])
        #expect(selection == .empty)
        #expect(selection.ears == .hidden)
        #expect(selection.ears.leading == 0 && selection.ears.trailing == 0)
        #expect(selection.ears.islandWidth(housing: 200) == 200)
        #expect(Layout.ears(.init(leading: 0, trailing: 0)) == .hidden)
    }

    @Test func aTimerPutsItsIconLeftAndItsDigitsRightOnBalancedEars() {
        let selection = Layout.resolve([timer])
        #expect(selection.primary == timer)
        #expect(selection.secondary == nil)
        #expect(selection.content == .init(leading: Layout.glyphWidth, trailing: Layout.valueWidth(.standard)))
        // Digits need 8 + 50 + 12 = 70 points; the icon's ear grows to match, so the island is symmetric about the housing.
        #expect(selection.ears == .init(leading: 65, trailing: 65))
        #expect(selection.ears.islandWidth(housing: 200) == 330)
    }

    @Test func musicShowsArtworkLeftAndBarsRight() {
        let selection = Layout.resolve([music])
        #expect(selection.content == .init(leading: 20, trailing: 34))
        #expect(selection.ears == .init(leading: 49, trailing: 49))
    }

    @Test func aGlyphOnlyActivityStaysOnTheLeftWithAMatchingRightEar() {
        let selection = Layout.resolve([moon])
        #expect(selection.content == .init(leading: 20, trailing: 0))
        #expect(selection.ears == .init(leading: Layout.minimumEar, trailing: Layout.minimumEar))
    }

    @Test func theCameraAndMicrophoneIndicatorSitsInTheRightEar() {
        let selection = Layout.resolve([devices])
        #expect(selection.content == .init(leading: 0, trailing: 46))
        #expect(selection.ears == .init(leading: 61, trailing: 61))
    }

    @Test func aSecondActivityAddsItsGlyphInwardOfThePrimarysOnTheLeft() {
        // A meeting about to start leads the running timer.
        let selection = Layout.resolve([meeting, timer])
        #expect(selection.primary == meeting)
        #expect(selection.secondary == timer)
        #expect(selection.overflow == 0)
        #expect(!selection.showsOverflow)
        #expect(selection.content == .init(leading: 46, trailing: 50))
        #expect(selection.ears == .init(leading: 65, trailing: 65))
    }

    @Test func aSecondTrailingActivityJoinsTheRightEar() {
        let selection = Layout.resolve([timer, devices])
        #expect(selection.secondary == devices)
        #expect(selection.content == .init(leading: 20, trailing: 102))
        // The left ear balances only up to a standard value, so it doesn't spread over the app's menus.
        #expect(selection.ears == .init(leading: Layout.balancedEar, trailing: 117))
    }

    @Test func activitiesBeyondTheSecondAreCountedByABadgeInTheRightEar() {
        let selection = Layout.resolve([meeting, timer, agent, stopwatch])
        #expect(selection.secondary == timer)
        #expect(selection.overflow == 2)
        #expect(selection.showsOverflow)
        #expect(selection.content == .init(leading: 46, trailing: 74))
        #expect(selection.ears == .init(leading: 65, trailing: 89))
    }

    @Test func ambientActivitiesWaitingBehindLiveWorkArentShownOrCounted() {
        let selection = Layout.resolve([timer, music, deadlines])
        #expect(selection.primary == timer)
        #expect(selection.secondary == nil)
        #expect(selection.overflow == 0)
        #expect(selection.ears == .init(leading: 65, trailing: 65))
        // Ambient activities share the island with each other.
        let ambient = Layout.resolve([music, deadlines, moon])
        #expect(ambient.secondary == deadlines)
        #expect(ambient.overflow == 1)
    }

    @Test func aWideHeadlineWidensOnlyItsOwnEar() {
        let selection = Layout.resolve([headline])
        #expect(selection.ears == .init(leading: 65, trailing: 119))
        #expect(Layout.single(.wide) == selection.ears)
    }

    @Test func earsKeepToThePerEarMaximumAndDropWhatDoesntFit() {
        // Both ears cap at the maximum; the value's text then shortens, shrinks and truncates.
        #expect(Layout.resolve([headline], maximumEar: 90).ears == .init(leading: 65, trailing: 90))
        #expect(Layout.resolve([timer], maximumEar: 60).ears == .init(leading: 60, trailing: 60))
        // A second glyph needs 62 on the left and the badge 94 on the right: neither fits in 60.
        let tight = Layout.resolve([meeting, timer, agent], maximumEar: 60)
        #expect(tight.secondary == nil)
        #expect(tight.overflow == 2)
        #expect(!tight.showsOverflow)
        #expect(tight.ears == .init(leading: 60, trailing: 60))
        // The primary always shows, even past a tiny maximum.
        #expect(Layout.resolve([timer], maximumEar: 20).ears == .init(leading: 20, trailing: 20))
        #expect(Layout.resolve([timer], maximumEar: 0).primary == timer)
    }

    @Test func hoverAddsTheControlsThatFitToTheRightEarOnly() {
        let resting = Layout.resolve([timer]).ears
        let hover = Layout.hover(timer, resting: resting, controls: [.icon, .icon, .icon])
        #expect(hover.controls == 3)
        // 4 + 50 + 3 × 26 + 11
        #expect(hover.ears == .init(leading: 65, trailing: 143))
        // The hover cap and the per-ear maximum both limit it, in order.
        let capped = Layout.hover(timer, resting: resting, controls: [.icon, .icon, .icon], maximumEar: 120)
        #expect(capped.controls == 2)
        #expect(capped.ears == .init(leading: 65, trailing: 117))
        let labelled = Layout.hover(meeting, resting: resting, controls: [.labelled, .icon])
        #expect(labelled.controls == 2)
        #expect(labelled.ears.trailing == 147)
        #expect(labelled.ears.trailing <= Layout.maximumHoverEar)
    }

    @Test func hoverNeverNarrowsAnEarAndNeedsRoomForOneControl() {
        let resting = Layout.resolve([meeting, timer, agent]).ears
        let hover = Layout.hover(meeting, resting: resting, controls: [.icon])
        #expect(hover.ears.leading == resting.leading)
        #expect(hover.ears.trailing >= resting.trailing)
        let none = Layout.hover(timer, resting: resting, controls: [.icon], maximumEar: 70)
        #expect(none.controls == 0)
        #expect(none.ears == resting)
    }

    @Test func earsFadeOutEarlyInTheRevealAndBackOnClose() {
        #expect(Layout.earVisibility(revealProgress: 0) == 1)
        #expect(Layout.earVisibility(revealProgress: Layout.earFadeStart) == 1)
        #expect(abs(Layout.earVisibility(revealProgress: 0.07) - 0.5) < 0.0001)
        #expect(Layout.earVisibility(revealProgress: Layout.earFadeEnd) == 0)
        #expect(Layout.earVisibility(revealProgress: 1) == 0)
        #expect(Layout.earVisibility(revealProgress: -0.2) == 1)
        let samples = stride(from: 0.0, through: 1.0, by: 0.01).map { Layout.earVisibility(revealProgress: $0) }
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func widthsAreDeterministicForTheSameActivities() {
        let items = [meeting, timer, agent]
        #expect(Layout.resolve(items, maximumEar: 150) == Layout.resolve(items, maximumEar: 150))
        for width in NotchActivityLayout.Width.allCases {
            let item = Layout.Item(id: "synthetic", priority: .live, width: width, hasTrailing: true)
            let ears = Layout.resolve([item]).ears
            #expect(ears.leading >= Layout.minimumEar && ears.trailing >= Layout.minimumEar)
            let natural: CGFloat = Layout.innerInset + Layout.valueWidth(width) + Layout.outerInset
            #expect(ears.trailing == max(Layout.minimumEar, natural))
        }
    }
}
