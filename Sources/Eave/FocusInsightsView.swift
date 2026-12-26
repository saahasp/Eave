import Charts
import EaveDomain
import SwiftUI

// Focus insights on the Focus page (ADR 0011): weekly focus per day, course and task, from focus history.

extension ProductivityModel {
    /// Local preference for the daily focus goal in minutes. 0 or absent means no goal.
    static let focusGoalKey = "focus.insights.daily-goal-minutes"

    /// The daily focus goal, if one is set. Views that need live updates should read the key with `@AppStorage`.
    var focusGoalMinutes: Int? {
        let minutes = UserDefaults.standard.integer(forKey: Self.focusGoalKey)
        return FocusAnalytics.goalRange.contains(minutes) ? minutes : nil
    }

    /// Today's progress toward the daily goal, for any surface. Nil without a goal or before today's total loads.
    var todayFocusGoalProgress: FocusGoalProgress? {
        guard let today = focusToday else { return nil }
        return FocusGoalProgress(focusedSeconds: today.focusedSeconds, goalMinutes: focusGoalMinutes)
    }
}

/// The Insights section: week navigation, totals and delta, a daily bar chart, rankings, streak and goal.
struct FocusInsightsSection: View {
    let model: ProductivityModel

    @AppStorage(ProductivityModel.focusGoalKey) private var goalMinutes = 0
    @State private var weekOffset = 0
    @State private var report: FocusWeekReport?
    @State private var streak: FocusStreak?
    @State private var loadFailed = false
    @State private var showsAllCourses = false
    @State private var showsAllItems = false
    /// The day under the pointer in the chart, for the exact-minutes annotation.
    @State private var selectedDay: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maximumWeeksBack = 104
    private static let rankedRows = 5
    private let calendar = Calendar.autoupdatingCurrent

    private var goal: Int? { FocusAnalytics.goalRange.contains(goalMinutes) ? goalMinutes : nil }

    /// Reloads the week. `day` makes "This week", today's bar and the partial-week comparison roll over at midnight
    /// while the page stays open.
    private struct ReloadKey: Equatable {
        let restored: Bool
        let count: Int?
        let today: FocusDaySummary?
        let offset: Int
        let goal: Int?
        let day: Date
    }

    /// The streak doesn't depend on the selected week, so it reloads only when today, the goal or history changes.
    private struct StreakKey: Equatable {
        let restored: Bool
        let count: Int?
        let today: FocusDaySummary?
        let goal: Int?
        let day: Date
    }

    var body: some View {
        // Re-evaluated once a minute while visible; the tasks below restart only when their keys change.
        TimelineView(.everyMinute) { context in
            let day = calendar.startOfDay(for: context.date)
            content
                .task(id: ReloadKey(restored: model.hasRestoredLocalState, count: model.focusHistoryCount,
                                    today: model.focusToday, offset: weekOffset, goal: goal, day: day)) {
                    await reload()
                }
                .task(id: StreakKey(restored: model.hasRestoredLocalState, count: model.focusHistoryCount,
                                    today: model.focusToday, goal: goal, day: day)) {
                    await reloadStreak()
                }
        }
        .onAppear { if model.focusHistoryCount == nil { model.refreshFocusHistoryCount() } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: JSpace.l) {
            JSectionHeader(title: "Insights", symbol: "chart.bar.xaxis") {
                if model.focusHistoryCount != 0 { weekNavigation }
            }
            if model.focusHistoryCount == 0 {
                emptyState
            } else if let report {
                summary(report)
                chart(report)
                streakAndGoal
                stats(report)
                courses(report)
                items(report)
            } else if loadFailed {
                Label("Focus history couldn’t be read. Insights will retry after your next session.",
                      systemImage: "exclamationmark.triangle")
                    .font(JFont.secondary)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    .accessibilityLabel("Loading insights")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Loading

    private func reload() async {
        let now = Date.now
        guard model.hasRestoredLocalState,
              let week = FocusAnalytics.week(offset: weekOffset, from: now, calendar: calendar),
              let range = FocusAnalytics.readRange(for: week, calendar: calendar) else { return }
        guard let entries = await model.loadFocusHistory(endingIn: range) else {
            if !Task.isCancelled, report == nil { loadFailed = true }
            return
        }
        let next = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now, goalMinutes: goal)
        guard !Task.isCancelled else { return }
        loadFailed = false
        withAnimation(JMotion.standard(reduceMotion)) {
            if report != next { report = next }
        }
    }

    private func reloadStreak() async {
        let now = Date.now
        guard model.hasRestoredLocalState,
              let streakRange = FocusAnalytics.streakRange(now: now, calendar: calendar),
              let history = await model.loadFocusHistory(endingIn: streakRange) else { return }
        let threshold = goal.map { TimeInterval($0 * 60) } ?? FocusAnalytics.defaultStreakThreshold
        let next = FocusAnalytics.streak(history, calendar: calendar, now: now, thresholdSeconds: threshold,
                                         window: streakRange)
        guard !Task.isCancelled, streak != next else { return }
        withAnimation(JMotion.standard(reduceMotion)) { streak = next }
    }

    // MARK: Week navigation and summary

    private var weekNavigation: some View {
        HStack(spacing: JSpace.xs) {
            Button("Previous week", systemImage: "chevron.left") { weekOffset -= 1 }
                .disabled(weekOffset <= -Self.maximumWeeksBack)
            Text(weekTitle).font(JFont.secondary.monospacedDigit()).frame(minWidth: 96)
                .accessibilityLabel("Showing \(weekTitle)")
            Button("Next week", systemImage: "chevron.right") { weekOffset += 1 }
                .disabled(weekOffset >= 0)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private var weekTitle: String {
        switch weekOffset {
        case 0: return "This week"
        case -1: return "Last week"
        default:
            guard let week = FocusAnalytics.week(offset: weekOffset, from: .now, calendar: calendar) else { return "" }
            let last = week.end.addingTimeInterval(-1)
            return (week.start..<last).formatted(.interval.month(.abbreviated).day())
        }
    }

    private func summary(_ report: FocusWeekReport) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            Text(FocusAnalytics.durationText(report.focusedSeconds))
                .font(JFont.display.monospacedDigit())
                .contentTransition(reduceMotion ? .identity : .numericText())
            Text(deltaText(report.comparison)).font(JFont.secondary).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(weekTitle), \(spoken(report.focusedSeconds)) focused")
        .accessibilityValue(deltaText(report.comparison))
    }

    private func deltaText(_ comparison: FocusWeekComparison) -> String {
        let reference = comparison.toDate ? "this point last week" : "the week before"
        if comparison.previousSeconds == 0 {
            return comparison.toDate ? "No focus by this point last week" : "No focus the week before"
        }
        let delta = comparison.deltaSeconds
        if abs(delta) < 60 { return "Same as \(reference)" }
        let amount = FocusAnalytics.durationText(abs(delta))
        return delta > 0 ? "\(amount) more than \(reference)" : "\(amount) less than \(reference)"
    }

    // MARK: Chart

    private func chart(_ report: FocusWeekReport) -> some View {
        let peak = report.days.map { $0.focusedSeconds / 60 }.max() ?? 0
        let top = max(30, peak, Double(goal ?? 0)) * 1.1
        let selected = selectedDay.flatMap { date in report.days.first { calendar.isDate($0.day.start, inSameDayAs: date) } }
        return Chart {
            ForEach(report.days) { day in
                BarMark(x: .value("Day", day.day.start, unit: .day), y: .value("Minutes", day.focusedSeconds / 60))
                    .foregroundStyle(day.isToday ? JColor.focus : JColor.focus.opacity(0.55))
                    .cornerRadius(JRadius.control / 2)
                    .accessibilityLabel(day.day.start.formatted(.dateTime.weekday(.wide).month().day())
                                        + (day.isToday ? ", today" : ""))
                    .accessibilityValue(dayValue(day))
            }
            if let selected {
                RuleMark(x: .value("Day", selected.day.start, unit: .day))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 0,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        selectionCallout(selected)
                    }
                    .accessibilityHidden(true)
            }
            if let goal {
                RuleMark(y: .value("Daily goal", goal))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("Goal \(FocusAnalytics.durationText(TimeInterval(goal * 60)))")
                            .font(JFont.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Daily goal")
                    .accessibilityValue(spoken(TimeInterval(goal * 60)))
            }
        }
        .chartYScale(domain: 0...top)
        .chartXSelection(value: $selectedDay)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                // Today is named and bold, not only drawn in the full color.
                if let date = value.as(Date.self), calendar.isDateInToday(date) {
                    AxisValueLabel(centered: true) { Text("Today").fontWeight(.bold).foregroundStyle(.primary) }
                } else {
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                }
            }
        }
        .chartYAxis {
            // Round ticks: every 30 minutes on a light week, otherwise whole hours (2 h, not 1 h 40 min).
            AxisMarks(position: .leading, values: .stride(by: top <= 120 ? 30 : top <= 360 ? 60 : 120)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let minutes = value.as(Double.self) { Text(FocusAnalytics.durationText(minutes * 60)) }
                }
            }
        }
        .frame(height: 160)
        .accessibilityLabel("Focus by day")
    }

    /// The selected day's exact focus: weekday, minutes and sessions.
    private func selectionCallout(_ day: FocusDayTotal) -> some View {
        let minutes = Int((day.focusedSeconds / 60).rounded())
        return VStack(alignment: .leading, spacing: 2) {
            Text(day.day.start.formatted(.dateTime.weekday(.wide))).font(JFont.caption).foregroundStyle(.secondary)
            Text(day.isFuture ? "Upcoming" : minutes == 1 ? "1 minute" : "\(minutes) minutes")
                .font(JFont.secondary.weight(.semibold).monospacedDigit())
            if day.sessions > 0 {
                Text(day.sessions == 1 ? "1 session" : "\(day.sessions) sessions").font(JFont.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, JSpace.s).padding(.vertical, JSpace.xs)
        .jGlass(in: RoundedRectangle(cornerRadius: JRadius.control))
    }

    private func dayValue(_ day: FocusDayTotal) -> String {
        if day.isFuture { return "Upcoming" }
        var parts = [spoken(day.focusedSeconds)]
        if day.sessions > 0 { parts.append("\(day.sessions) \(day.sessions == 1 ? "session" : "sessions")") }
        if day.metGoal == true { parts.append("goal met") }
        return parts.joined(separator: ", ")
    }

    // MARK: Streak and goal

    @ViewBuilder private var streakAndGoal: some View {
        HStack(alignment: .top, spacing: JSpace.xl) {
            if let streak {
                VStack(alignment: .leading, spacing: JSpace.xs) {
                    Label(streakTitle(streak), systemImage: "flame")
                        .font(JFont.headline)
                        .foregroundStyle(streak.days > 0 ? AnyShapeStyle(JColor.streak) : AnyShapeStyle(.secondary))
                    Text(streakDetail(streak)).font(JFont.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            goalControl
        }
    }

    private func streakTitle(_ streak: FocusStreak) -> String {
        let days = streak.reachedWindowStart ? "\(streak.days)+" : "\(streak.days)"
        return streak.days == 1 ? "1-day streak" : "\(days)-day streak"
    }

    private func streakDetail(_ streak: FocusStreak) -> String {
        let rule = goal == nil ? "Days with any focus" : "Days at your goal"
        if streak.days == 0 { return rule }
        return streak.includesToday ? "\(rule) · today counts" : "\(rule) · focus today to continue"
    }

    private var goalControl: some View {
        VStack(alignment: .trailing, spacing: JSpace.xs) {
            Menu {
                Picker("Daily goal", selection: $goalMinutes) {
                    Text("No goal").tag(0)
                    Divider()
                    ForEach([30, 60, 90, 120, 180, 240, 300, 360], id: \.self) { minutes in
                        Text(FocusAnalytics.durationText(TimeInterval(minutes * 60))).tag(minutes)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(goal.map { "Daily goal · \(FocusAnalytics.durationText(TimeInterval($0 * 60)))" } ?? "Set daily goal")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Daily focus goal")
            .accessibilityValue(goal.map { spoken(TimeInterval($0 * 60)) } ?? "None")
            if let progress = model.todayFocusGoalProgress, goal != nil {
                JPhaseProgress(fraction: progress.fraction, color: progress.met ? JColor.complete : JColor.focus)
                    .frame(width: 160)
                    .accessibilityHidden(true)
                Text(progress.met ? "Goal met today"
                     : "\(FocusAnalytics.durationText(progress.focusedSeconds)) of \(FocusAnalytics.durationText(progress.goalSeconds)) today")
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel(progress.met ? "Daily goal met"
                                        : "\(spoken(progress.focusedSeconds)) of \(spoken(progress.goalSeconds)) today")
            }
        }
    }

    // MARK: Stats

    private func stats(_ report: FocusWeekReport) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack(spacing: JSpace.l) {
                Label("\(report.sessions) \(report.sessions == 1 ? "session" : "sessions")", systemImage: "scope")
                if let rate = report.completionRate {
                    Label("\(Int((rate * 100).rounded()))% completed", systemImage: "checkmark.circle")
                        .help("Sessions that ran to their planned end. The rest were finished early, skipped or interrupted.")
                }
                if let longest = report.longestSession {
                    Label("Longest \(FocusAnalytics.durationText(longest.activeSeconds))", systemImage: "timer")
                }
                if report.breaks > 0 {
                    Label("\(FocusAnalytics.durationText(report.breakSeconds)) breaks", systemImage: "cup.and.saucer")
                }
            }
            .font(JFont.secondary).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            if report.recoveredSessions > 0 {
                Text("Includes \(report.recoveredSessions) \(report.recoveredSessions == 1 ? "session" : "sessions") recorded after Eave reopened or the Mac woke.")
                    .font(JFont.caption).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Rankings

    @ViewBuilder private func courses(_ report: FocusWeekReport) -> some View {
        if !report.courses.isEmpty {
            let peak = report.courses.first?.focusedSeconds ?? 1
            let shown = showsAllCourses ? report.courses : Array(report.courses.prefix(Self.rankedRows))
            VStack(alignment: .leading, spacing: JSpace.xs) {
                JGroupLabel(title: "By course", count: report.courses.count)
                ForEach(shown) { course in
                    RankedRow(fraction: course.focusedSeconds / peak, color: courseColor(course),
                              duration: course.focusedSeconds, sessions: course.sessions) {
                        JChip.course(course.courseCode, courseID: course.courseID, preferences: model.state.effectiveCanvas)
                    }
                }
                moreButton(total: report.courses.count, expanded: $showsAllCourses)
            }
        }
    }

    @ViewBuilder private func items(_ report: FocusWeekReport) -> some View {
        if !report.items.isEmpty || report.unlinkedSeconds > 0 {
            let peak = max(report.items.first?.focusedSeconds ?? 0, 1)
            let shown = showsAllItems ? report.items : Array(report.items.prefix(Self.rankedRows))
            VStack(alignment: .leading, spacing: JSpace.xs) {
                JGroupLabel(title: "By task", count: report.items.count)
                ForEach(shown) { item in
                    RankedRow(fraction: item.focusedSeconds / peak, color: itemColor(item),
                              duration: item.focusedSeconds, sessions: item.sessions) {
                        HStack(spacing: JSpace.s) {
                            Text(item.title ?? "Untitled task").font(JFont.body).lineLimit(1).truncationMode(.tail)
                            itemChip(item)
                        }
                    }
                }
                moreButton(total: report.items.count, expanded: $showsAllItems)
                if report.unlinkedSeconds > 0 {
                    Text("\(FocusAnalytics.durationText(report.unlinkedSeconds)) not linked to a task")
                        .font(JFont.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, JSpace.s)
                }
            }
        }
    }

    @ViewBuilder private func moreButton(total: Int, expanded: Binding<Bool>) -> some View {
        if total > Self.rankedRows {
            Button(expanded.wrappedValue ? "Show fewer" : "Show all \(total)") {
                withAnimation(JMotion.standard(reduceMotion)) { expanded.wrappedValue.toggle() }
            }
            .buttonStyle(.link).font(JFont.caption)
            .padding(.horizontal, JSpace.s)
        }
    }

    @ViewBuilder private func itemChip(_ item: FocusItemTotal) -> some View {
        switch item.reference {
        case .canvas:
            JChip.course(item.courseCode, courseID: item.courseID, preferences: model.state.effectiveCanvas)
        case .googleTask:
            JChip(text: "Google Tasks", color: JColor.googleTasks)
        }
    }

    private func courseColor(_ course: FocusCourseTotal) -> Color {
        course.courseCode == nil && course.courseID == nil ? JColor.canvas : JColor.course(course.key)
    }

    private func itemColor(_ item: FocusItemTotal) -> Color {
        switch item.reference {
        case .googleTask: return JColor.googleTasks
        case .canvas:
            guard let code = item.courseCode else { return JColor.canvas }
            return JColor.course(CanvasCourse(code: code, id: item.courseID).key)
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            Label("No focus history yet", systemImage: "chart.bar").font(JFont.body)
            Text("Finish a focus session and your weekly time by day, course and task appears here.")
                .font(JFont.secondary).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func spoken(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}

/// One ranked row: a label, the duration and a proportional bar in the row's color.
private struct RankedRow<Content: View>: View {
    let fraction: Double
    let color: Color
    let duration: TimeInterval
    let sessions: Int
    @ViewBuilder var label: Content

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack(spacing: JSpace.s) {
                label
                Spacer(minLength: JSpace.s)
                Text(FocusAnalytics.durationText(duration)).font(JFont.secondary.monospacedDigit())
            }
            GeometryReader { proxy in
                Capsule().fill(color.opacity(0.7))
                    .frame(width: max(4, proxy.size.width * min(1, max(0, fraction))))
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
        // Ranked rows aren't clickable, so they get row spacing without the hover highlight.
        .padding(.vertical, 6)
        .padding(.horizontal, JSpace.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Duration.seconds(Int(duration / 60) * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))), \(sessions) \(sessions == 1 ? "session" : "sessions")")
    }
}
