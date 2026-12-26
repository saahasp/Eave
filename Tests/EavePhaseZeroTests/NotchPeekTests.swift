import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Notch peeks (ADR 0023): the queue, durations, the island layout, and the trackers and planners behind each source.
// Synthetic identifiers and titles only.

@Suite struct NotchPeekQueueTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func request(_ id: String, _ kind: NotchPeekKind, at offset: TimeInterval = 0, priority: NotchPeekPriority? = nil,
                 key: String? = nil, dedupe: TimeInterval = 0) -> NotchPeekRequest {
        NotchPeekRequest(id: id, kind: kind, priority: priority, coalescingKey: key, dedupeWindow: dedupe,
                         requested: t0.addingTimeInterval(offset))
    }

    @Test func aPeekShowsForItsDurationThenEnds() {
        var queue = NotchPeekQueue()
        queue.offer(request("task/1", .taskCompleted), at: t0)
        #expect(queue.showing == nil)
        let r1 = queue.advance(at: t0, blocked: false)
        #expect(r1)
        #expect(queue.showing?.request.id == "task/1")
        #expect(queue.showing?.ends == t0.addingTimeInterval(3.5))
        #expect(queue.nextDeadline(blocked: false) == t0.addingTimeInterval(3.5))
        let r2 = queue.advance(at: t0.addingTimeInterval(3.4), blocked: false)
        #expect(!r2)
        let r3 = queue.advance(at: t0.addingTimeInterval(3.5), blocked: false)
        #expect(r3)
        #expect(queue.showing == nil)
        #expect(queue.nextDeadline(blocked: false) == nil)
    }

    @Test func peeksQueueInPriorityOrderThenOldestFirst() {
        var queue = NotchPeekQueue()
        queue.offer(request("track", .track), at: t0)
        queue.offer(request("task", .taskCompleted, at: 0.1), at: t0.addingTimeInterval(0.1))
        queue.offer(request("deadline", .deadline, at: 0.2), at: t0.addingTimeInterval(0.2))
        queue.advance(at: t0.addingTimeInterval(0.2), blocked: false)
        #expect(queue.showing?.request.id == "task")
        queue.advance(at: t0.addingTimeInterval(3.7), blocked: false)
        #expect(queue.showing?.request.id == "deadline")
        // The track change waited longer than its 6 seconds and is no longer worth showing.
        queue.advance(at: t0.addingTimeInterval(7.7), blocked: false)
        #expect(queue.showing == nil)
        #expect(queue.pending.isEmpty)
    }

    @Test func aHigherPriorityPreemptsAndTheInterruptedPeekIsDropped() {
        var queue = NotchPeekQueue()
        queue.offer(request("track", .track), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.offer(request("meeting", .meeting, at: 1), at: t0.addingTimeInterval(1))
        let r4 = queue.advance(at: t0.addingTimeInterval(1), blocked: false)
        #expect(r4)
        #expect(queue.showing?.request.id == "meeting")
        #expect(queue.pending.isEmpty)
    }

    @Test func anEqualPriorityWaitsForTheShowingPeek() {
        var queue = NotchPeekQueue()
        queue.offer(request("task", .taskCompleted), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.offer(request("agent", .agent, at: 1), at: t0.addingTimeInterval(1))
        queue.advance(at: t0.addingTimeInterval(1), blocked: false)
        #expect(queue.showing?.request.id == "task")
        #expect(queue.pending.map(\.id) == ["agent"])
    }

    @Test func theSameKeyReplacesTheShowingPeekAndRestartsItsTime() {
        var queue = NotchPeekQueue()
        queue.offer(request("track/a", .track), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.offer(request("track/b", .track, at: 2), at: t0.addingTimeInterval(2))
        #expect(queue.showing?.request.id == "track/b")
        #expect(queue.showing?.ends == t0.addingTimeInterval(5.5))
        #expect(queue.pending.isEmpty)
    }

    @Test func theSameKeyReplacesAPendingPeekInPlace() {
        var queue = NotchPeekQueue()
        queue.offer(request("meeting", .meeting), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.offer(request("net/off", .connectivity, at: 0.5), at: t0)
        queue.offer(request("task", .taskCompleted, at: 0.6), at: t0)
        queue.offer(request("net/on", .connectivity, at: 0.7), at: t0)
        #expect(queue.pending.map(\.id) == ["net/on", "task"])
    }

    @Test func repeatsWithinTheDedupeWindowAreDropped() {
        var queue = NotchPeekQueue()
        let r5 = queue.offer(request("welcome", .welcomeBack, dedupe: 60), at: t0)
        #expect(r5)
        queue.advance(at: t0, blocked: false)
        queue.advance(at: t0.addingTimeInterval(5), blocked: false)
        let r6 = queue.offer(request("welcome", .welcomeBack, at: 30, dedupe: 60), at: t0.addingTimeInterval(30))
        #expect(!r6)
        let r7 = queue.offer(request("welcome", .welcomeBack, at: 61, dedupe: 60), at: t0.addingTimeInterval(61))
        #expect(r7)
    }

    @Test func anOpenPanelBlocksPeeksUntilTheyGoStale() {
        var queue = NotchPeekQueue()
        queue.offer(request("task", .taskCompleted), at: t0)
        let r8 = queue.advance(at: t0, blocked: true)
        #expect(!r8)
        #expect(queue.showing == nil)
        #expect(queue.nextDeadline(blocked: true) == t0.addingTimeInterval(20))
        // The panel closes in time: the peek shows then.
        queue.advance(at: t0.addingTimeInterval(10), blocked: false)
        #expect(queue.showing?.request.id == "task")
        // Opening the panel ends a showing peek rather than drawing over it.
        queue.advance(at: t0.addingTimeInterval(11), blocked: true)
        #expect(queue.showing == nil)
        #expect(queue.pending.isEmpty)
    }

    @Test func aBlockedPeekPastItsWaitNeverShows() {
        var queue = NotchPeekQueue()
        queue.offer(request("track", .track), at: t0)
        queue.advance(at: t0, blocked: true)
        queue.advance(at: t0.addingTimeInterval(6), blocked: false)
        #expect(queue.showing == nil)
    }

    @Test func theQueueKeepsFourAndDropsTheLowestOldest() {
        var queue = NotchPeekQueue()
        queue.offer(request("meeting", .meeting), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.offer(request("a", .track, key: "a"), at: t0)
        queue.offer(request("b", .taskCompleted, at: 0.1, key: "b"), at: t0)
        queue.offer(request("c", .audioOutput, at: 0.2, key: "c"), at: t0)
        queue.offer(request("d", .deadline, at: 0.3, key: "d"), at: t0)
        queue.offer(request("e", .agent, at: 0.4, key: "e"), at: t0)
        #expect(queue.pending.count == NotchPeekQueue.maximumPending)
        #expect(queue.pending.map(\.id) == ["b", "c", "d", "e"])
    }

    @Test func dismissEndsTheShowingPeek() {
        var queue = NotchPeekQueue()
        queue.offer(request("task", .taskCompleted), at: t0)
        queue.advance(at: t0, blocked: false)
        queue.dismiss()
        #expect(queue.showing == nil)
        queue.offer(request("x", .agent), at: t0)
        queue.reset()
        #expect(queue.pending.isEmpty)
    }

    @Test func kindsHaveSensibleDefaults() {
        #expect(NotchPeekKind.allCases.allSatisfy { (3...4).contains($0.baseDuration) })
        #expect(NotchPeekKind.allCases.filter { !$0.enabledByDefault } == [.welcomeBack])
        #expect(NotchPeekKind.meeting.defaultPriority > NotchPeekKind.taskCompleted.defaultPriority)
        #expect(NotchPeekKind.taskCompleted.defaultPriority > NotchPeekKind.track.defaultPriority)
    }
}

@Suite struct NotchPeekTimingTests {
    @Test func longTitlesGetTimeToScrollOnceWithinTheCap() {
        #expect(NotchPeekTiming.duration(.track, overflow: 0, scrolls: true) == 3.5)
        #expect(NotchPeekTiming.duration(.track, overflow: 100, scrolls: false) == 3.5)
        let scrolled = NotchPeekTiming.duration(.track, overflow: 64, scrolls: true)
        #expect(abs(scrolled - (2 + 1.6 + 1.5)) < 0.0001)
        #expect(NotchPeekTiming.duration(.track, overflow: 2000, scrolls: true) == NotchPeekTiming.maximumDuration)
        #expect(NotchPeekTiming.duration(.meeting, overflow: 8, scrolls: true) == 4)
    }
}

@Suite struct NotchPeekLayoutTests {
    typealias Layout = NotchIslandLayout

    @Test func aPeekPutsTheGlyphLeftAndTheLabelAndTextRight() {
        let peek = Layout.peek(labelWidth: 30, textWidth: 80)
        #expect(peek.textWidth == 80)
        #expect(peek.overflow == 0)
        #expect(peek.showsLabel)
        // 4 + 30 + 6 + 80 + 11 = 131 on the right; the left ear balances up to the standard value width.
        #expect(peek.ears.trailing == 131)
        #expect(peek.ears.leading == Layout.balancedEar)
    }

    @Test func longTextIsCappedAndScrolls() {
        let peek = Layout.peek(labelWidth: 0, textWidth: 300)
        #expect(peek.textWidth == Layout.peekMaximumText)
        #expect(peek.overflow == 300 - Layout.peekMaximumText)
        #expect(peek.ears.trailing == Layout.innerInset + Layout.peekMaximumText + Layout.outerInset)
    }

    @Test func theEarCapLimitsTheTextAfterTheLabel() {
        let peek = Layout.peek(labelWidth: 40, textWidth: 200, maximumEar: 120)
        #expect(peek.ears.trailing == 120)
        #expect(peek.textWidth == CGFloat(59)) // 120 - 4 - 11 - 40 - 6
        #expect(peek.overflow == 200 - peek.textWidth)
    }

    @Test func privacyLeavesTheGlyphAndLabelOnly() {
        let peek = Layout.peek(labelWidth: 30, textWidth: 0)
        #expect(peek.textWidth == 0)
        #expect(peek.ears.trailing == Layout.innerInset + 30 + Layout.outerInset)
        let iconOnly = Layout.peek(labelWidth: 0, textWidth: 0)
        #expect(iconOnly.ears == Layout.ears(.init(leading: Layout.glyphWidth, trailing: 0)))
    }

    @Test func aSliverOfTextIsDroppedRatherThanScrolled() {
        let peek = Layout.peek(labelWidth: 80, textWidth: 100, maximumEar: 110)
        #expect(peek.textWidth == 0)
        #expect(peek.overflow == 0)
        #expect(peek.showsLabel)
    }
}

@Suite struct NotchPeekSourceRuleTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    @Test func theChangeTrackerBaselinesThenReportsChanges() {
        var tracker = NotchChangeTracker<String, String>()
        let r9 = tracker.update(["run-1": "waiting"])
        #expect(r9.isEmpty)
        #expect(tracker.hasBaseline)
        let r10 = tracker.update(["run-1": "waiting"])
        #expect(r10.isEmpty)
        let changes = tracker.update(["run-1": "done", "run-2": "running"]).sorted { $0.key < $1.key }
        #expect(changes == [.init(key: "run-1", old: "waiting", new: "done"), .init(key: "run-2", old: nil, new: "running")])
        tracker.reset()
        let r11 = tracker.update(["run-3": "waiting"])
        #expect(r11.isEmpty)
    }

    @Test func meetingTriggersFireOnceAMinuteBeforeAndAtTheStart() {
        let start = t0.addingTimeInterval(600)
        let triggers = NotchMeetingPeek.triggers([.init(id: "cal/evt/1", start: start, end: start.addingTimeInterval(1800))])
        #expect(triggers.map(\.id) == ["cal/evt/1#soon", "cal/evt/1#now"])
        let early = NotchPeekSchedule.due(triggers, now: t0, fired: [])
        #expect(early.due.isEmpty)
        #expect(early.next == start.addingTimeInterval(-60))
        let soon = NotchPeekSchedule.due(triggers, now: start.addingTimeInterval(-30), fired: [])
        #expect(soon.due.map(\.id) == ["cal/evt/1#soon"])
        #expect(soon.next == start)
        let now = NotchPeekSchedule.due(triggers, now: start.addingTimeInterval(10), fired: ["cal/evt/1#soon"])
        #expect(now.due.map(\.id) == ["cal/evt/1#now"])
        // Missed while asleep: no late "Now" two minutes in.
        #expect(NotchPeekSchedule.due(triggers, now: start.addingTimeInterval(120), fired: []).due.isEmpty)
        #expect(NotchMeetingPeek.parse("cal/evt/1#now")! == ("cal/evt/1", .now))
    }

    @Test func overlongEventsAreNotMeetings() {
        let triggers = NotchMeetingPeek.triggers([.init(id: "trip", start: t0, end: t0.addingTimeInterval(13 * 3600))])
        #expect(triggers.isEmpty)
    }

    @Test func timedDeadlinesCountDownAtAnHourAndFifteenMinutes() {
        let due = t0.addingTimeInterval(2 * 3600)
        let triggers = NotchDeadlineCountdown.triggers([.init(id: "canvas:1", deadline: .instant(due))], now: t0,
                                                       calendar: calendar)
        #expect(triggers.map(\.id) == ["canvas:1#60", "canvas:1#15"])
        #expect(triggers[0].fireAt == due.addingTimeInterval(-3600))
        // Each fires within two minutes of its moment, or not at all.
        #expect(triggers[0].until == due.addingTimeInterval(-3600 + 120))
        #expect(triggers[1].until == due.addingTimeInterval(-900 + 120))
        #expect(NotchDeadlineCountdown.minutesLeft(until: due, now: due.addingTimeInterval(-890)) == 15)
        #expect(NotchDeadlineCountdown.parse("task:list/a#15")! == ("task:list/a", 15))
        #expect(NotchDeadlineCountdown.label(minutes: 60, dayOnly: false) == "Due in 1 hr")
        #expect(NotchDeadlineCountdown.label(minutes: 15, dayOnly: false) == "Due in 15 min")
        #expect(NotchDeadlineCountdown.label(minutes: 60, dayOnly: true) == "Due tonight")
    }

    @Test func dateOnlyDeadlinesPeekAtElevenAtNight() {
        // 2026-10-13 10:30 in New York.
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 10, minute: 30))!
        let triggers = NotchDeadlineCountdown.triggers([.init(id: "task:a", deadline: .day(GoogleDay("2026-10-13")!))],
                                                       now: now, calendar: calendar)
        #expect(triggers.count == 1)
        #expect(triggers[0].fireAt == calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 23)))
        #expect(triggers[0].until == calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 23, minute: 2)))
        // Past or far-off deadlines don't peek.
        let past = NotchDeadlineCountdown.triggers([.init(id: "x", deadline: .instant(now.addingTimeInterval(-60)))],
                                                   now: now, calendar: calendar)
        let far = NotchDeadlineCountdown.triggers([.init(id: "y", deadline: .instant(now.addingTimeInterval(4 * 86400)))],
                                                  now: now, calendar: calendar)
        #expect(past.isEmpty && far.isEmpty)
    }

    @Test func connectivityIgnoresTheFirstReadingAndWake() {
        var tracker = NotchConnectivityTracker()
        let r12 = tracker.settled(online: true, at: t0)
        #expect(r12 == nil)
        let r13 = tracker.settled(online: true, at: t0.addingTimeInterval(5))
        #expect(r13 == nil)
        let r14 = tracker.settled(online: false, at: t0.addingTimeInterval(10))
        #expect(r14 == .offline)
        let r15 = tracker.settled(online: true, at: t0.addingTimeInterval(20))
        #expect(r15 == .online)
        tracker.rebase(at: t0.addingTimeInterval(100))
        let r16 = tracker.settled(online: false, at: t0.addingTimeInterval(102))
        #expect(r16 == nil)
        let r17 = tracker.settled(online: true, at: t0.addingTimeInterval(105))
        #expect(r17 == nil)
        let r18 = tracker.settled(online: false, at: t0.addingTimeInterval(120))
        #expect(r18 == .offline)
    }

    @Test func audioRoutesNameTheirKindAndOnlyRealChangesCount() {
        let speakers = NotchAudioRoute(deviceID: "73", name: "MacBook Pro Speakers", transport: .builtIn)
        let jack = NotchAudioRoute(deviceID: "73", name: "External Headphones", transport: .builtIn, headphoneJack: true)
        let pods = NotchAudioRoute(deviceID: "91", name: "Synthetic AirPods Pro", transport: .bluetooth)
        let tv = NotchAudioRoute(deviceID: "12", name: "Display", transport: .hdmi)
        let loopback = NotchAudioRoute(deviceID: "5", name: "Loopback", transport: .virtual)
        #expect(speakers.symbol == "laptopcomputer" && speakers.category == "Speakers")
        #expect(jack.symbol == "headphones" && jack.category == "Headphones")
        #expect(pods.symbol == "airpodspro" && pods.category == "Headphones")
        #expect(tv.symbol == "tv")
        #expect(!speakers.isNotableChange(from: nil))
        #expect(!speakers.isNotableChange(from: speakers))
        #expect(jack.isNotableChange(from: speakers))
        #expect(pods.isNotableChange(from: speakers))
        #expect(!loopback.isNotableChange(from: speakers))
    }

    @Test func welcomeBackGreetsAfterAMinuteAndPrefersASoonMeeting() {
        #expect(!NotchWelcomeBack.greets(awaySince: nil, now: t0))
        #expect(!NotchWelcomeBack.greets(awaySince: t0.addingTimeInterval(-30), now: t0))
        #expect(NotchWelcomeBack.greets(awaySince: t0.addingTimeInterval(-60), now: t0))
        let meetings = [(id: "later", title: "Later", start: t0.addingTimeInterval(4 * 3600)),
                        (id: "soon", title: "Soon", start: t0.addingTimeInterval(1200))]
        #expect(NotchWelcomeBack.pick(meetings: meetings, topTask: (id: "t", title: "Task"), now: t0)
                == .meeting(id: "soon", title: "Soon", start: t0.addingTimeInterval(1200)))
        #expect(NotchWelcomeBack.pick(meetings: [meetings[0]], topTask: (id: "t", title: "Task"), now: t0)
                == .task(id: "t", title: "Task"))
        #expect(NotchWelcomeBack.pick(meetings: [], topTask: nil, now: t0) == nil)
        #expect(NotchWelcomeBack.meetingLabel(start: t0.addingTimeInterval(1200), now: t0, calendar: calendar) == "in 20 min")
        #expect(NotchWelcomeBack.meetingLabel(start: t0, now: t0, calendar: calendar) == "Now")
    }
}
