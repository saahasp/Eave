import Foundation
import EaveDomain
import Testing

// Eave 2.5 Liquid Glass and polish: reveal motion, notch display-clock visibility and calendar drag snapping.

@Test func notchRevealOpensOnASpringThatEndsExactlyAndNeverOvershoots() {
    let duration = NotchMotion.duration(from: 0, opening: true)
    #expect(duration == NotchMotion.openDuration)
    var previous: CGFloat = 0
    for step in 0...40 {
        let value = NotchMotion.progress(elapsed: duration * Double(step) / 40, duration: duration, opening: true)
        #expect(value >= previous)
        #expect(value <= 1)
        previous = value
    }
    #expect(NotchMotion.progress(elapsed: 0, duration: duration, opening: true) == 0)
    #expect(NotchMotion.progress(elapsed: duration, duration: duration, opening: true) == 1)
    // The spring front-loads the motion: most of the panel is revealed in the first third.
    #expect(NotchMotion.progress(elapsed: duration / 3, duration: duration, opening: true) > 0.6)
}

@Test func notchRevealClosesWithAnEaseAndScalesWithRemainingDistance() {
    let full = NotchMotion.duration(from: 1, opening: false)
    #expect(full == NotchMotion.closeDuration)
    #expect(NotchMotion.duration(from: 0.5, opening: true) == NotchMotion.openDuration / 2)
    #expect(NotchMotion.duration(from: 0.99, opening: true) == 0.08)
    #expect(NotchMotion.progress(elapsed: full / 2, duration: full, opening: false) == 0.5)
    #expect(NotchMotion.progress(elapsed: 5, duration: full, opening: false) == 1)
    #expect(NotchMotion.progress(elapsed: 0.1, duration: 0, opening: false) == 1)
}

@Test func notchNeedsTheDisplayClockOnlyWhenAVisibleSurfaceShowsSeconds() {
    #expect(TimerReadout.notchNeedsLiveTime(readoutVisible: true, expandedVisible: false, expandedModuleIsFocus: false))
    #expect(TimerReadout.notchNeedsLiveTime(readoutVisible: false, expandedVisible: true, expandedModuleIsFocus: true))
    // An open Tasks or Calendar module, or an idle tab, shows no seconds.
    #expect(!TimerReadout.notchNeedsLiveTime(readoutVisible: false, expandedVisible: true, expandedModuleIsFocus: false))
    #expect(!TimerReadout.notchNeedsLiveTime(readoutVisible: false, expandedVisible: false, expandedModuleIsFocus: true))
}

@Test func calendarDragSnapsToFifteenMinutesAndWholeDays() {
    let hour: CGFloat = 52
    #expect(CalendarDragSnap.seconds(translation: 0, hourHeight: hour) == 0)
    #expect(CalendarDragSnap.seconds(translation: 6, hourHeight: hour) == 0)
    #expect(CalendarDragSnap.seconds(translation: 7, hourHeight: hour) == 900)
    #expect(CalendarDragSnap.seconds(translation: 52, hourHeight: hour) == 3600)
    #expect(CalendarDragSnap.seconds(translation: -20, hourHeight: hour) == -1800)
    #expect(CalendarDragSnap.seconds(translation: 20, hourHeight: 0) == 0)
    #expect(CalendarDragSnap.days(translation: 140, dayWidth: 100) == 1)
    #expect(CalendarDragSnap.days(translation: -260, dayWidth: 100) == -3)
    #expect(CalendarDragSnap.days(translation: 40, dayWidth: 0) == 40)
    let start = Date(timeIntervalSince1970: 0)
    let end = start.addingTimeInterval(3600)
    #expect(CalendarDragSnap.resizedEnd(start: start, end: end, shift: 900) == end.addingTimeInterval(900))
    #expect(CalendarDragSnap.resizedEnd(start: start, end: end, shift: -7200) == start.addingTimeInterval(900))
}
