import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Live activities stream (Eave 2.6 · Notch Platform): overflow and hover layout, the meeting countdown, battery
// alerts and the Focus filter. Synthetic data only.

@Suite struct NotchLiveActivitiesLayoutTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func entry(_ id: String, _ priority: NotchActivityPriority, _ width: NotchActivityLayout.Width = .standard,
               age: TimeInterval = 0) -> NotchActivityLayout.Entry {
        .init(id: id, priority: priority, width: width, updated: now.addingTimeInterval(-age))
    }

    func resolve(_ entries: [NotchActivityLayout.Entry], maximumWidth: CGFloat = .infinity) -> NotchActivityLayout.Selection {
        NotchActivityLayout.resolve(entries, now: now, cue: false, cuePending: false, preview: { false },
                                    previewReserved: false, maximumWidth: maximumWidth)
    }

    @Test func activitiesThatDontFitShowAPlusBadgeWithItsOwnRoom() {
        let selection = resolve([entry("meeting", .critical), entry("mic", .live, .minimal),
                                 entry("timer", .live, .standard, age: 60)])
        #expect(selection.tab == .activities(["meeting", "mic"]))
        #expect(selection.overflow == 1)
        #expect(selection.showsOverflow)
        #expect(selection.width == 112 + 32 + NotchActivityLayout.overflowBadgeWidth)
    }

    @Test func theBadgeIsDroppedWhenItWouldPassTheCombinedCapOrDetachTheTab() {
        // 112 + 112 already reaches 224 of 228, so the count stays but the badge doesn't draw or widen the tab.
        let full = resolve([entry("a", .critical), entry("b", .live), entry("c", .live, .minimal, age: 9)])
        #expect(full.shown.count == 2)
        #expect(full.overflow == 1)
        #expect(!full.showsOverflow)
        #expect(full.width == 224)
        let narrow = resolve([entry("a", .critical, .wide), entry("b", .live, .wide)], maximumWidth: 170)
        #expect(narrow.overflow == 1)
        #expect(!narrow.showsOverflow)
        #expect(narrow.width == 156)
    }

    @Test func ambientWorkWaitingBehindLiveActivitiesIsNotCounted() {
        let selection = resolve([entry("timer", .live), entry("due", .ambient, .short), entry("battery", .ambient, .short)])
        #expect(selection.tab == .activities(["timer"]))
        #expect(selection.overflow == 0)
        #expect(!selection.showsOverflow)
        #expect(resolve([entry("a", .ambient, .short), entry("b", .ambient, .short), entry("c", .ambient, .minimal)])
            .overflow == 1)
    }

    @Test func theCueAndIdleTabsNeverShowABadge() {
        let entries = [entry("a", .critical), entry("b", .live), entry("c", .live)]
        let cue = NotchActivityLayout.resolve(entries, now: now, cue: true, cuePending: true, preview: { false },
                                              previewReserved: false)
        #expect(cue.overflow == 0)
        #expect(resolve([]).overflow == 0)
    }

    @Test func hoverAddsTheControlsThatFitInOrder() {
        let timer = NotchActivityLayout.hover(.standard, controls: [.icon, .icon, .icon])
        #expect(timer.controls == 3)
        #expect(timer.width == CGFloat(112 + 3 * 26))
        #expect(timer.detachedWidth == NotchActivityLayout.detachedWidth + 3 * 26)
        let meeting = NotchActivityLayout.hover(.standard, controls: [.labelled, .icon], maximumWidth: 180)
        #expect(meeting.controls == 1)
        #expect(meeting.width == 168)
        // Never past the hover cap, and never wider than the floating pair.
        let wide = NotchActivityLayout.hover(.wide, controls: Array(repeating: .labelled, count: 4))
        #expect(wide.width <= NotchActivityLayout.maximumHoverWidth)
        #expect(wide.controls == 2)
        #expect(NotchActivityLayout.hover(.wide, controls: [.labelled, .labelled]).detachedWidth
            == NotchActivityLayout.detachedPairWidth)
        #expect(NotchActivityLayout.hover(.short, controls: []).controls == 0)
        #expect(NotchActivityLayout.hover(.wide, controls: [.icon], maximumWidth: 160).controls == 0)
    }
}

@Suite struct NotchMeetingCountdownTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func event(_ id: String, in minutes: Double, lasting duration: Double = 30) -> NotchMeetingCountdown.Candidate {
        let start = now.addingTimeInterval(minutes * 60)
        return .init(id: id, start: start, end: start.addingTimeInterval(duration * 60))
    }

    @Test func anEventWithinTheLeadCountsDownInWholeMinutesRoundedUp() throws {
        let countdown = try #require(NotchMeetingCountdown.resolve([event("standup", in: 3.2)], now: now))
        #expect(countdown.phase == .upcoming(minutes: 4))
        #expect(countdown.label == "in 4 min")
        #expect(countdown.shortLabel == "4m")
        #expect(countdown.priority == .critical)
        #expect(countdown.spoken(title: "Standup") == "Standup starts in 4 minutes")
        #expect(NotchMeetingCountdown.resolve([event("soon", in: 0.1)], now: now)?.label == "in 1 min")
    }

    @Test func theLeadIsConfigurable() {
        #expect(NotchMeetingCountdown.resolve([event("later", in: 16)], now: now) == nil)
        #expect(NotchMeetingCountdown.resolve([event("later", in: 15)], now: now) != nil)
        #expect(NotchMeetingCountdown.resolve([event("later", in: 16)], now: now, lead: 30 * 60) != nil)
        #expect(NotchMeetingCountdown.resolve([event("later", in: 6)], now: now, lead: 5 * 60) == nil)
    }

    @Test func anEventInProgressReadsNowWithProgress() throws {
        let countdown = try #require(NotchMeetingCountdown.resolve([event("review", in: -15, lasting: 60)], now: now))
        #expect(countdown.label == "Now")
        #expect(countdown.priority == .live)
        #expect(countdown.progress == 0.25)
        #expect(countdown.spoken(title: "Review") == "Review, in progress")
        #expect(NotchMeetingCountdown.resolve([event("done", in: -30, lasting: 30)], now: now) == nil)
    }

    @Test func aComingMeetingWinsOverTheCurrentOne() {
        let events = [event("current", in: -20, lasting: 30), event("next", in: 10), event("after", in: 12)]
        #expect(NotchMeetingCountdown.resolve(events, now: now)?.id == "next")
        #expect(NotchMeetingCountdown.resolve(events, now: now, lead: 5 * 60)?.id == "current")
        // The most recently started of overlapping events, then the identifier.
        let overlapping = [event("early", in: -40, lasting: 60), event("b", in: -5), event("a", in: -5)]
        #expect(NotchMeetingCountdown.resolve(overlapping, now: now)?.id == "a")
    }

    @Test func dismissedAndAllDayLengthEventsAreSkipped() {
        let events = [event("next", in: 5), event("other", in: 8)]
        #expect(NotchMeetingCountdown.resolve(events, now: now, dismissed: ["next"])?.id == "other")
        #expect(NotchMeetingCountdown.resolve([event("trip", in: -60, lasting: 13 * 60)], now: now) == nil)
    }
}

@Suite struct NotchBatteryTrackerTests {
    func reading(_ percent: Int, plugged: Bool = false, charging: Bool? = nil) -> NotchBatteryReading {
        .init(percent: percent, pluggedIn: plugged, charging: charging ?? plugged)
    }

    @Test func pluggingInAndUnpluggingAreReportedAfterTheFirstReading() {
        var tracker = NotchBatteryTracker()
        #expect(tracker.update(reading(60), fullThreshold: nil).isEmpty)
        #expect(tracker.update(reading(60, plugged: true), fullThreshold: nil) == [.pluggedIn])
        #expect(tracker.update(reading(61, plugged: true), fullThreshold: nil).isEmpty)
        #expect(tracker.update(reading(61), fullThreshold: nil) == [.unplugged])
    }

    @Test func eachLowThresholdAlertsOncePerDischarge() {
        var tracker = NotchBatteryTracker()
        #expect(tracker.update(reading(22), fullThreshold: nil).isEmpty)
        #expect(tracker.update(reading(20), fullThreshold: nil) == [.low(threshold: 20)])
        #expect(tracker.update(reading(15), fullThreshold: nil).isEmpty)
        #expect(tracker.update(reading(10), fullThreshold: nil) == [.low(threshold: 10)])
        #expect(tracker.update(reading(9), fullThreshold: nil).isEmpty)
        // Charging re-arms both alerts.
        _ = tracker.update(reading(12, plugged: true), fullThreshold: nil)
        #expect(tracker.update(reading(12), fullThreshold: nil) == [.unplugged, .low(threshold: 20)])
    }

    @Test func aDropPastBothThresholdsAlertsOnlyTheCriticalOne() {
        var tracker = NotchBatteryTracker()
        #expect(tracker.update(reading(8), fullThreshold: nil) == [.low(threshold: 10)])
        #expect(tracker.update(reading(7), fullThreshold: nil).isEmpty)
    }

    @Test func theFullChargeAlertNeedsACrossingWhilePluggedIn() {
        var tracker = NotchBatteryTracker()
        _ = tracker.update(reading(78, plugged: true), fullThreshold: 80)
        #expect(tracker.update(reading(80, plugged: true), fullThreshold: 80) == [.full(threshold: 80)])
        // Optimized charging can wobble across the threshold; the alert waits for the next charge.
        _ = tracker.update(reading(79, plugged: true, charging: false), fullThreshold: 80)
        #expect(tracker.update(reading(80, plugged: true), fullThreshold: 80).isEmpty)
        // Plugging in above the threshold doesn't announce it, and off means off.
        var above = NotchBatteryTracker()
        _ = above.update(reading(90), fullThreshold: 80)
        #expect(above.update(reading(90, plugged: true), fullThreshold: 80) == [.pluggedIn])
        var off = NotchBatteryTracker()
        _ = off.update(reading(99, plugged: true), fullThreshold: nil)
        #expect(off.update(reading(100, plugged: true), fullThreshold: nil).isEmpty)
    }

    @Test func readingsChooseASymbolAndWords() {
        #expect(reading(84, plugged: true).symbol == "battery.100percent.bolt")
        #expect(reading(80, plugged: true, charging: false).symbol == "battery.75percent")
        #expect(reading(8).symbol == "battery.0percent")
        #expect(reading(50).symbol == "battery.50percent")
        #expect(reading(100).symbol == "battery.100percent")
        #expect(reading(20).isLow)
        #expect(!reading(20, plugged: true).isLow)
        #expect(reading(84, plugged: true).spoken == "Battery 84 percent, charging")
        #expect(reading(84, plugged: true, charging: false).spoken == "Battery 84 percent, plugged in")
        #expect(NotchBatteryReading(percent: 140, pluggedIn: false, charging: true).percent == 100)
        #expect(!NotchBatteryReading(percent: 40, pluggedIn: false, charging: true).charging)
    }
}

@Suite struct NotchFocusFilterTests {
    @Test func aSessionStartsOnlyAsTheFilterTurnsOnAndAsksForIt() {
        #expect(NotchFocusFilter.startsSession(wasActive: false, isActive: true, startsAutomatically: true))
        #expect(!NotchFocusFilter.startsSession(wasActive: false, isActive: true, startsAutomatically: false))
        #expect(!NotchFocusFilter.startsSession(wasActive: true, isActive: true, startsAutomatically: true))
        #expect(!NotchFocusFilter.startsSession(wasActive: true, isActive: false, startsAutomatically: true))
    }
}
