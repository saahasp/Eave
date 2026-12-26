import Foundation
import EaveDomain
import Testing

/// ADR 0013 wording for App Intents, with synthetic titles only.
struct IntentSpeechTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test(arguments: [
        (0.0, "1 minute"), (30, "1 minute"), (60, "1 minute"), (61, "2 minutes"), (59 * 60, "59 minutes"),
        (3_600, "1 hour"), (3_660, "1 hour 1 minute"), (2 * 3_600 + 15 * 60, "2 hours 15 minutes"),
        (24 * 3_600, "1 day"), (25 * 3_600, "1 day 1 hour"), (2 * 86_400 + 5 * 3_600, "2 days 5 hours"),
        (3 * 86_400 + 13 * 3_600, "4 days"), (-50, "1 minute"),
    ] as [(TimeInterval, String)])
    func spokenDurations(interval: TimeInterval, expected: String) {
        #expect(IntentSpeech.spokenDuration(interval) == expected)
    }

    @Test func timedDeadlinesUseDuration() {
        let now = local(3, 2, 9)
        #expect(IntentSpeech.relativeDue(.instant(local(3, 2, 11, 30)), now: now, calendar: calendar)
            == "due in 2 hours 30 minutes")
        #expect(IntentSpeech.relativeDue(.instant(local(3, 2, 8, 15)), now: now, calendar: calendar)
            == "overdue by 45 minutes")
    }

    @Test func dateOnlyDeadlinesUseCivilDays() {
        let now = local(3, 2, 23, 30)
        let cases: [(String, String)] = [
            ("2027-03-02", "due today"), ("2027-03-03", "due tomorrow"), ("2027-03-06", "due in 4 days"),
            ("2027-03-01", "overdue since yesterday"), ("2027-02-27", "overdue by 3 days"),
        ]
        for (day, expected) in cases {
            #expect(IntentSpeech.relativeDue(.day(GoogleDay(day)!), now: now, calendar: calendar) == expected)
        }
    }

    @Test func dateOnlyDeadlinesCrossDaylightSavingTime() {
        // US daylight saving time starts on 14 March 2027; the 23-hour day still counts as one.
        let now = local(3, 13, 12)
        #expect(IntentSpeech.relativeDue(.day(GoogleDay("2027-03-15")!), now: now, calendar: calendar) == "due in 2 days")
    }

    @Test func nextDeadlineNamesTitleSourceAndTiming() {
        let now = local(3, 2, 9)
        let canvas = UpNext.Candidate(id: "canvas:synthetic-1", source: .canvas, title: "Synthetic Essay",
                                      deadline: .instant(local(3, 2, 12)), group: .today)
        #expect(IntentSpeech.nextDeadline(canvas, now: now, calendar: calendar)
            == "Synthetic Essay, from Canvas, is due in 3 hours.")
        let task = UpNext.Candidate(id: "task:a/b", source: .googleTask, title: "  ", deadline: .day(GoogleDay("2027-03-03")!),
                                    group: .tomorrow)
        #expect(IntentSpeech.nextDeadline(task, now: now, calendar: calendar)
            == "An untitled item, from Google Tasks, is due tomorrow.")
        #expect(IntentSpeech.nextDeadline(nil, now: now, calendar: calendar)
            == "You have no open deadlines in Google Tasks or Canvas.")
    }

    @Test func focusTodaySummaries() {
        #expect(IntentSpeech.focusToday(nil, sessionInProgress: false) == "You haven’t logged any focus time today.")
        #expect(IntentSpeech.focusToday(FocusDaySummary(focusedSeconds: 59, intervals: 1), sessionInProgress: false)
            == "You haven’t logged any focus time today.")
        #expect(IntentSpeech.focusToday(FocusDaySummary(focusedSeconds: 25 * 60 + 40, intervals: 1), sessionInProgress: false)
            == "You’ve focused for 25 minutes today across 1 session.")
        #expect(IntentSpeech.focusToday(FocusDaySummary(focusedSeconds: 96 * 60, intervals: 4), sessionInProgress: true)
            == "You’ve focused for 1 hour 36 minutes today across 4 sessions. Your current session counts once it ends.")
    }

    @Test func timerConfirmations() {
        #expect(IntentSpeech.started(.focus, seconds: 25 * 60) == "Focus started for 25 minutes.")
        #expect(IntentSpeech.started(.pomodoro, seconds: 50 * 60) == "Pomodoro started with 50 minutes of focus.")
        #expect(IntentSpeech.paused(remaining: 12 * 60 + 5) == "Timer paused with 13 minutes left.")
        #expect(IntentSpeech.resumed(remaining: 90) == "Timer resumed with 2 minutes left.")
        #expect(IntentSpeech.extended(minutes: 5, remaining: 17 * 60) == "Added 5 minutes. 17 minutes left.")
    }
}
