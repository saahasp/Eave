import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform foundation (ADR 0017): module migration, live activity ordering and the closed tab layout.

@Suite struct NotchModuleCatalogTests {
    static let all = ["Focus", "Tasks", "Calendar", "Countdowns", "Music", "Camera",
                      "Shelf", "Clipboard", "Notes", "System", "Agents"]
    static let new: Set<String> = ["Clipboard", "Notes", "System", "Agents"]

    func arrange(order: [String]? = nil, hidden: [String]? = nil, known: [String]? = nil,
                 all: [String] = Self.all) -> NotchModuleCatalog.Arrangement {
        NotchModuleCatalog.arrange(all: all, visibleByDefault: ["Shelf"], savedOrder: order, savedHidden: hidden,
                                   savedKnown: known)
    }

    @Test func aNewInstallShowsTheOriginalModulesAndShelfAndHidesTheRest() {
        let result = arrange()
        #expect(result.order == Self.all)
        #expect(result.hidden == Self.new)
        #expect(result.known == Set(Self.all))
    }

    @Test func anExistingInstallKeepsItsOrderAndHiddenModulesAndGainsTheNewOnesAtTheEnd() {
        let saved = ["Tasks", "Focus", "Music", "Calendar", "Countdowns", "Camera"]
        let result = arrange(order: saved, hidden: ["Camera"])
        #expect(result.order == saved + ["Shelf", "Clipboard", "Notes", "System", "Agents"])
        #expect(result.hidden == Self.new.union(["Camera"]))
        #expect(!result.hidden.contains("Shelf"))
    }

    @Test func anExistingInstallThatNeverReorderedIsTreatedAsHavingSeenTheOriginalModules() {
        let result = arrange(hidden: ["Music"])
        #expect(result.order == Self.all)
        #expect(result.hidden == Self.new.union(["Music"]))
    }

    @Test func aKnownModuleKeepsThePersonsChoice() {
        // Later the person showed Clipboard and hid Shelf. Neither choice is reset.
        let result = arrange(order: Self.all, hidden: ["Notes", "System", "Agents", "Shelf"], known: Self.all)
        #expect(result.hidden == ["Notes", "System", "Agents", "Shelf"])
        #expect(result.order == Self.all)
        #expect(result.known == Set(Self.all))
    }

    @Test func aModuleAddedInALaterReleaseJoinsTheEndHidden() {
        let result = arrange(order: Self.all, hidden: [], known: Self.all, all: Self.all + ["Weather"])
        #expect(result.order.last == "Weather")
        #expect(result.hidden == ["Weather"])
        #expect(result.known.contains("Weather"))
    }

    @Test func unknownAndDuplicateSavedNamesAreDropped() {
        let result = arrange(order: ["Focus", "Retired", "Focus", "Tasks"], hidden: ["Retired"], known: Self.all)
        #expect(result.order == ["Focus", "Tasks"] + Self.all.filter { $0 != "Focus" && $0 != "Tasks" })
        #expect(result.hidden.isEmpty)
    }
}

@Suite struct NotchActivityLayoutTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func entry(_ id: String, _ priority: NotchActivityPriority, _ width: NotchActivityLayout.Width = .standard,
               age: TimeInterval = 0, expires: TimeInterval? = nil) -> NotchActivityLayout.Entry {
        .init(id: id, priority: priority, width: width, updated: now.addingTimeInterval(-age),
              expires: expires.map { now.addingTimeInterval($0) })
    }

    @Test func activitiesOrderByPriorityThenRecencyThenIdentifier() {
        let entries = [entry("ambient", .ambient), entry("old", .live, age: 60), entry("new", .live, age: 5),
                       entry("b", .critical), entry("a", .critical), entry("gone", .critical, expires: 0)]
        #expect(NotchActivityLayout.ordered(entries, now: now).map(\.id) == ["a", "b", "new", "old", "ambient"])
    }

    @Test func atMostTwoShowAndAmbientNeverJoinsLiveWork() {
        let live = [entry("timer", .live, age: 60), entry("music", .live, .short), entry("third", .live, .short, age: 90)]
        #expect(NotchActivityLayout.strip(live, now: now).map(\.id) == ["music", "timer"])
        #expect(NotchActivityLayout.strip([entry("timer", .live), entry("due", .ambient, .short)], now: now)
            .map(\.id) == ["timer"])
        #expect(NotchActivityLayout.strip([entry("due", .ambient, .short), entry("weather", .ambient, .short, age: 9)],
                                          now: now).map(\.id) == ["due", "weather"])
        #expect(NotchActivityLayout.strip([], now: now).isEmpty)
    }

    @Test func theSecondActivityShowsOnlyWhenTheTabStillAttaches() {
        let pair = [entry("timer", .live, .standard), entry("music", .live, .short, age: 1)]
        #expect(NotchActivityLayout.strip(pair, now: now, maximumWidth: 184).count == 2)
        #expect(NotchActivityLayout.strip(pair, now: now, maximumWidth: 183).map(\.id) == ["timer"])
        // Two wide headlines exceed the combined cap even with room to spare.
        let wide = [entry("a", .critical, .wide), entry("b", .critical, .wide)]
        #expect(NotchActivityLayout.strip(wide, now: now).map(\.id) == ["a"])
        // The first always shows; geometry falls back as before if even it doesn't fit.
        #expect(NotchActivityLayout.strip([entry("a", .critical, .wide)], now: now, maximumWidth: 40).map(\.id) == ["a"])
    }

    /// The built-in timer and deadline providers reproduce the 2.5 closed tab and its width exactly.
    @Test func builtInActivitiesMatchThe25ClosedTab() {
        let signal = NotchAgenda.DeadlineSignal(count: 2, overdue: 1)
        for cue in [false, true] {
            for timerState in 0...2 { // idle, running or paused, completed and waiting
                for preference in [false, true] {
                    for eventAvailable in [false, true] {
                        for deadlines in [false, true] {
                            let waiting = timerState == 2, timer = timerState == 1
                            var entries: [NotchActivityLayout.Entry] = []
                            if waiting { entries.append(entry("timer/waiting", .critical, .wide, age: 1_000_000)) }
                            if timer { entries.append(entry("timer/digits", .live, .standard, age: 1_000_000)) }
                            if deadlines { entries.append(entry("deadlines/due", .ambient, .short, age: 1_000_000)) }
                            var previewAsked = false
                            let selection = NotchActivityLayout.resolve(
                                entries, now: now, cue: cue, cuePending: cue,
                                preview: { previewAsked = true; return eventAvailable }, previewReserved: preference
                            )
                            let expected = NotchAgenda.closedTab(cue: cue, waiting: waiting, timer: timer,
                                                                 event: preference && eventAvailable,
                                                                 deadlines: deadlines ? signal : nil, tasks: .openToday(1))
                            let mapped: NotchAgenda.ClosedTab = switch selection.tab {
                            case .cue: .completionCue
                            case .activities(let ids) where ids == ["timer/waiting"]: .waiting
                            case .activities(let ids) where ids == ["timer/digits"]: .timer
                            case .activities(let ids) where ids == ["deadlines/due"]: .deadlines(signal)
                            case .activities: .tasks(.unavailable)
                            case .preview: .event
                            case .idle: .tasks(.openToday(1))
                            }
                            #expect(mapped == expected)
                            let isDeadlines = if case .deadlines = expected { true } else { false }
                            #expect(selection.width == NotchAgenda.compactWidth(
                                cue: cue, completedWaiting: waiting, timer: timer, calendarPreference: preference,
                                deadlines: isDeadlines))
                            #expect(selection.detachedWidth == NotchActivityLayout.detachedWidth)
                            // The calendar lookup runs only when nothing critical or live claims the tab.
                            if cue || waiting || timer || !preference { #expect(!previewAsked) }
                        }
                    }
                }
            }
        }
    }

    @Test func aPendingCueReservesItsWidthBehindAnOpenPanel() {
        let selection = NotchActivityLayout.resolve([entry("timer", .live)], now: now, cue: false, cuePending: true,
                                                    preview: { false }, previewReserved: false)
        #expect(selection.tab == .activities(["timer"]))
        #expect(selection.width == NotchActivityLayout.cueWidth)
    }

    @Test func twoActivitiesWidenTheTabByTheirCombinedWidth() {
        let selection = NotchActivityLayout.resolve([entry("timer", .live), entry("agent", .live, .short, age: 1)],
                                                    now: now, cue: false, cuePending: false, preview: { true },
                                                    previewReserved: true, maximumWidth: 400)
        #expect(selection.tab == .activities(["timer", "agent"]))
        #expect(selection.width == 184)
        #expect(selection.detachedWidth == NotchActivityLayout.detachedPairWidth)
        #expect(NotchActivityLayout.compactWidth(shown: [], cue: false, previewReserved: false) == 32)
    }

    @Test func compactWidthChangesKeepTheAnchoredEdgeFixed() {
        let right = CGRect(x: 100, y: 900, width: 32, height: 38), wider = CGRect(x: 100, y: 900, width: 112, height: 38)
        let middle = NotchActivityLayout.compactTransition(from: right, to: wider, fraction: 0.5)
        #expect(middle.minX == 100)
        #expect(middle.width == 72)
        #expect(NotchActivityLayout.compactTransition(from: right, to: wider, fraction: 2) == wider)
        let left = CGRect(x: 68, y: 900, width: 32, height: 38), leftWider = CGRect(x: -12, y: 900, width: 112, height: 38)
        #expect(NotchActivityLayout.compactTransition(from: left, to: leftWider, fraction: 0.3).maxX == 100)
        #expect(NotchActivityLayout.canAnimateCompact(from: right, to: wider))
        #expect(NotchActivityLayout.canAnimateCompact(from: left, to: leftWider))
        // Changing sides of the housing, or rows, jumps instead.
        #expect(!NotchActivityLayout.canAnimateCompact(from: right, to: leftWider))
        #expect(!NotchActivityLayout.canAnimateCompact(from: right, to: right))
        #expect(!NotchActivityLayout.canAnimateCompact(from: right, to: CGRect(x: 100, y: 800, width: 112, height: 30)))
    }

    @Test func theWidestIslandEarKeepsWithinBothMenuBarAreas() throws {
        let screen = CGRect(x: -1600, y: 0, width: 1600, height: 1024)
        let visible = CGRect(x: -1600, y: 50, width: 1600, height: 936)
        let left = CGRect(x: -1600, y: 986, width: 660, height: 38)
        let right = CGRect(x: -740, y: 986, width: 740, height: 38)
        let widest = try #require(NotchGeometry.maximumEarWidth(screen: screen, topInset: 38, left: left, right: right))
        #expect(widest == 660 - NotchGeometry.islandMargin - NotchGeometry.islandShoulder)
        func island(_ ear: CGFloat, right: CGRect) throws -> NotchGeometry {
            try #require(NotchGeometry(screen: screen, visible: visible, topInset: 38, left: left, right: right,
                                       allowUnnotched: false, leadingEarWidth: ear, trailingEarWidth: ear))
        }
        #expect(try island(widest, right: right).attachment == .island)
        // Wider ears clamp rather than detach, so the island never leaves the menu bar areas.
        let clamped = try island(widest + 100, right: right)
        #expect(clamped.compact == (try island(widest, right: right)).compact)
        #expect(clamped.compact.minX == left.minX)
        #expect(clamped.compact.width == clamped.maximumCompactFrameWidth)
        let narrowRight = CGRect(x: right.minX, y: right.minY, width: 80, height: right.height)
        #expect(NotchGeometry.maximumEarWidth(screen: screen, topInset: 38, left: left, right: narrowRight)
                == 80 - NotchGeometry.islandMargin - NotchGeometry.islandShoulder)
        #expect(try island(500, right: narrowRight).compact.maxX == narrowRight.maxX)
        #expect(NotchGeometry.maximumEarWidth(screen: screen, topInset: 0, left: left, right: right) == nil)
        #expect(NotchGeometry.maximumEarWidth(screen: screen, topInset: 38, left: nil, right: right) == nil)
        let detached = try #require(NotchGeometry(screen: screen, visible: visible, topInset: 0, left: nil, right: nil,
                                                  compactWidth: 112, allowUnnotched: true,
                                                  detachedCompactWidth: NotchActivityLayout.detachedPairWidth))
        #expect(detached.attachment == .detached)
        #expect(detached.compact.width == NotchActivityLayout.detachedPairWidth)
        #expect(detached.maximumEarWidth == .infinity)
    }
}
