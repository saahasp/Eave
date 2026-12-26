import AppKit
import EaveDomain

// Developer render gallery only (`--render-gallery`). Synthetic data for a believable student week: generic course
// codes, made-up assignments, lectures and tasks. Nothing here is real account data.

/// Every date is relative to `now`, so a render is deterministic when the gallery script pins the clock to a fixed
/// Tuesday morning, and still believable when it can't.
@MainActor
struct GalleryFixtures {
    let now: Date
    let calendar: Calendar
    let googleConnection = UUID(uuidString: "6A11E2A0-0000-4000-8000-000000000001")!
    let canvasConnection = UUID(uuidString: "6A11E2A0-0000-4000-8000-000000000002")!

    static let inboxID = "gallery-list-inbox"
    static let courseworkID = "gallery-list-coursework"

    init(now: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        self.now = now
        self.calendar = calendar
    }

    private var today: Date { calendar.startOfDay(for: now) }

    /// Monday of the current week.
    private var monday: Date {
        let weekday = calendar.component(.weekday, from: today) // 1 = Sunday
        return calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: today) ?? today
    }

    private func day(_ offset: Int, from base: Date? = nil) -> Date {
        calendar.date(byAdding: .day, value: offset, to: base ?? today) ?? today
    }

    /// A time on the weekday `weekday` of this week, 0 = Monday.
    private func week(_ weekday: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        at(day(weekday, from: monday), hour, minute)
    }

    private func at(_ day: Date, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private func civil(_ date: Date) -> GoogleDay { GoogleDay(date, in: calendar.timeZone) }

    // MARK: Google

    var googleSnapshots: [GoogleSource: GoogleSnapshot] {
        [.tasks: tasksSnapshot, .calendar: calendarSnapshot]
    }

    private var tasksSnapshot: GoogleSnapshot {
        var snapshot = GoogleSnapshot(syncedAt: now.addingTimeInterval(-240))
        snapshot.lastFullTaskSync = now.addingTimeInterval(-240)
        snapshot.taskLists = [
            .init(id: Self.inboxID, title: "My Tasks", items: [
                task("inbox-1", "Email TA about the Hash Table Lab late-day policy", due: today, position: 1),
                task("inbox-2", "Return library books", due: day(-1), position: 2),
                task("inbox-3", "Register for spring classes", due: week(4, 12), position: 3,
                     notes: "Check the CS 250 and MATH 230 sections first."),
                task("inbox-4", "Buy groceries", due: nil, position: 4),
                task("inbox-5", "Call home", due: nil, position: 5),
                task("inbox-6", "Submit housing preference form", due: day(-2), position: 6, completed: true),
            ]),
            .init(id: Self.courseworkID, title: "Coursework", items: [
                task("course-1", "Review MATH 220 eigenvalue notes", due: day(1), position: 1),
                task("course-2", "Read chapter 4", due: week(3, 12), position: 2),
                task("course-3", "Update résumé for the career fair", due: day(1), position: 3),
                task("course-4", "Outline WRIT 101 essay argument", due: nil, position: 4),
            ]),
        ]
        return snapshot
    }

    private func task(_ id: String, _ title: String, due: Date?, position: Int, notes: String? = nil,
                      completed: Bool = false) -> GoogleSnapshot.TaskItem {
        .init(id: "gallery-task-\(id)", title: title, completed: completed, due: due.map(civil), tag: "\"gallery\"",
              notes: notes, position: String(format: "%020d", position), assigned: false,
              completedAt: completed ? now.addingTimeInterval(-86_400) : nil)
    }

    private var calendarSnapshot: GoogleSnapshot {
        var snapshot = GoogleSnapshot(syncedAt: now.addingTimeInterval(-180))
        snapshot.agendaDay = civil(now)
        snapshot.agendaTimeZone = calendar.timeZone.identifier
        var classes: [GoogleSnapshot.Event] = []
        for weekday in [0, 2, 4] {
            classes.append(event("220-lec-\(weekday)", "MATH 220 Lecture", week(weekday, 9), week(weekday, 9, 50),
                                 location: "Science Hall 210", recurring: "220-lec"))
        }
        for weekday in [1, 3] {
            classes.append(event("210-lec-\(weekday)", "CS 210 Lecture", week(weekday, 11), week(weekday, 12, 20),
                                 location: "Engineering 101", recurring: "210-lec"))
            classes.append(event("101-\(weekday)", "WRIT 101 Seminar", week(weekday, 15, 30),
                                 week(weekday, 16, 50), location: "Humanities 120", recurring: "101"))
        }
        classes.append(event("210-rec", "CS 210 Recitation", week(0, 13), week(0, 13, 50), location: "Room 305"))
        classes.append(event("220-rec", "MATH 220 Recitation", week(3, 10), week(3, 10, 50), location: "Room 140"))
        classes.append(event("210-oh", "CS 210 Office Hours", week(4, 16), week(4, 17, 30), location: "Library, 3rd floor"))
        let personal: [GoogleSnapshot.Event] = [
            event("lunch", "Lunch with study group", week(1, 12, 30), week(1, 13, 15), location: "Student Center Café"),
            event("club", "Robotics club meeting", week(2, 18, 30), week(2, 19, 30)),
            event("gym", "Gym", week(0, 7, 30), week(0, 8, 30)),
            event("gym-2", "Gym", week(3, 7, 30), week(3, 8, 30)),
            .init(id: "gallery-event-fair", title: "Career Fair",
                  timing: .allDay(start: civil(week(3, 12)), exclusiveEnd: civil(week(4, 12))), recurringID: nil,
                  tag: "\"gallery\"", editable: false),
            event("movie", "Movie night", week(5, 20), week(5, 22, 30)),
        ]
        snapshot.calendars = [
            .init(id: "gallery-calendar-classes", title: "Classes", accessRole: "owner",
                  timeZone: calendar.timeZone.identifier, cursor: "gallery", events: classes, color: "#4f7cf7", primary: true),
            .init(id: "gallery-calendar-personal", title: "Personal", accessRole: "owner",
                  timeZone: calendar.timeZone.identifier, cursor: "gallery", events: personal, color: "#2fb36d"),
        ]
        return snapshot
    }

    private func event(_ id: String, _ title: String, _ start: Date, _ end: Date, location: String? = nil,
                       recurring: String? = nil) -> GoogleSnapshot.Event {
        .init(id: "gallery-event-\(id)", title: title,
              timing: .timed(start: start, end: end, timeZone: calendar.timeZone.identifier),
              recurringID: recurring.map { "gallery-series-\($0)" }, tag: "\"gallery\"", editable: false,
              location: location)
    }

    // MARK: Canvas

    private struct Course {
        let code: String
        let id: String
        let name: String
    }

    private static let systems = Course(code: "CS 210", id: "41210", name: "Computer Systems")
    private static let linearAlgebra = Course(code: "MATH 220", id: "42220", name: "Linear Algebra")
    private static let writing = Course(code: "WRIT 101", id: "43101", name: "Academic Writing")
    private static let discrete = Course(code: "CS 150", id: "44150", name: "Discrete Mathematics")

    var canvasSnapshot: CanvasSnapshot {
        CanvasSnapshot(host: "canvas.example.edu", items: [
            assignment("hashlab", "Hash Table Lab", Self.systems, due: week(3, 23, 59)),
            assignment("ps7", "Problem Set 7", Self.linearAlgebra, due: week(2, 23, 59)),
            assignment("response5", "Reading Response 5", Self.writing, due: at(today, 23, 59)),
            assignment("essay2", "Essay 2 Draft", Self.writing, due: week(4, 17)),
            assignment("hw6", "Homework 6: Induction", Self.discrete, due: week(4, 23, 59)),
            assignment("quiz4", "Quiz 4", Self.linearAlgebra, due: week(7, 9)),
            assignment("ps6", "Problem Set 6", Self.linearAlgebra, due: at(day(-1), 23, 59)),
        ], fetchedAt: now.addingTimeInterval(-600))
    }

    private func assignment(_ id: String, _ title: String, _ course: Course, due: Date) -> CanvasItem {
        let uid = "gallery-assignment-\(id)"
        return CanvasItem(uid: uid, kind: .assignment, title: "\(title) [\(course.code)]", displayTitle: title,
                          courseCode: course.code, deadline: .instant(due),
                          link: URL(string: "https://canvas.example.edu/calendar#\(uid)"), courseID: course.id,
                          directLink: URL(string: "https://canvas.example.edu/courses/\(course.id)/assignments/\(id)"))
    }

    private func canvasLink(_ id: String, _ course: Course) -> CanvasFocusLink {
        CanvasFocusLink(connection: canvasConnection, uid: "gallery-assignment-\(id)", courseCode: course.code,
                        courseID: course.id)
    }

    // MARK: Local state

    var snapshot: ProductivitySnapshot {
        var settings = FocusSettings()
        settings.showMenuBarTime = true
        var snapshot = ProductivitySnapshot(settings: settings, countdowns: [
            Countdown(id: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000C1")!, title: "CS 210 Exam 1",
                      target: week(8, 19), kind: .exam, timeZoneID: calendar.timeZone.identifier),
            Countdown(id: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000C2")!, title: "Career Fair",
                      target: week(3, 10), kind: .interview, timeZoneID: calendar.timeZone.identifier),
            Countdown(id: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000C3")!, title: "Spring registration opens",
                      target: week(14, 8), kind: .deadline, timeZoneID: calendar.timeZone.identifier),
            Countdown(id: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000C4")!, title: "Winter break",
                      target: day(48), kind: .personal, isAllDay: true, timeZoneID: calendar.timeZone.identifier),
        ])
        var canvas = CanvasPreferences()
        _ = canvas.establishBaseline(for: canvasConnection, at: day(-30))
        for course in [Self.systems, Self.linearAlgebra, Self.writing, Self.discrete] {
            canvas.setCourseName(course.name, for: course.code, courseID: course.id)
        }
        snapshot.canvas = canvas
        var plan = DailyPlan()
        let reference = DailyPlan.TaskReference(connection: canvasConnection, canvasUID: "gallery-assignment-hashlab",
                                                courseID: Self.systems.id)
        _ = plan.schedule(.init(id: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000B1")!, task: reference,
                                interval: .init(start: at(today, 19), end: at(today, 20))),
                          within: .init(start: at(today, 8), end: at(today, 22)), busy: [])
        snapshot.dailyPlans = [civil(now).rawValue: plan]
        return snapshot
    }

    /// A focus session on Hash Table Lab that started 12 minutes ago, for the running variants.
    func startRunningFocus(_ state: inout ProductivitySnapshot, _ sample: TimerSample) {
        let began = TimerSample(wallTime: sample.wallTime.addingTimeInterval(-12 * 60),
                                elapsedTime: sample.elapsedTime - 12 * 60, bootID: sample.bootID)
        state.timer.selectMode(.focus, settings: state.settings)
        state.timer.start(settings: state.settings, at: began, objective: "Hash Table Lab",
                          linkedCanvas: canvasLink("hashlab", Self.systems), customSeconds: 50 * 60)
    }

    /// Two weeks of focus history, heavier this week, so Insights has a comparison and a streak.
    var history: [FocusHistoryEntry] {
        struct Session {
            let day: Int
            let hour: Int
            let minute: Int
            let minutes: Int
            let subject: Subject
        }
        enum Subject {
            case canvas(String, Course, String)
            case task(String, String, String)
            case none(String?)
        }
        let lab = Subject.canvas("hashlab", Self.systems, "Hash Table Lab")
        let ps7 = Subject.canvas("ps7", Self.linearAlgebra, "Problem Set 7")
        let ps6 = Subject.canvas("ps6", Self.linearAlgebra, "Problem Set 6")
        let essay = Subject.canvas("essay2", Self.writing, "Essay 2 Draft")
        let hw6 = Subject.canvas("hw6", Self.discrete, "Homework 6: Induction")
        let reading = Subject.task(Self.courseworkID, "course-2", "Read chapter 4")
        let notes = Subject.task(Self.courseworkID, "course-1", "Review MATH 220 eigenvalue notes")
        let sessions: [Session] = [
            // Last week
            .init(day: -13, hour: 14, minute: 0, minutes: 50, subject: ps6),
            .init(day: -12, hour: 10, minute: 0, minutes: 25, subject: .none("Flashcards")),
            .init(day: -11, hour: 19, minute: 0, minutes: 50, subject: ps6),
            .init(day: -10, hour: 15, minute: 0, minutes: 45, subject: hw6),
            .init(day: -9, hour: 13, minute: 30, minutes: 25, subject: essay),
            .init(day: -8, hour: 11, minute: 0, minutes: 50, subject: lab),
            .init(day: -7, hour: 16, minute: 0, minutes: 25, subject: reading),
            // This week so far
            .init(day: -6, hour: 14, minute: 0, minutes: 50, subject: lab),
            .init(day: -6, hour: 15, minute: 0, minutes: 25, subject: notes),
            .init(day: -5, hour: 10, minute: 30, minutes: 50, subject: ps6),
            .init(day: -5, hour: 20, minute: 0, minutes: 45, subject: essay),
            .init(day: -4, hour: 13, minute: 0, minutes: 50, subject: lab),
            .init(day: -4, hour: 14, minute: 0, minutes: 50, subject: lab),
            .init(day: -3, hour: 16, minute: 0, minutes: 25, subject: .none("Deep work")),
            .init(day: -2, hour: 9, minute: 30, minutes: 50, subject: hw6),
            .init(day: -2, hour: 19, minute: 30, minutes: 50, subject: ps7),
            .init(day: -1, hour: 14, minute: 0, minutes: 50, subject: lab),
            .init(day: -1, hour: 15, minute: 0, minutes: 50, subject: ps7),
            .init(day: -1, hour: 21, minute: 0, minutes: 25, subject: reading),
            .init(day: 0, hour: 9, minute: 10, minutes: 45, subject: ps7),
        ]
        return sessions.enumerated().compactMap { index, session in
            let start = at(day(session.day), session.hour, session.minute)
            let end = start.addingTimeInterval(TimeInterval(session.minutes * 60))
            guard end < now else { return nil }
            let seconds = TimeInterval(session.minutes * 60)
            var task: FocusHistoryTask?
            var canvas: CanvasFocusLink?
            let title: String?
            switch session.subject {
            case let .canvas(id, course, name):
                canvas = canvasLink(id, course)
                title = name
            case let .task(list, id, name):
                task = FocusHistoryTask(connection: googleConnection,
                                        link: FocusTaskLink(listID: list, taskID: "gallery-task-\(id)"))
                title = name
            case let .none(name):
                title = name
            }
            return FocusHistoryEntry(intervalID: UUID(uuidString: String(format: "6A11E2A0-0000-4000-8000-%012d", 1000 + index))!,
                                     mode: .focus, kind: .focus, reason: .elapsed, round: 1, startedAt: start, endedAt: end,
                                     plannedSeconds: seconds, activeSeconds: seconds, recovered: false, task: task,
                                     canvas: canvas, title: title)
        }
    }
}

// MARK: Notch platform (2.6)

/// Synthetic state for the 2.6 notch surfaces: shelf entries without files, clipboard items, notes, a cached forecast,
/// a stopwatch, a meeting with a link and agent run reports. Nothing here names a real person, file or project.
extension GalleryFixtures {
    private func fixtureID(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "6A11E2A0-0000-4000-8000-%012d", 9000 + suffix))!
    }

    // MARK: Calendar

    /// The calendar snapshot plus a video meeting that starts `minutes` from now, for the meeting countdown, the
    /// Camera footer and Join. A separate connection, so the other surfaces keep their schedule.
    func meetingSnapshots(startingIn minutes: Double, length: Double = 30) -> [GoogleSource: GoogleSnapshot] {
        var calendar = calendarSnapshot
        let start = now.addingTimeInterval(minutes * 60)
        let meeting = GoogleSnapshot.Event(
            id: "gallery-event-meeting", title: "Study group check-in",
            timing: .timed(start: start, end: start.addingTimeInterval(length * 60), timeZone: self.calendar.timeZone.identifier),
            recurringID: nil, tag: "\"gallery\"", editable: false, meetingLink: "https://meet.google.com/aaa-bbbb-ccc")
        if let index = calendar.calendars.firstIndex(where: { $0.id == "gallery-calendar-personal" }) {
            let personal = calendar.calendars[index]
            calendar.calendars[index] = .init(id: personal.id, title: personal.title, accessRole: personal.accessRole,
                                              timeZone: personal.timeZone, cursor: personal.cursor,
                                              events: personal.events + [meeting], color: personal.color)
        }
        return [.tasks: tasksSnapshot, .calendar: calendar]
    }

    /// A partly cloudy forecast received ten minutes ago, encoded as `NotchWeather` caches it.
    var weatherCache: Data {
        let report = WeatherReport(fetchedAt: now.addingTimeInterval(-600), temperature: 14, code: 2, isDay: true,
                                   high: 17, low: 8, precipitationChance: 30, sunrise: at(today, 7, 24),
                                   sunset: at(today, 18, 41), timeZone: calendar.timeZone.identifier)
        return (try? JSONEncoder().encode(report)) ?? Data()
    }

    // MARK: Focus tools

    /// A stopwatch started 12 min 34 s ago with three laps, encoded as `FocusTools` saves it. Its anchor has no boot
    /// identity, so it measures from wall time, which the gallery clock pins.
    var stopwatch: Data {
        func sample(_ secondsAgo: TimeInterval) -> TimerSample {
            TimerSample(wallTime: now.addingTimeInterval(-secondsAgo), elapsedTime: 0, bootID: "")
        }
        var watch = Stopwatch()
        watch.start(at: sample(754))
        watch.lap(at: sample(552))
        watch.lap(at: sample(301))
        watch.lap(at: sample(118))
        return (try? JSONEncoder().encode(watch)) ?? Data()
    }

    // MARK: Shelf

    /// Seven entries with made-up names. No file exists for any of them: the shelf preview never reads the disk.
    var shelfEntries: [ShelfEntry] {
        let items: [(String, ShelfItemKind, TimeInterval, Int64?, Bool)] = [
            ("Lecture 14 slides.pdf", .file, 3_600, 4_812_000, true),
            ("Hash Table Lab handout.pdf", .file, 2_700, 612_000, false),
            ("Whiteboard photo.jpg", .image, 1_500, 2_240_000, false),
            ("Problem Set 7", .folder, 1_200, nil, false),
            ("Essay 2 outline.txt", .text, 900, 3_400, false),
            ("Course syllabus.webloc", .link, 420, 512, false),
            ("Recitation notes.md", .file, 120, 18_200, false),
        ]
        return items.enumerated().map { index, item in
            ShelfEntry(id: fixtureID(index), fileName: item.0, kind: item.1, added: now.addingTimeInterval(-item.2),
                       pinned: item.4, byteCount: item.3)
        }
    }

    /// The two entries the shelf surface shows as selected.
    var shelfSelection: Set<UUID> { [fixtureID(2), fixtureID(4)] }

    // MARK: Clipboard and notes

    var clipboardEntries: [ClipboardEntry] {
        [
            ClipboardEntry(id: fixtureID(20), content: .text("Resize should rehash every entry before the load factor passes three quarters."),
                           captured: now.addingTimeInterval(-45)),
            ClipboardEntry(id: fixtureID(21), content: .text("https://canvas.example.edu/courses/41210/assignments/hashlab"),
                           captured: now.addingTimeInterval(-300)),
            ClipboardEntry(id: fixtureID(22), content: .color("#3A7BD5"), captured: now.addingTimeInterval(-1_200), pinned: true),
            ClipboardEntry(id: fixtureID(23), content: .text("ta-office@example.edu"), captured: now.addingTimeInterval(-2_400)),
            ClipboardEntry(id: fixtureID(24), content: .image(ClipboardImage(width: 1_280, height: 720, recognizedText: "Problem set 3")),
                           captured: now.addingTimeInterval(-5_400), fingerprint: "image:x"),
            ClipboardEntry(id: fixtureID(25), content: .files([ClipboardFile(name: "Essay 2 Draft.docx",
                                                                             path: "/Users/student/Documents/Essay 2 Draft.docx")]),
                           captured: now.addingTimeInterval(-86_400)),
        ]
    }

    var notes: [QuickNote] {
        [
            QuickNote(id: fixtureID(30), text: "Questions for office hours\n- Why does resizing drop entries?\n- Should deletes leave tombstones?",
                      created: now.addingTimeInterval(-7_200), modified: now.addingTimeInterval(-600), pinned: true),
            QuickNote(id: fixtureID(31), text: "Groceries: oats, bananas, coffee", created: now.addingTimeInterval(-3_600)),
            QuickNote(id: fixtureID(32), text: "Essay 2: lead with the counterargument, then answer it in section two.",
                      created: now.addingTimeInterval(-86_400)),
        ]
    }

    // MARK: Agents

    /// One agent report: when it arrives, relative to `now`, and the `eave://activity` URL a local tool would open.
    struct AgentReport {
        let secondsAgo: TimeInterval
        let url: URL
    }

    private func report(_ secondsAgo: TimeInterval, _ id: String, _ status: String, title: String? = nil,
                        detail: String? = nil, project: String? = nil, source: String? = nil,
                        progress: Double? = nil) -> AgentReport {
        var components = URLComponents()
        components.scheme = "eave"
        components.host = "activity"
        let fields: [(String, String?)] = [("id", "gallery-\(id)"), ("status", status), ("title", title), ("detail", detail),
                                           ("project", project), ("source", source), ("progress", progress.map { "\($0)" })]
        components.queryItems = fields.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return AgentReport(secondsAgo: secondsAgo, url: components.url!)
    }

    /// Waiting, running, done, failed and stale runs across three made-up projects, oldest report first.
    var agentModuleReports: [AgentReport] {
        [
            report(2_520, "lint", "running", title: "Summarize lint warnings", detail: "Reading the build log",
                   project: "essay-tools", source: "codex"),
            report(600, "cite", "running", title: "Reformat citations", project: "essay-tools", source: "claude-code"),
            report(560, "cite", "failed", detail: "Exited with 1 after 40 s"),
            report(480, "heap", "running", title: "Fix the resize bug", detail: "Reading table.c",
                   project: "hash-lab", source: "claude-code"),
            report(300, "heap", "running", detail: "Editing table.c"),
            report(240, "deploy", "running", title: "Update the build script", detail: "Editing deploy.sh",
                   project: "robotics-site", source: "codex", progress: 0.6),
            report(150, "tests", "running", title: "make test", project: "hash-lab", source: "terminal"),
            report(60, "heap", "waiting", detail: "Permission to run make test"),
            report(30, "tests", "done", detail: "Exited with 0 after 2 min"),
        ]
    }

    /// A waiting run and a running one, for "Claude needs you · hash-lab +1".
    var agentWaitingReports: [AgentReport] {
        [
            report(480, "heap", "running", title: "Fix the resize bug", project: "hash-lab", source: "claude-code"),
            report(240, "deploy", "running", title: "Update the build script", project: "robotics-site", source: "codex"),
            report(60, "heap", "waiting", detail: "Permission to run make test"),
        ]
    }

    /// One run four minutes into its turn.
    var agentRunningReports: [AgentReport] {
        [report(254, "deploy", "running", title: "Update the build script", project: "robotics-site", source: "codex")]
    }

    /// A run that finished two seconds ago, inside the 10-second completion cue.
    var agentDoneReports: [AgentReport] {
        [
            report(132, "tests", "running", title: "make test", project: "hash-lab", source: "terminal"),
            report(2, "tests", "done", detail: "Exited with 0 after 2 min"),
        ]
    }
}

extension GalleryFixtures {
    /// The synthetic camera housing for island renders (ADR 0022): the one ``NotchController/preview`` uses.
    @MainActor static var housing: CGSize { NotchController.previewHousing }
    /// Behind island renders: a mid gray, so the island's black outline, shoulders and bottom corners read against it.
    static let islandBackdrop = NSColor(white: 0.32, alpha: 1)

    /// The real geometry for a synthetic 1512 × 982 display with the fixture housing centered in its menu bar, so
    /// island renders take their sizes from ``NotchGeometry`` rather than guesses.
    @MainActor static func islandGeometry(ears: NotchIslandLayout.Ears = .hidden) -> NotchGeometry? {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let housing = housing
        let side = (screen.width - housing.width) / 2
        let top = screen.maxY - housing.height
        let left = CGRect(x: 0, y: top, width: side, height: housing.height)
        let right = CGRect(x: side + housing.width, y: top, width: side, height: housing.height)
        let visible = CGRect(x: 0, y: 0, width: screen.width, height: top)
        let maximum = NotchGeometry.maximumEarWidth(screen: screen, topInset: housing.height, left: left, right: right)
            ?? .infinity
        return NotchGeometry(screen: screen, visible: visible, topInset: housing.height, left: left, right: right,
                             allowUnnotched: false, leadingEarWidth: min(ears.leading, maximum),
                             trailingEarWidth: min(ears.trailing, maximum))
    }

    /// The closed island's frame width for one activity of the given value width, as ``NotchIslandLayout`` lays it out.
    @MainActor static func islandCompactWidth(_ width: NotchIslandLayout.Width) -> CGFloat {
        let item = NotchIslandLayout.Item(id: "gallery", priority: .live, width: width, hasTrailing: true)
        let ears = NotchIslandLayout.resolve([item]).ears
        return islandGeometry(ears: ears)?.compact.width ?? housing.width
    }
}
