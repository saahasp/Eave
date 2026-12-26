import Foundation
import EaveDomain
import Testing

// The daily brief (ADR 0016). Synthetic data only.
struct DailyBriefTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private var calendar: Calendar { Self.calendar }

    /// Wednesday, January 20, 2027.
    private func local(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    private func facts(now: Date? = nil, free: Int? = nil, planned: [DateInterval] = [],
                       next: (title: String, start: Date)? = nil, focused: TimeInterval = 0, goal: Int? = nil,
                       items: [DailyBrief.Source] = [], shortfall: WorkloadOutlook.Shortfall? = nil,
                       tracksWork: Bool = true) -> DailyBrief.Facts {
        .init(now: now ?? local(20, 10), calendar: calendar, freeMinutes: free, planned: planned, next: next,
              focusedSeconds: focused, goalMinutes: goal, items: items, shortfall: shortfall, tracksWork: tracksWork)
    }

    private var lab: DailyBrief.Source {
        .init(title: "Hash Table Lab", course: "CS 210", deadline: .instant(local(21, 23, 59)), focusLogged: false,
              plannedMinutes: 120)
    }

    // MARK: Template

    @Test func emptyDayWithoutSourcesHasNoBrief() {
        #expect(DailyBrief.template(facts(tracksWork: false)) == nil)
        #expect(DailyBrief.writerPrompt(facts(tracksWork: false)) == nil)
    }

    @Test func emptyDayWithSourcesSaysNothingIsDue() {
        #expect(DailyBrief.template(facts()) == "Nothing in Tasks or Canvas is due soon.")
        #expect(plain(DailyBrief.template(facts(free: 240))) == "About 4 h free for study today. Nothing in Tasks or Canvas is due soon.")
    }

    @Test func typicalDayLeadsWithFreeTimeAndTheTopItem() {
        let brief = facts(free: 200, items: [lab])
        #expect(brief.freeMinutes == 195)
        #expect(plain(DailyBrief.template(brief))
                == "About 3.5 h free for study today. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it.")
    }

    @Test func planClauseIsNotRepeatedWhenTheWholePlanIsForTheTopItem() {
        let block = DateInterval(start: local(20, 13), duration: 7200)
        let brief = facts(free: 120, planned: [block], items: [lab])
        #expect(plain(DailyBrief.template(brief))
                == "1 study session planned (2 h), and about 2 h still free. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet.")
    }

    @Test func withoutCalendarCoverageFreeTimeIsNeverClaimed() {
        let brief = facts(free: nil, next: ("Lecture", local(20, 15)), items: [lab])
        #expect(brief.freeMinutes == nil)
        let text = plain(DailyBrief.template(brief))
        #expect(text == "Next up: Lecture at 3:00 PM. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it.")
        #expect(!brief.prompt.contains("Free study time"))
        // No calendar and no work: nothing to say.
        #expect(DailyBrief.template(facts(free: nil, tracksWork: false)) == nil)
    }

    @Test func overloadedWeekLeadsWithTheWorkloadLine() {
        let shortfall = WorkloadOutlook.Shortfall(day: GoogleDay("2027-01-22")!, offset: 2, workMinutes: 540, freeMinutes: 300)
        let brief = facts(free: 90, items: [lab], shortfall: shortfall)
        #expect(plain(DailyBrief.template(brief))
                == "Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it. About 9 h of work due by Fri, 5 h free — start today.")
    }

    @Test func reachedGoalReplacesTheTimeSentence() {
        let report = DailyBrief.Source(title: "Lab report", course: "CHEM-105", deadline: .instant(local(22, 17)),
                                       focusLogged: true)
        let brief = facts(free: 0, focused: 130 * 60, goal: 120, items: [report])
        #expect(brief.goalReached)
        #expect(plain(DailyBrief.template(brief)) == "You’ve reached today’s 2 h focus goal. Lab report is due Friday at 5:00 PM.")
        #expect(brief.prompt.contains("Focus today: 2 h 10 min of a 2 h goal (goal reached)"))
    }

    @Test func goalProgressIsLowestPriority() {
        let brief = facts(free: 60, focused: 40 * 60, goal: 120)
        #expect(DailyBrief.template(brief) == "About 1 h free for study today. Nothing in Tasks or Canvas is due soon.")
        let quiet = facts(free: nil, focused: 40 * 60, goal: 120, tracksWork: false)
        #expect(DailyBrief.template(quiet) == "40 min of your 2 h focus goal done.")
        let noGoal = facts(free: nil, focused: 25 * 60, tracksWork: false)
        #expect(DailyBrief.template(noGoal) == "25 min focused so far today.")
        // No focus and a goal isn't a nag.
        #expect(DailyBrief.template(facts(free: nil, goal: 120, tracksWork: false)) == nil)
    }

    @Test func plannedSessionsAndFreeTimeVariants() {
        let now = local(20, 10)
        let planned = [DateInterval(start: local(20, 13), duration: 3600), DateInterval(start: local(20, 15), duration: 1800),
                       DateInterval(start: local(20, 8), duration: 1800)] // the last one has ended
        let both = facts(now: now, free: 130, planned: planned)
        #expect(both.plannedSessions == 2)
        #expect(both.plannedMinutes == 90)
        #expect(DailyBrief.timeSentence(both) == "2 study sessions planned (1 h 30 min), and about 2 h still free.")
        let full = facts(now: now, free: 0, planned: Array(planned.prefix(1)))
        #expect(DailyBrief.timeSentence(full) == "1 study session planned (1 h), with no other free study time today.")
        let none = facts(now: now, free: 0, next: ("Seminar", local(20, 16, 30)))
        #expect(plain(DailyBrief.timeSentence(none)) == "No free study time left today. Next up: Seminar at 4:30 PM.")
        let unknown = facts(now: now, free: nil, planned: Array(planned.prefix(1)))
        #expect(DailyBrief.timeSentence(unknown) == "1 study session planned (1 h).")
    }

    @Test func overdueItemsSayOverdue() {
        let late = DailyBrief.Source(title: "Quiz 3", deadline: .instant(local(20, 9)), focusLogged: false)
        let brief = facts(items: [late])
        #expect(brief.items[0].overdue)
        #expect(brief.items[0].noFocusYet)
        #expect(DailyBrief.itemSentence(brief) == "Quiz 3 is overdue with no focus yet.")
    }

    // MARK: Facts

    @Test func factsAreSanitizedAndCoarse() {
        let now = local(20, 10)
        let sources: [DailyBrief.Source] = [
            .init(title: "Read https://example.edu/notes and email ta@example.edu", course: "  ", deadline: .day(GoogleDay("2027-01-20")!),
                  focusLogged: nil),
            .init(title: "Project", course: "CS 101", deadline: .day(GoogleDay("2027-01-26")!), focusLogged: false),
            .init(title: "Essay", deadline: .day(GoogleDay("2027-02-10")!), focusLogged: false),
            .init(title: "Fourth item", deadline: .day(GoogleDay("2027-02-11")!), focusLogged: false),
        ]
        let brief = facts(now: now, items: sources)
        #expect(brief.items.count == DailyBrief.maximumItems)
        #expect(brief.items[0].title == "Read and email")
        #expect(brief.items[0].course == nil)
        #expect(brief.items[0].due == "today")
        #expect(!brief.items[0].noFocusYet) // unknown focus never says "no focus yet"
        #expect(brief.items[1].due == "Tuesday")
        #expect(!brief.items[1].noFocusYet) // beyond 72 hours
        #expect(brief.items[2].due == "Feb 10")
        #expect(!brief.prompt.contains("example"))
        #expect(!brief.prompt.contains("@"))
        #expect(!brief.prompt.contains("Fourth"))
    }

    @Test func factsDoNotChangeMinuteToMinute() {
        let item = DailyBrief.Source(title: "Lab", deadline: .instant(local(20, 23, 59)), focusLogged: false)
        let next = (title: "Lecture", start: local(20, 15))
        let early = facts(now: local(20, 10, 1), free: 209, next: next, items: [item])
        let later = facts(now: local(20, 10, 4), free: 206, next: next, items: [item])
        #expect(early == later)
        #expect(early.hashValue == later.hashValue)
        // An event tomorrow isn't "next today", and the day is part of the facts.
        #expect(facts(next: ("Tomorrow's lecture", local(21, 9))).next == nil)
        #expect(facts(now: local(21, 10)).day != facts(now: local(20, 10)).day)
    }

    @Test func promptListsOnlyKnownFacts() {
        let brief = facts(free: 200, next: ("Lecture", local(20, 15)), focused: 40 * 60, goal: 120, items: [lab])
        let prompt = plain(brief.prompt)!
        #expect(prompt == """
            Free study time left today: about 3.5 h
            Next event today: Lecture at 3:00 PM
            Focus today: 40 min of a 2 h goal
            Most urgent work, most urgent first:
            - Hash Table Lab (CS 210), due tomorrow at 11:59 PM, no focus yet, 2 h planned today
            """)
        #expect(plain(DailyBrief.writerPrompt(brief))!.hasSuffix(
            "Draft: About 3.5 h free for study today. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it."))
    }

    // MARK: Validation

    @Test func validationAcceptsCalmFactualText() {
        let brief = facts(free: 200, items: [lab])
        #expect(DailyBrief.validated("  \"You have about 3.5 h free today.\nHash Table Lab is due tomorrow at 11:59 PM.\"  ", facts: brief)
                == "You have about 3.5 h free today. Hash Table Lab is due tomorrow at 11:59 PM.")
        #expect(DailyBrief.validated("Hash Table Lab for CS 210 is due tomorrow, with nothing started yet.", facts: brief) != nil)
    }

    @Test func validationRejectsUnsafeOrInventedText() {
        let brief = facts(free: 200, items: [lab])
        #expect(DailyBrief.validated("   ", facts: brief) == nil)
        #expect(DailyBrief.validated(String(repeating: "Calm. ", count: 60), facts: brief) == nil)
        #expect(DailyBrief.validated("See https://canvas.example.edu for Hash Table Lab.", facts: brief) == nil)
        #expect(DailyBrief.validated("Open canvas.example.org to start Hash Table Lab.", facts: brief) == nil)
        #expect(DailyBrief.validated("Email ta@example.edu about Hash Table Lab.", facts: brief) == nil)
        #expect(DailyBrief.validated("I'm sorry, I can't help with that.", facts: brief) == nil)
        #expect(DailyBrief.validated("**Hash Table Lab** is due tomorrow.", facts: brief) == nil)
        #expect(DailyBrief.validated("- Hash Table Lab is due tomorrow.", facts: brief) == nil)
        // A number that isn't in the facts is a hallucination.
        #expect(DailyBrief.validated("You have 4 h free and 3 tasks due.", facts: brief) == nil)
        #expect(DailyBrief.validated("Hash Table Lab is due at 9:00 AM.", facts: brief) == nil)
    }

    @Test func validationAllowsMarkupCharactersFromTitles() {
        let item = DailyBrief.Source(title: "lab_2 [draft]", deadline: .day(GoogleDay("2027-01-21")!), focusLogged: true)
        let brief = facts(items: [item])
        #expect(DailyBrief.validated("lab_2 [draft] is due tomorrow.", facts: brief) == "lab_2 [draft] is due tomorrow.")
    }

    // MARK: Writer

    private struct FixedWriter: BriefWriter {
        let text: String
        func write(_ facts: DailyBrief.Facts) async throws -> String { text }
    }

    private struct FailingWriter: BriefWriter {
        struct Failure: Error {}
        func write(_ facts: DailyBrief.Facts) async throws -> String { throw Failure() }
    }

    private struct SlowWriter: BriefWriter {
        func write(_ facts: DailyBrief.Facts) async throws -> String {
            try await Task.sleep(for: .seconds(30))
            return "Hash Table Lab is due tomorrow."
        }
    }

    @Test func enhanceUsesValidWriterText() async {
        let brief = facts(free: 200, items: [lab])
        let text = await DailyBrief.enhance(brief, with: FixedWriter(text: "You have about 3.5 h free, and Hash Table Lab is due tomorrow."))
        #expect(text == "You have about 3.5 h free, and Hash Table Lab is due tomorrow.")
    }

    @Test func enhanceFallsBackSilently() async {
        let brief = facts(free: 200, items: [lab])
        #expect(await DailyBrief.enhance(brief, with: FailingWriter()) == nil)
        #expect(await DailyBrief.enhance(brief, with: FixedWriter(text: "You have 7 h free.")) == nil)
        let start = ContinuousClock.now
        #expect(await DailyBrief.enhance(brief, with: SlowWriter(), timeout: .milliseconds(50)) == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func attemptTellsATimeoutFromARejection() async {
        let brief = facts(free: 200, items: [lab])
        #expect(await DailyBrief.attempt(brief, with: SlowWriter(), timeout: .milliseconds(50)) == .timedOut)
        #expect(await DailyBrief.attempt(brief, with: FailingWriter()) == .rejected)
        #expect(await DailyBrief.attempt(brief, with: FixedWriter(text: "https://example.com")) == .rejected)
        #expect(await DailyBrief.attempt(brief, with: FixedWriter(text: "Hash Table Lab is due tomorrow."))
                == .written("Hash Table Lab is due tomorrow."))
    }

    // MARK: Cache

    @Test func cacheKeepsOneDayAndABoundedNumberOfFacts() {
        var cache = DailyBrief.Cache()
        let today = facts(free: 60)
        cache.store(.written("One hour free."), for: today)
        #expect(cache.text(for: today) == "One hour free.")
        #expect(cache.text(for: facts(free: 120)) == nil)
        cache.store(.template, for: facts(free: 120))
        #expect(cache.entry(for: facts(free: 120)) == .template)
        #expect(cache.text(for: facts(free: 120)) == nil)
        // A new day drops yesterday's entries.
        let tomorrow = facts(now: local(21, 10), free: 60)
        cache.store(.written("Tomorrow."), for: tomorrow)
        #expect(cache.entry(for: today) == nil)
        #expect(cache.count == 1)
        for minutes in stride(from: 0, to: 15 * 30, by: 15) {
            cache.store(.template, for: facts(now: local(21, 10), free: minutes))
        }
        #expect(cache.count == DailyBrief.Cache.capacity)
        #expect(cache.entry(for: tomorrow) == nil)
    }

    @Test func durations() {
        #expect(DailyBrief.duration(0) == "0 min")
        #expect(DailyBrief.duration(45) == "45 min")
        #expect(DailyBrief.duration(120) == "2 h")
        #expect(DailyBrief.duration(200) == "3 h 20 min")
    }
}
