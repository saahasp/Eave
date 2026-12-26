import AppKit
import EaveDomain
import SwiftUI

// Owner: focus tools stream (Eave 2.6 · Notch Platform). The expanded Focus module: the session readout and controls,
// quick timers and the idle study-gap suggestion (ADR 0010, ADR 0012), plus the 2.6 focus tools: the duration slider,
// the mini weekly chart with streak and goal, the stopwatch and keep-awake. Their service and views are in
// FocusTools.swift.

extension NotchModuleLayout {
    /// Sized by session and editor state (ADR 0005).
    static let focus = NotchModuleLayout(naturalSize: CGSize(width: 464, height: 144), sizesItself: true)
}

struct NotchFocusModule: View {
    let controller: NotchController
    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection
    let nowPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hours = 0
    @State private var minutes = 5
    @State private var seconds = 0
    @State private var showCustom = false
    @State private var replacement: Int?
    @State private var replacementSession: UUID?
    /// The slider's value once the person moves it. Until then the buttons use the saved focus and Pomodoro lengths.
    @State private var sliderMinutes: Int?
    @State private var keepAwakeEditing = false
    @AppStorage(ProductivityModel.focusGoalKey) private var goalMinutes = 0

    private var model: ProductivityModel { controller.model }
    private var tools: FocusTools { controller.focusTools }
    private var goal: Int? { FocusAnalytics.goalRange.contains(goalMinutes) ? goalMinutes : nil }
    private var timer: FocusTimer { model.state.timer }
    /// The ticking value. Only this module and ``CompactFocusDigits`` read it.
    private var remaining: Int { model.liveRemainingSeconds ?? model.remainingSeconds }
    private var motionEnabled: Bool { !reduceMotion && controller.settings.animated }
    private var active: Bool { timer.phase == .running || timer.phase == .paused }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let suggestion = timer.phase == .idle && !showCustom && tools.tool == .timer
                ? OpenWork.suggestion(model: model, google: google, writes: writes, canvas: canvas, now: context.date)
                : nil
            Group {
                if tools.tool == .stopwatch {
                    NotchStopwatchPanel(tools: tools, editing: keepAwakeEditing) {
                        header(stopwatch: true)
                    } editor: {
                        KeepAwakeCustomEditor(tools: tools) { keepAwakeEditing = false }
                    }
                } else {
                    focus(suggestion: suggestion, now: context.date)
                }
            }
            .contextMenu { KeepAwakeMenuItems(tools: tools, custom: { keepAwakeEditing = true }) }
            .onChange(of: height(suggestion: suggestion != nil), initial: true) { _, height in
                controller.sizeExpandedModule(.focus, height: height)
            }
            .task(id: insightsKey(now: context.date)) { await tools.loadInsights(insightsKey(now: context.date)) }
        }
        .onAppear(perform: chooseTool)
        .onChange(of: timer.sessionID) { _, _ in
            showCustom = false
            replacement = nil
            replacementSession = nil
        }
    }

    private func insightsKey(now: Date) -> FocusToolsInsightsKey {
        FocusToolsInsightsKey(restored: model.hasRestoredLocalState, count: model.focusHistoryCount,
                              today: model.focusToday, goal: goal,
                              day: Calendar.autoupdatingCurrent.startOfDay(for: now))
    }

    /// Opens on the stopwatch while it runs and the timer is idle, and on the timer while a session runs.
    private func chooseTool() {
        if tools.stopwatch.isRunning, timer.phase == .idle {
            tools.tool = .stopwatch
        } else if timer.phase != .idle, !tools.stopwatch.isRunning {
            tools.tool = .timer
        }
    }

    private var editing: Bool { showCustom || replacement != nil || keepAwakeEditing }
    /// The idle start controls, where the duration slider sits.
    private var showsStartControls: Bool {
        model.hasRestoredLocalState && replacement == nil && (timer.phase == .idle || showCustom)
    }
    private var showsInsights: Bool {
        !editing && (timer.phase == .idle || timer.phase == .completed)
    }

    private func height(suggestion: Bool) -> CGFloat {
        if tools.tool == .stopwatch {
            return NotchFocusToolsLayout.stopwatch(editing: keepAwakeEditing, nowPlaying: nowPlaying)
        }
        let base = NotchPanelSizing.focus(hasSession: timer.phase != .idle,
                                          hasDetails: timer.objective != nil || timer.upcomingInterval != nil,
                                          suggestion: suggestion, editing: editing, nowPlaying: nowPlaying)
        // Beside a suggestion, the right column's slider fits within the suggestion's height already.
        return NotchFocusToolsLayout.timer(base: base, slider: showsStartControls && !keepAwakeEditing && !suggestion,
                                           insights: showsInsights)
    }

    private func focus(suggestion: OpenWork.Entry?, now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JSpace.s) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        focusReadout(suggestion: suggestion, now: now).frame(width: 162, alignment: .leading)
                        rightColumn.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        focusReadout(suggestion: suggestion, now: now)
                        rightColumn
                    }
                }
                if showsInsights { NotchFocusInsightsRow(insights: tools.insights, progress: model.todayFocusGoalProgress, goal: goal) }
            }
        }.scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var rightColumn: some View {
        if keepAwakeEditing {
            KeepAwakeCustomEditor(tools: tools) { keepAwakeEditing = false }
        } else {
            focusControls
        }
    }

    /// The module title, keep-awake, the timer or stopwatch switch and the workspace link.
    private func header(stopwatch: Bool) -> some View {
        HStack(spacing: 4) {
            Group {
                if stopwatch {
                    Label("Stopwatch", systemImage: "stopwatch").foregroundStyle(JColor.focus)
                } else {
                    Label(timer.interval.title, systemImage: timer.symbol).foregroundStyle(timer.phaseColor)
                        .animation(JMotion.slow(!motionEnabled), value: timer.phaseColor)
                }
            }
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
            Spacer(minLength: 0)
            KeepAwakeMenu(tools: tools) { keepAwakeEditing = true }
            Button {
                tools.tool = stopwatch ? .timer : .stopwatch
                keepAwakeEditing = false
            } label: {
                Image(systemName: stopwatch ? "timer" : "stopwatch")
            }
            .buttonStyle(NotchIconButtonStyle.quiet(size: 22,
                                                    tint: !stopwatch && !tools.stopwatch.isIdle ? JColor.focus : nil))
            .accessibilityLabel(stopwatch ? "Show focus timer" : "Show stopwatch")
            .accessibilityValue(!stopwatch && tools.stopwatch.isRunning ? "Stopwatch running" : "")
            .help(stopwatch ? "Show the focus timer" : "Show the stopwatch")
            NotchWorkspaceButton(controller: controller, page: .focus)
        }
    }

    /// The idle study-gap suggestion: never expands the notch or takes focus by itself (ADR 0010).
    private func studySuggestion(_ entry: OpenWork.Entry, now: Date) -> some View {
        let title = entry.candidate.title
        let due = entry.candidate.deadline.map { DueWork.relative($0, now: now, calendar: .autoupdatingCurrent) }
        return VStack(alignment: .leading, spacing: 3) {
            Text("Up next").font(JFont.caption.weight(.semibold)).foregroundStyle(.notchSecondary).textCase(.uppercase)
            Text(title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(2)
            HStack(spacing: JSpace.xs) {
                switch entry.subject {
                case .canvas(let item, _): JChip.course(item.courseCode, courseID: item.courseID, preferences: model.state.effectiveCanvas)
                case .task(let task): JChip.taskList(task.list.title)
                }
                if let due { Text(due).font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1) }
            }
            Button("Start focus") {
                switch entry.subject {
                case .task(let task): model.startFocus(task: task)
                case .canvas(let item, let connection): model.startFocus(canvas: item, connection: connection)
                }
            }
            .buttonStyle(NotchPillButtonStyle(prominent: true, tint: JColor.focus))
            .disabled(!model.canStartFocus)
            .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Up next: \(title)" + (due.map { ", \($0)" } ?? ""))
    }

    private func focusReadout(suggestion: OpenWork.Entry?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            header(stopwatch: false)
            if timer.phase == .idle, let suggestion {
                studySuggestion(suggestion, now: now)
            } else if timer.phase == .idle {
                Text("Ready to focus").font(NotchStyle.rowTitle).foregroundStyle(.notchSecondary)
            } else {
                if timer.phase == .completed {
                    Text(timer.completionReason == .skipped ? "Skipped" : "Complete")
                        .font(NotchStyle.digits(26)).foregroundStyle(timer.accent)
                } else {
                    Text(focusClockText(remaining))
                        .font(NotchStyle.digits(36))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
                        .foregroundStyle(timer.phaseColor)
                        .contentTransition(motionEnabled ? .numericText(countsDown: true) : .identity)
                        .animation(motionEnabled ? .snappy(duration: 0.2) : nil, value: remaining)
                        .accessibilityLabel("Time remaining")
                        .accessibilityValue(Duration.seconds(remaining).formatted(.units(width: .wide)))
                }
                JPhaseProgress(fraction: NotchAgenda.progress(duration: timer.duration, remaining: remaining),
                               color: timer.phaseColor, height: 4)
                    .padding(.vertical, 2)
                focusStatusRow
                if let objective = timer.objective {
                    HStack(spacing: JSpace.xs) {
                        // The title wins the space; a long course name truncates instead of covering it.
                        Text(objective).font(JFont.caption).foregroundStyle(.notchPrimary).lineLimit(2).layoutPriority(1)
                        if let link = timer.linkedCanvas {
                            JChip.course(link.courseCode, courseID: link.courseID, preferences: model.state.effectiveCanvas)
                        }
                    }
                }
            }
        }
    }

    /// Pomodoro round dots, then when the interval ends, or Paused or Waiting.
    private var focusStatusRow: some View {
        HStack(spacing: JSpace.s) {
            if timer.mode == .pomodoro {
                NotchRoundDots(dots: NotchAgenda.roundDots(round: timer.round, total: timer.totalRounds,
                                                           interval: timer.interval, phase: timer.phase,
                                                           completionReason: timer.completionReason),
                               round: timer.round, total: timer.totalRounds)
            }
            // The body re-renders with each displayed second while running; the minute-level text stays stable.
            if let end = NotchAgenda.endsAt(phase: timer.phase, remaining: remaining, now: .now) {
                Text("Ends \(end.formatted(date: .omitted, time: .shortened))")
                    .accessibilityLabel("Ends at \(end.formatted(date: .omitted, time: .shortened))")
            } else if timer.phase == .paused {
                Text("Paused")
            } else if timer.phase == .completed {
                Text("Waiting")
            }
        }
        .font(JFont.caption.monospacedDigit())
        .foregroundStyle(.notchSecondary)
        .lineLimit(1)
    }

    /// Adds five minutes through the model's serialized path (ADR 0012). Hidden when the interval can't grow.
    private var extendFocus: (() -> Void)? {
        model.canExtendFocus ? { model.extendFocus(by: FocusTimer.defaultExtensionMinutes) } : nil
    }

    /// Pause or Resume, Stop and "+5 min" stay visible; skip and restart sit in a menu.
    private var sessionControls: some View {
        HStack(spacing: 4) {
            if timer.phase == .running {
                Button("Pause", systemImage: "pause.fill", action: model.pause)
                    .buttonStyle(NotchPillButtonStyle(prominent: true, tint: timer.phaseColor))
            } else {
                Button("Resume", systemImage: "play.fill", action: model.resume)
                    .buttonStyle(NotchPillButtonStyle(prominent: true, tint: timer.phaseColor))
            }
            Button("Stop", systemImage: "stop.fill", action: model.reset)
                .buttonStyle(NotchPillButtonStyle())
                .help("Stop this session")
            if let extendFocus {
                Button("+5 min", action: extendFocus)
                    .buttonStyle(NotchPillButtonStyle())
                    .accessibilityLabel("Add 5 minutes")
                    .help("Add 5 minutes to this interval")
            }
            Menu {
                if timer.mode == .pomodoro {
                    Button("Skip phase", action: model.skip)
                    Button("Restart cycle", action: model.restartCycle)
                }
                Button("Restart phase", action: model.restartInterval)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(NotchIconButtonStyle.quiet(size: 22))
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More session actions")
                .help("More session actions")
        }
        .fixedSize()
    }

    private var focusControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            if timer.phase == .running || timer.phase == .paused {
                ViewThatFits(in: .horizontal) {
                    sessionControls.labelStyle(.titleAndIcon)
                    sessionControls.labelStyle(.iconOnly)
                }
            } else if timer.phase == .completed {
                FocusActions(model: model, startTitle: "Start focus", start: model.startFocus, controlSize: .small)
            }
            if timer.phase != .idle && !showCustom && replacement == nil {
                if let next = timer.nextDescription(settings: model.state.settings) {
                    Text("Next · \(next)").font(JFont.caption).foregroundStyle(.notchSecondary)
                }
                Button("New timer…") { showCustom = true; controller.focusInput() }
                    .buttonStyle(.link)
            } else if let replacement {
                Text("Replace the current session with \(focusClockText(replacement))?").font(JFont.secondary)
                    .foregroundStyle(.notchPrimary)
                HStack(spacing: 6) {
                    Button("Keep current") { self.replacement = nil; replacementSession = nil }
                        .buttonStyle(NotchPillButtonStyle())
                    Button("Reset current") {
                        if replacementSession == timer.sessionID { model.resetInterval() }
                        self.replacement = nil
                        replacementSession = nil
                    }
                    .buttonStyle(NotchPillButtonStyle())
                    Button("Replace", role: .destructive) {
                        if let replacementSession { model.startQuickTimer(seconds: replacement, replacing: replacementSession) }
                        self.replacement = nil
                        replacementSession = nil
                    }
                    .buttonStyle(NotchPillButtonStyle(prominent: true, tint: JColor.overdue))
                }
            } else if model.hasRestoredLocalState {
                // Narrow enough that six presets fit on one row.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(model.state.settings.presets, id: \.self) { preset in
                        Button { begin(preset * 60) } label: {
                            Text(preset >= 60 && preset % 60 == 0 ? "\(preset / 60)h" : "\(preset)m")
                                .monospacedDigit().lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(NotchPillButtonStyle())
                        .accessibilityLabel("\(preset) minutes")
                        .help("Start a \(preset)-minute timer")
                    }
                }
                durationSlider
                HStack(spacing: 6) {
                    // The slider shows the length, so the buttons stay short enough to sit beside the readout.
                    Button("Start") { startFocus(minutes: focusLength) }
                        .buttonStyle(NotchPillButtonStyle(prominent: true, tint: JColor.focus))
                        .disabled(!active && !model.canStartFocus)
                        .accessibilityLabel("Start focus, \(focusLength) minutes")
                        .help("Start \(focusLength) minutes of focus")
                    Button("Pomodoro", action: startPomodoro)
                        .buttonStyle(NotchPillButtonStyle())
                        .disabled(!model.canStartFocus)
                        .accessibilityLabel("Start Pomodoro, \(pomodoroLength) minute focus")
                        .help("Start a Pomodoro cycle with \(pomodoroLength)-minute focus")
                    Button("Custom…") { showCustom.toggle(); if showCustom { controller.focusInput() } }
                        .buttonStyle(NotchPillButtonStyle())
                }
                if showCustom {
                    HStack(alignment: .bottom) {
                        durationField("Hours", value: $hours, max: 3)
                        durationField("Minutes", value: $minutes, max: 59)
                        durationField("Seconds", value: $seconds, max: 59)
                        Button("Start") { begin(hours * 3600 + minutes * 60 + seconds); showCustom = false }
                            .buttonStyle(NotchPillButtonStyle(prominent: true, tint: JColor.focus))
                            .disabled(!(1...10_800).contains(hours * 3600 + minutes * 60 + seconds))
                    }
                }
            }
            if let error = model.storageError { Text(error).font(JFont.caption).foregroundStyle(.notchSecondary) }
        }.controlSize(.small)
    }

    private var focusLength: Int { sliderMinutes ?? FocusDurationSlider.snap(Double(model.state.settings.focusMinutes)) }
    private var pomodoroLength: Int { sliderMinutes ?? model.state.settings.pomodoroMinutes }

    /// 5 to 180 minutes in 5-minute steps. Arrow keys move it a step when it has keyboard focus.
    private var durationSlider: some View {
        HStack(spacing: JSpace.s) {
            Slider(value: Binding(get: { Double(focusLength) },
                                  set: { sliderMinutes = FocusDurationSlider.snap($0) }),
                   // Snapped in the binding rather than with `step`, which would draw 36 tick marks.
                   in: Double(FocusDurationSlider.range.lowerBound)...Double(FocusDurationSlider.range.upperBound))
                // Arrow keys and VoiceOver move one 5-minute step; without `step` the slider's own increment is
                // smaller than a step and would snap back.
                .onKeyPress(.leftArrow) { nudgeLength(-1); return .handled }
                .onKeyPress(.downArrow) { nudgeLength(-1); return .handled }
                .onKeyPress(.rightArrow) { nudgeLength(1); return .handled }
                .onKeyPress(.upArrow) { nudgeLength(1); return .handled }
                .accessibilityLabel("Focus length")
                .accessibilityValue("\(focusLength) minutes")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: nudgeLength(1)
                    case .decrement: nudgeLength(-1)
                    @unknown default: break
                    }
                }
                // A modest ideal width, so the two-column layout still fits beside the readout.
                .frame(minWidth: 90, idealWidth: 140, maxWidth: .infinity)
            Text("\(focusLength) min").font(JFont.caption.weight(.medium).monospacedDigit()).foregroundStyle(.notchSecondary)
                .frame(width: 50, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(height: 20)
    }

    private func nudgeLength(_ steps: Int) {
        sliderMinutes = FocusDurationSlider.snap(Double(focusLength + steps * FocusDurationSlider.step))
    }

    private func startFocus(minutes: Int) {
        if active {
            begin(minutes * 60)
        } else {
            model.startFocus(minutes: minutes)
        }
    }

    /// Starts Pomodoro. A length moved on the slider becomes the saved Pomodoro focus length first, through the
    /// model's serialized queue, so the cycle and Settings agree.
    private func startPomodoro() {
        if let sliderMinutes, sliderMinutes != model.state.settings.pomodoroMinutes {
            model.setSetting(\.pomodoroFocusMinutes, to: sliderMinutes)
        }
        model.startPomodoro()
    }

    private func durationField(_ name: String, value: Binding<Int>, max maximum: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(JFont.caption).foregroundStyle(.notchSecondary)
            TextField(name, value: value, format: .number).labelsHidden()
                .onChange(of: value.wrappedValue) { _, amount in value.wrappedValue = min(maximum, max(0, amount)) }
        }
    }

    private func begin(_ duration: Int) {
        if active {
            replacement = duration
            replacementSession = timer.sessionID
        } else {
            model.startQuickTimer(seconds: duration)
        }
    }
}

/// Pomodoro rounds as small dots in the focus color: filled when done, ringed when current. VoiceOver reads the
/// round as text.
private struct NotchRoundDots: View {
    let dots: [NotchAgenda.RoundDot]
    let round: Int
    let total: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(dots.indices, id: \.self) { index in
                switch dots[index] {
                case .done: Circle().fill(JColor.focus)
                case .current: Circle().strokeBorder(JColor.focus, lineWidth: 1.5)
                case .upcoming: Circle().fill(.notchHairline)
                }
            }
            .frame(width: 6, height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Round \(round) of \(total)")
    }
}

/// The idle insights row: seven small bars for this week with today highlighted, the streak, and today against the
/// daily goal. Data comes from ``FocusTools/loadInsights(_:)``, loaded when the module appears.
private struct NotchFocusInsightsRow: View {
    let insights: FocusToolsInsights?
    let progress: FocusGoalProgress?
    let goal: Int?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: JSpace.m) {
            if let insights {
                bars(insights.chart)
                streak(insights.streak)
                Spacer(minLength: 0)
                today(insights.chart)
            } else {
                Text("This week’s focus appears here.").font(JFont.caption).foregroundStyle(.notchSecondary)
                Spacer(minLength: 0)
            }
        }
        .frame(height: NotchFocusToolsLayout.insightsHeight - JSpace.s)
    }

    private func bars(_ chart: FocusMiniChart) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(chart.bars) { bar in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color(bar))
                        .frame(width: 7, height: max(2, 18 * bar.fraction))
                        .frame(height: 18, alignment: .bottom)
                    // Today is marked by shape as well as color.
                    Circle().fill(bar.isToday ? JColor.focus : .clear).frame(width: 3, height: 3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus this week")
        .accessibilityValue("\(spoken(chart.weekSeconds)) this week, \(spoken(chart.todaySeconds)) today")
    }

    private func color(_ bar: FocusMiniChart.Bar) -> Color {
        if bar.isFuture { return Color.gray.opacity(contrast == .increased ? 0.45 : 0.25) }
        if bar.isToday { return JColor.focus }
        if bar.metGoal == true { return JColor.streak.opacity(contrast == .increased ? 1 : 0.8) }
        return JColor.focus.opacity(contrast == .increased ? 0.75 : 0.45)
    }

    private func streak(_ streak: FocusStreak) -> some View {
        let days = streak.reachedWindowStart ? "\(streak.days)+" : "\(streak.days)"
        return Label(streak.days == 1 ? "1-day streak" : "\(days)-day streak", systemImage: "flame")
            .font(JFont.caption.weight(.semibold))
            .foregroundStyle(streak.days > 0 ? AnyShapeStyle(JColor.streak) : AnyShapeStyle(NotchTone.notchSecondary))
            .lineLimit(1)
            .accessibilityLabel(streak.days == 1 ? "1-day focus streak" : "\(days)-day focus streak")
    }

    @ViewBuilder private func today(_ chart: FocusMiniChart) -> some View {
        if let progress, goal != nil {
            VStack(alignment: .trailing, spacing: 3) {
                Text(progress.met ? "Goal met today"
                     : "\(FocusAnalytics.durationText(progress.focusedSeconds)) of \(FocusAnalytics.durationText(progress.goalSeconds))")
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).lineLimit(1)
                JPhaseProgress(fraction: progress.fraction, color: progress.met ? JColor.complete : JColor.focus, height: 4)
                    .frame(width: 96)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(progress.met ? "Daily goal met"
                                : "\(spoken(progress.focusedSeconds)) of \(spoken(progress.goalSeconds)) goal today")
        } else {
            Text("\(FocusAnalytics.durationText(chart.todaySeconds)) today")
                .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).lineLimit(1)
        }
    }

    private func spoken(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds / 60) * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}
