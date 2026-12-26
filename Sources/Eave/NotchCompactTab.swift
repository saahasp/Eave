import AppKit
import EaveDomain
import SwiftUI

// Owner: live activities stream (Eave 2.6 · Notch Platform). The closed tab beside the housing: the completion cue,
// up to two live activities from `NotchActivityCenter` with a "+N" badge for the rest, the opt-in calendar preview,
// then the task badge (ADR 0017). Hovering an activity with inline controls expands it into them.
//
// On the island (ADR 0022) the same content splits into a left and a right ear around the housing, laid out by
// `NotchIslandLayout`; see `island(on:now:)`. The side tab (`.left`, `.right`) and the floating tab (`.detached`) keep
// the 2.6 layout below.

struct NotchCompactTab: View {
    let controller: NotchController
    let google: GoogleConnections
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The activity under the pointer, by key. Only activities with inline controls expand.
    @State private var hovered: String?

    /// `hovered` starts the tab with that activity's controls showing, for render gallery surfaces.
    init(controller: NotchController, google: GoogleConnections, hovered: String? = nil) {
        self.controller = controller
        self.google = google
        _hovered = State(initialValue: hovered)
    }

    private var model: ProductivityModel { controller.model }
    private var timer: FocusTimer { model.state.timer }
    private var motionEnabled: Bool { !reduceMotion && controller.settings.animated }
    private var attached: Bool { controller.presentation.attachment != .detached }
    /// The tab's outer edge, away from the housing, where the "+N" badge sits.
    private var outerIsLeading: Bool { controller.presentation.attachment == .left }

    private var enabledTaskLists: [GoogleSnapshot.TaskList]? {
        google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let day = GoogleDay(context.date, in: .autoupdatingCurrent)
            if controller.presentation.attachment == .island {
                // A peek (ADR 0023) briefly takes the ears; the island's spring morphs the width both ways.
                if let shown = controller.activities.peeks.current {
                    peekIsland(shown)
                        .transition(.opacity.animation(motionEnabled ? .easeOut(duration: 0.18) : nil))
                } else {
                    island(on: day, now: context.date)
                        .transition(.opacity.animation(motionEnabled ? .easeOut(duration: 0.18) : nil))
                }
            } else {
                compact(on: day, now: context.date)
            }
        }
        .onHover { inside in if !inside { hovered = nil } }
    }

    /// The hovered activity and the controls that fit beside it, while the panel is closed and the setting is on.
    private func hoverExpansion(_ layout: NotchCompactLayout) -> (activity: NotchActivity, hover: NotchActivityLayout.Hover)? {
        guard controller.settings.activity.inlineControls, controller.presentation.module == nil,
              case .activities = layout.selection.tab,
              let activity = layout.activities.first(where: { $0.key == hovered }), !activity.actions.isEmpty else { return nil }
        let hover = NotchActivityLayout.hover(activity.width, controls: activity.actions.map(\.width),
                                              maximumWidth: controller.presentation.compactMaximumWidth)
        return hover.controls > 0 ? (activity, hover) : nil
    }

    private func compact(on day: GoogleDay, now: Date) -> some View {
        let cue = controller.presentation.module == nil ? model.completionCue : nil
        let showsTimer = controller.showsCompactTimer()
        var event: CalendarOccurrence?
        let layout = controller.activities.compactLayout(
            at: now, cue: cue != nil, cuePending: model.completionCue != nil,
            preview: {
                event = upcoming.first
                return event != nil
            },
            previewReserved: controller.settings.compactCalendar, maximumWidth: controller.presentation.compactMaximumWidth
        )
        let expansion = hoverExpansion(layout)
        let displayed = expansion.map { [$0.activity] } ?? layout.activities
        // The hovered tab never narrows, so its outer edge can't slip out from under the pointer and end the hover.
        let strip = NotchCompactStrip(
            width: max(expansion?.hover.width ?? 0, layout.selection.width),
            detachedWidth: max(expansion?.hover.detachedWidth ?? 0, layout.selection.detachedWidth),
            showsTimer: cue != nil ? showsTimer
                : displayed.contains { $0.source == "eave.timer" && $0.id == TimerActivityProvider.digitsID },
            holdsHover: expansion != nil
        )
        return Group {
            switch layout.selection.tab {
            case .cue:
                if let cue {
                    tabButton(value: cue.title, action: controller.toggle) { cueContent(cue, showsTimer: showsTimer) }
                }
            case .activities:
                if let expansion {
                    expanded(expansion.activity, controls: Array(expansion.activity.actions.prefix(expansion.hover.controls)))
                } else {
                    activityStrip(layout.activities,
                                  overflow: layout.selection.showsOverflow ? layout.selection.overflow : nil)
                }
            case .preview:
                tabButton(value: event?.event.title ?? "", action: controller.toggle) {
                    HStack(spacing: attached ? 5 : 8) {
                        if let event {
                            Image(systemName: "calendar").foregroundStyle(JColor.accent)
                            Text(event.event.title).lineLimit(1)
                        }
                    }
                }
            case .idle:
                let badge = NotchTaskBadge(lists: enabledTaskLists, today: day)
                tabButton(value: badge.accessibilityValue, padding: attached ? 3 : 10, action: controller.toggle) {
                    HStack(spacing: attached ? 5 : 8) { compactTaskBadge(badge) }
                }
            }
        }
        .animation(motionEnabled ? .smooth(duration: 0.25) : nil, value: displayed.map(\.key))
        .onChange(of: strip, initial: true) { _, strip in controller.reportCompactStrip(strip) }
    }

    /// One or two activities side by side, each in proportion to the width it asked for, and the "+N" badge at the
    /// outer edge when more are waiting. A lone activity without a badge is the whole tab, as in 2.5.
    @ViewBuilder private func activityStrip(_ activities: [NotchActivity], overflow: Int?) -> some View {
        if activities.count == 1, overflow == nil, let activity = activities.first {
            region(activity, single: true)
        } else {
            GeometryReader { proxy in
                let badge = overflow == nil ? 0 : NotchActivityLayout.overflowBadgeWidth
                let available = max(0, proxy.size.width - badge)
                let total = max(1, activities.reduce(0) { $0 + $1.width.rawValue })
                HStack(spacing: 0) {
                    if let overflow, outerIsLeading { overflowBadge(overflow) }
                    ForEach(Array(activities.enumerated()), id: \.element.key) { index, activity in
                        region(activity, single: false)
                            .frame(width: available * activity.width.rawValue / total)
                            .overlay(alignment: .leading) {
                                // A hairline between neighbours, so two activities read as two.
                                if index > 0 {
                                    Capsule().fill(.white.opacity(0.18)).frame(width: 1, height: 14)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                    if let overflow, !outerIsLeading { overflowBadge(overflow) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Eave notch")
        }
    }

    /// One activity's clickable region. Clicking opens its module; VoiceOver offers its inline controls as actions.
    private func region(_ activity: NotchActivity, single: Bool) -> some View {
        tabButton(label: single ? "Eave notch" : activity.accessibilityLabel, value: single ? activity.accessibilityLabel : nil,
                  action: { controller.activate(activity) }) {
            NotchActivityView(activity: activity, attached: attached)
                .id(activity.key)
                .transition(JMotion.replace(!motionEnabled))
        }
        .accessibilityActions {
            ForEach(activity.actions) { action in Button(action.title, action: action.perform) }
        }
        .onHover { inside in if inside { hovered = activity.key } }
    }

    /// The hovered activity with its inline controls beside it.
    private func expanded(_ activity: NotchActivity, controls: [NotchActivity.Action]) -> some View {
        HStack(spacing: 0) {
            region(activity, single: false)
            HStack(spacing: 0) {
                ForEach(controls) { action in NotchInlineControl(action: action) }
            }
            .padding(.trailing, attached ? 0 : JSpace.s)
            .transition(JMotion.replace(!motionEnabled))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Eave notch")
    }

    private func overflowBadge(_ count: Int, width: CGFloat = NotchActivityLayout.overflowBadgeWidth) -> some View {
        Button(action: controller.toggle) {
            Text("+\(count)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.overflowLabel(count))
        .help(Self.overflowLabel(count))
    }

    private static func overflowLabel(_ count: Int) -> String {
        count == 1 ? "1 more activity" : "\(count) more activities"
    }

    /// One clickable region of the tab. A lone region is the whole tab, labelled "Eave notch" with its state as the
    /// value; side-by-side activities are each labelled by their own state.
    private func tabButton<Content: View>(label: String = "Eave notch", value: String? = nil, padding: CGFloat? = nil,
                                          action: @escaping () -> Void,
                                          @ViewBuilder content: () -> Content) -> some View {
        let cue = controller.presentation.module == nil ? model.completionCue : nil
        return Button(action: action) {
            content()
                .font(.callout.weight(.semibold))
                .padding(.horizontal, padding ?? (attached ? 7 : 10))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if let cue {
                        NotchCompletionHighlight(color: timer.accent, animated: controller.settings.animated)
                            .id(cue.id).transition(.opacity)
                    }
                }
                .animation(motionEnabled ? .easeOut(duration: 0.23) : nil, value: cue?.id)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
    }

    private func cueContent(_ cue: FocusCompletionCue, showsTimer: Bool) -> some View {
        let waiting = timer.phase == .completed && controller.settings.compactTimer
        return VStack(spacing: 0) {
            Text(waiting ? timer.headline : cue.title).font(.system(size: showsTimer ? 10 : 12, weight: .bold))
            if showsTimer { CompactFocusDigits(model: model, showsProgress: false) }
        }
        .foregroundStyle(.white)
        .fixedSize()
        .transition(.opacity)
    }

    @ViewBuilder private func compactTaskBadge(_ badge: NotchTaskBadge) -> some View {
        switch badge {
        case .unavailable:
            // Task data isn't available yet: a neutral list symbol rather than a letter.
            Image(systemName: "checklist").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        case .openToday(0):
            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(JColor.accent)
        case let .openToday(count):
            Text(count > 999 ? "999+" : count.formatted())
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(JColor.accent)
        }
        if !attached { Text(badge.accessibilityValue).lineLimit(1).foregroundStyle(.secondary) }
    }

    // MARK: Island (ADR 0022)

    /// The hovered island: its primary activity's inline controls that fit in the right ear. Hovering anywhere on the
    /// island expands the primary activity, since it owns both ears; the second activity's glyph and the "+N" badge
    /// step aside meanwhile.
    private func islandHoverExpansion(_ layout: NotchIslandCompact) -> NotchIslandLayout.Hover? {
        guard controller.settings.activity.inlineControls, controller.presentation.module == nil,
              case .activities = layout.tab, let primary = layout.primary, primary.key == hovered,
              !primary.actions.isEmpty else { return nil }
        let hover = NotchIslandLayout.hover(primary.islandItem, resting: layout.selection.ears,
                                            controls: primary.actions.map(\.width),
                                            maximumEar: controller.presentation.compactMaximumWidth)
        return hover.controls > 0 ? hover : nil
    }

    /// The closed island: the left ear, the housing with nothing drawn behind the camera, and the right ear. The
    /// hosting window is symmetric about the housing: each side spans the housing's half, a margin, the wider ear and
    /// the concave shoulder (`NotchGeometry`). The housing between the ears is a flexible gap,
    /// and AppKit draws the black shape; this view fills it. Each ear's content sits at its outer edge, so it follows
    /// the window's edges while the island morphs. Ear widths come from `NotchIslandLayout`, never from measuring.
    private func island(on day: GoogleDay, now: Date) -> some View {
        let presentation = controller.presentation
        let maximumEar = presentation.compactMaximumWidth
        // The closed island is hidden while the open one shows, so it keeps the cue's ears then: the shape the open
        // island grows from and closes back to stays the same, instead of widening once the close finishes.
        let cue = model.completionCue
        let showsTimer = controller.showsCompactTimer()
        var event: CalendarOccurrence?
        let layout = controller.activities.islandLayout(
            at: now, cue: cue != nil, cuePending: model.completionCue != nil,
            preview: {
                event = upcoming.first
                return event != nil
            },
            previewReserved: controller.settings.compactCalendar, maximumEar: maximumEar
        )
        let expansion = islandHoverExpansion(layout)
        let ears: NotchIslandLayout.Ears = switch layout.tab {
        case .cue: cue == nil ? .hidden : NotchIslandLayout.single(.wide, maximumEar: maximumEar)
        case .preview: event == nil ? .hidden : NotchIslandLayout.single(.wide, maximumEar: maximumEar)
        case .activities: expansion?.ears ?? layout.selection.ears
        // Nothing live: the island hides in the hardware. The task badge stays the island's VoiceOver value.
        case .idle: .hidden
        }
        let primary = layout.primary
        let secondary = expansion == nil ? layout.secondary : nil
        let controls = Array(primary?.actions.prefix(expansion?.controls ?? 0) ?? [])
        let overflow = expansion == nil && layout.selection.showsOverflow ? layout.selection.overflow : nil
        // Only the primary activity's value is drawn, so only a primary timer needs the display clock.
        let showsDigits = primary.map { $0.source == "eave.timer" && $0.id == TimerActivityProvider.digitsID } ?? false
        let strip = NotchCompactStrip(
            width: ears.islandWidth(housing: presentation.housingWidth),
            detachedWidth: layout.detachedWidth,
            showsTimer: cue != nil ? showsTimer : showsDigits,
            holdsHover: expansion != nil,
            leadingWidth: ears.leading,
            trailingWidth: ears.trailing
        )
        let open: () -> Void = if let primary { { controller.activate(primary) } } else { controller.toggle }
        let keys = [primary?.key ?? "", secondary?.key ?? "", "\(controls.count)", "\(overflow ?? 0)"]
        return ZStack {
            // The whole island, the housing included: a click opens the primary activity's module, or the panel.
            Button(action: open) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
            HStack(spacing: 0) {
                islandEar(.leading, width: ears.leading, highlighted: cue != nil, keys: keys) {
                    switch layout.tab {
                    case .cue:
                        islandButton(action: controller.toggle) {
                            Image(systemName: timer.symbol).foregroundStyle(timer.accent)
                        }
                    case .preview:
                        if event != nil {
                            islandButton(action: controller.toggle) {
                                Image(systemName: "calendar").foregroundStyle(JColor.accent)
                            }
                        }
                    case .activities:
                        // Content hugs the housing, so the primary sits innermost and the second activity outward of it.
                        if let secondary, secondary.island == .split {
                            islandButton(help: secondary.accessibilityLabel, action: { controller.activate(secondary) }) {
                                islandSlot(secondary.leading, key: secondary.key + "#leading")
                            }
                        }
                        if let primary, primary.island == .split {
                            islandButton(action: open) {
                                let focusTimer = primary.key == TimerActivityProvider.islandKey
                                islandSlot(primary.leading, key: primary.key + "#leading")
                                    .scaleEffect(primary.progress != nil || focusTimer ? 0.62 : 1)
                                    .overlay {
                                        if focusTimer {
                                            CompactFocusRing(model: model)
                                        } else if let progress = primary.progress {
                                            NotchIslandRing(progress: progress,
                                                            tint: primary.progressTint ?? JColor.accent)
                                        }
                                    }
                            }
                        }
                    case .idle:
                        EmptyView()
                    }
                }
                // The housing and its margins: nothing draws behind the camera. A fixed gap, so each ear's content
                // stays against the housing however much wider the symmetric island makes the narrower ear.
                Color.clear.frame(width: controller.presentation.housingWidth + 2 * NotchGeometry.islandMargin)
                islandEar(.trailing, width: ears.trailing, highlighted: cue != nil, keys: keys) {
                    switch layout.tab {
                    case .cue:
                        if let cue {
                            islandButton(action: controller.toggle) { islandCue(cue, showsTimer: showsTimer) }
                        }
                    case .preview:
                        if let event {
                            islandButton(action: controller.toggle) {
                                // Privacy mode (ADR 0024) hides the event's title on the closed island too.
                                Text(controller.presentation.privacyActive ? "Event" : event.event.title).lineLimit(1)
                            }
                        }
                    case .activities:
                        // From the housing outward: the primary's value, a trailing second activity (the camera or
                        // microphone indicator), the primary's inline controls while hovered, then the "+N" badge.
                        if let primary, primary.island == .trailing || primary.trailing != nil {
                            islandButton(action: open) { islandValue(primary) }
                        }
                        if let secondary, secondary.island == .trailing {
                            islandButton(help: secondary.accessibilityLabel, action: { controller.activate(secondary) }) {
                                islandIndicator(secondary)
                            }
                        }
                        ForEach(controls) { action in NotchInlineControl(action: action) }
                        if let overflow { overflowBadge(overflow, width: NotchIslandLayout.overflowBadgeWidth) }
                    case .idle:
                        EmptyView()
                    }
                }
            }
            // The geometry (ADR 0022) keeps the island symmetric about the housing and adds the concave shoulders
            // outside the ears, so the ears start inside them. The narrower ear keeps its content at its outer edge.
            .padding(.horizontal, NotchGeometry.islandShoulder)
        }
        .onHover { inside in hovered = inside ? primary?.key : nil }
        // One element for the ear pair, so VoiceOver reads the island as one control with every activity on it.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Eave notch")
        .accessibilityValue(islandAccessibilityValue(layout, cue: cue, event: event, day: day))
        .accessibilityAction(.default, open)
        .accessibilityActions {
            if let primary {
                ForEach(primary.actions) { action in Button(action.title, action: action.perform) }
            }
            if let other = layout.secondary {
                Button(other.accessibilityLabel) { controller.activate(other) }
            }
            if layout.selection.overflow > 0 {
                Button(Self.overflowLabel(layout.selection.overflow), action: controller.toggle)
            }
        }
        .onChange(of: strip, initial: true) { _, strip in controller.reportCompactStrip(strip) }
    }

    /// A peek on the closed island (ADR 0023): its glyph in the left ear, its label and text in the right ear, both
    /// against the housing. While privacy mode is on only the glyph and a generic label show. A click opens the
    /// peek's module, which ends the peek; hovering opens the panel as usual.
    private func peekIsland(_ shown: NotchPeekCenter.Shown) -> some View {
        let presentation = controller.presentation
        let peek = shown.peek
        let privacy = presentation.privacyActive
        let layout = peek.layout(privacy: privacy, maximumEar: presentation.compactMaximumWidth)
        let ears = layout.ears
        let strip = NotchCompactStrip(
            width: ears.islandWidth(housing: presentation.housingWidth),
            detachedWidth: NotchActivityLayout.detachedWidth, showsTimer: false,
            leadingWidth: ears.leading, trailingWidth: ears.trailing
        )
        let peeks = controller.activities.peeks
        let open: () -> Void = {
            if let activity = peeks.activity { controller.activate(activity) } else { controller.toggle() }
            peeks.dismiss()
        }
        let keys = [peek.id]
        return ZStack {
            Button(action: open) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
            HStack(spacing: 0) {
                islandEar(.leading, width: ears.leading, highlighted: false, keys: keys) {
                    islandButton(action: open) {
                        islandSlot(peek.shownGlyph(privacy: privacy), key: peek.id + "#glyph")
                    }
                }
                Color.clear.frame(width: presentation.housingWidth + 2 * NotchGeometry.islandMargin)
                islandEar(.trailing, width: ears.trailing, highlighted: false, keys: keys) {
                    islandButton(action: open) {
                        NotchPeekValue(peek: peek, layout: layout, privacy: privacy,
                                       scrolls: NotchPeekCenter.scrolls(controller.context))
                            .id(peek.id + "#value")
                            .transition(JMotion.replace(!motionEnabled))
                    }
                }
            }
            .padding(.horizontal, NotchGeometry.islandShoulder)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Eave notch")
        .accessibilityValue(peek.shownSpoken(privacy: privacy))
        .accessibilityAction(.default, open)
        .onChange(of: strip, initial: true) { _, strip in controller.reportCompactStrip(strip) }
    }

    /// The labels of everything on the island, primary first, then how many more are waiting.
    private func islandAccessibilityValue(_ layout: NotchIslandCompact, cue: FocusCompletionCue?,
                                          event: CalendarOccurrence?, day: GoogleDay) -> String {
        switch layout.tab {
        case .cue:
            return cue?.title ?? ""
        case .preview:
            return event?.event.title ?? ""
        case .activities:
            let overflow = layout.selection.overflow > 0 ? Self.overflowLabel(layout.selection.overflow) : nil
            return [layout.primary?.accessibilityLabel, layout.secondary?.accessibilityLabel, overflow]
                .compactMap { $0 }.joined(separator: ", ")
        case .idle:
            return NotchTaskBadge(lists: enabledTaskLists, today: day).accessibilityValue
        }
    }

    /// One ear: content against the housing, like a Dynamic Island's, with room toward the outer rounded corner,
    /// vertically centered in the menu-bar-height island. The island's transition fades the ears toward the housing as
    /// it opens (NotchIsland.swift).
    private func islandEar<Content: View>(_ edge: HorizontalEdge, width: CGFloat, highlighted: Bool, keys: [String],
                                          @ViewBuilder content: () -> Content) -> some View {
        let leading = edge == .leading
        return HStack(spacing: NotchIslandLayout.gap) { content() }
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .environment(\.notchIslandGlyph, NotchIslandLayout.glyphWidth)
            .animation(motionEnabled ? .smooth(duration: 0.25) : nil, value: keys)
            .padding(.leading, leading ? NotchIslandLayout.outerInset : NotchIslandLayout.innerInset)
            .padding(.trailing, leading ? NotchIslandLayout.innerInset : NotchIslandLayout.outerInset)
            .frame(width: width, alignment: leading ? .trailing : .leading)
            .frame(maxHeight: .infinity)
            .background {
                if highlighted, width > 0, let cue = model.completionCue {
                    NotchCompletionHighlight(color: timer.accent, animated: controller.settings.animated)
                        .padding(.vertical, 4).padding(.horizontal, 3)
                        .id(cue.id).transition(.opacity)
                }
            }
            .animation(motionEnabled ? .easeOut(duration: 0.23) : nil, value: model.completionCue?.id)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: leading ? .trailing : .leading)
            // Nothing spills past the ear onto the housing.
            .clipped()
    }

    /// One clickable piece of an ear. Pieces are siblings, never nested, so the second activity and the inline
    /// controls keep their own clicks; the island's background button takes the rest.
    private func islandButton<Content: View>(help: String? = nil, action: @escaping () -> Void,
                                             @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
    }

    private func islandSlot(_ content: NotchActivity.Content, key: String) -> some View {
        NotchActivitySlot(content: content)
            .id(key)
            .transition(JMotion.replace(!motionEnabled))
    }

    /// The primary activity's right ear: its value, falling back to its shorter form, with the progress line; or both
    /// glyphs of a trailing activity.
    @ViewBuilder private func islandValue(_ activity: NotchActivity) -> some View {
        if activity.island == .trailing {
            islandIndicator(activity)
        } else if let trailing = activity.trailing {
            let value = ViewThatFits(in: .horizontal) {
                NotchActivitySlot(content: trailing)
                if let short = activity.compactTrailing { NotchActivitySlot(content: short) }
            }
            // The ring around the left glyph shows progress, so the value takes the activity's color instead of a line.
            .foregroundStyle(activity.progress != nil ? (activity.progressTint ?? JColor.accent) : .white)
            .id(activity.key + "#trailing")
            .transition(JMotion.replace(!motionEnabled))
            switch activity.style {
            case .standard: value
            case .headline: value.font(.caption.weight(.bold))
            }
        }
    }

    /// A trailing activity's glyphs side by side, such as the camera and microphone in use.
    private func islandIndicator(_ activity: NotchActivity) -> some View {
        HStack(spacing: NotchIslandLayout.gap) {
            NotchActivitySlot(content: activity.leading)
            if let trailing = activity.trailing { NotchActivitySlot(content: trailing) }
        }
        .id(activity.key + "#indicator")
        .transition(JMotion.replace(!motionEnabled))
    }

    /// The completion cue's right ear: the headline, with the digits beneath it while the timer shows.
    private func islandCue(_ cue: FocusCompletionCue, showsTimer: Bool) -> some View {
        let waiting = timer.phase == .completed && controller.settings.compactTimer
        return VStack(alignment: .trailing, spacing: 0) {
            Text(waiting ? timer.headline : cue.title)
                .font(.system(size: showsTimer ? 10 : 12, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.8)
            if showsTimer { CompactFocusDigits(model: model, showsProgress: false) }
        }
        .foregroundStyle(.white)
        .transition(.opacity)
    }

    private var upcoming: [CalendarOccurrence] {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        return (0...2).flatMap { offset -> [CalendarOccurrence] in
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return [] }
            let events = CalendarOccurrence.on(date, in: google.calendarProjection(on: GoogleDay(date, in: calendar.timeZone)),
                                               calendar: calendar)
            return events.filter {
                if case .timed(_, let end, _) = $0.event.timing { return end >= now }
                return true
            }
        }.reduce(into: [CalendarOccurrence]()) { result, event in
            if !result.contains(where: { $0.id == event.id }) { result.append(event) }
        }
    }
}

/// One activity's compact content: leading, trailing, the floating-tab detail and an optional progress line.
struct NotchActivityView: View {
    let activity: NotchActivity
    let attached: Bool

    var body: some View {
        // The full form when it fits its share of the tab, then without the floating-tab detail, then the provider's
        // shorter trailing form, so side-by-side activities never truncate mid-word. Without a shorter form the last
        // option shrinks to 80 % and then truncates, as in 2.5.
        let content = ViewThatFits(in: .horizontal) {
            row(activity.trailing, showsDetail: !attached)
            if !attached, activity.detail != nil { row(activity.trailing, showsDetail: false) }
            if let short = activity.compactTrailing { row(short, showsDetail: false) }
        }
        .overlay(alignment: .bottom) {
            if let progress = activity.progress {
                NotchActivityProgress(progress: progress, tint: activity.progressTint ?? JColor.accent)
            }
        }
        switch activity.style {
        case .standard: content
        case .headline: content.font(.caption.weight(.bold))
        }
    }

    private func row(_ trailing: NotchActivity.Content?, showsDetail: Bool) -> some View {
        let gap: CGFloat = if case .badge = activity.leading { JSpace.xs } else { attached ? 5 : 8 }
        return HStack(spacing: gap) {
            NotchActivitySlot(content: activity.leading)
            if let trailing { NotchActivitySlot(content: trailing) }
            if showsDetail, let detail = activity.detail {
                Text(detail).lineLimit(1).foregroundStyle(.secondary)
            }
        }
    }
}

/// One compact content slot, shared by the side tab and the island's ears.
struct NotchActivitySlot: View {
    let content: NotchActivity.Content
    /// Set inside the closed island: glyphs, artwork and icons fill a square this size, and text is bold menu-bar
    /// size, so each ear reads at a glance like a Dynamic Island's.
    @Environment(\.notchIslandGlyph) private var islandGlyph

    var body: some View {
        switch content {
        case let .symbol(name, tint):
            if let islandGlyph {
                Image(systemName: name).font(.system(size: islandGlyph * 0.68, weight: .semibold))
                    .foregroundStyle(tint ?? .primary).frame(width: islandGlyph, height: islandGlyph)
            } else {
                Image(systemName: name).foregroundStyle(tint ?? .primary)
            }
        case let .badge(name, tint):
            Image(systemName: name).font(.system(size: 9, weight: .bold)).foregroundStyle(tint ?? .primary)
        case let .text(text, tint):
            let label = Text(text).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .font(islandGlyph != nil ? .system(size: 13, weight: .semibold) : nil)
            // Untinted text inherits the surrounding style, so an island ear can color a timer's digits.
            if let tint { label.foregroundStyle(tint) } else { label }
        case let .image(image):
            let side = islandGlyph ?? 16
            Image(decorative: image, scale: 1).resizable().scaledToFill()
                .frame(width: side, height: side).clipShape(.rect(cornerRadius: islandGlyph != nil ? 5 : 3))
        case let .appIcon(bundleID):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let side = islandGlyph ?? 16
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: side, height: side)
            }
        case let .live(content):
            content.render()
        }
    }
}

/// A 2-point progress line under an activity's content.
struct NotchActivityProgress: View {
    let progress: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.25))
                Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, progress)))
            }
        }
        .frame(height: 2)
        .offset(y: 4)
        .accessibilityHidden(true)
    }
}

/// The closed tab's digits and progress line: the only part of the tab that observes the once-a-second clock.
struct CompactFocusDigits: View {
    let model: ProductivityModel
    let showsProgress: Bool
    @Environment(\.notchIslandGlyph) private var islandGlyph

    var body: some View {
        let timer = model.state.timer
        let remaining = model.liveRemainingSeconds ?? model.remainingSeconds
        if islandGlyph != nil {
            // In the island the ring around the icon shows progress, so the digits stand alone in the phase color.
            Text(focusClockText(remaining))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(timer.phaseColor)
                .opacity(timer.phase == .paused ? 0.6 : 1)
                .fixedSize()
        } else {
            digits(timer: timer, remaining: remaining)
        }
    }

    @ViewBuilder private func digits(timer: FocusTimer, remaining: Int) -> some View {
        Text(focusClockText(remaining))
            .font(.system(.callout, design: .monospaced, weight: .semibold))
            .fixedSize()
            .overlay(alignment: .bottom) {
                if showsProgress {
                    // A 2-point line under the digits in the phase color. It changes only with the digits and never
                    // animates. It sits inside the tab's own frame, beside the housing.
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(timer.phaseColor.opacity(0.25))
                            Capsule().fill(timer.phaseColor)
                                .frame(width: proxy.size.width * NotchAgenda.progress(duration: timer.duration,
                                                                                      remaining: remaining))
                        }
                    }
                    .frame(height: 2)
                    .opacity(timer.phase == .paused ? 0.55 : 1)
                    .offset(y: 4)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// One inline control on the hovered tab: a symbol, or a symbol and a short label on the accent for Join.
struct NotchInlineControl: View {
    let action: NotchActivity.Action
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        Button(action: action.perform) {
            Group {
                if let label = action.label {
                    Label(label, systemImage: action.symbol).labelStyle(.titleAndIcon)
                } else {
                    Image(systemName: action.symbol)
                }
            }
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(action.prominent ? Color.white : Color.primary)
            .frame(width: action.width.rawValue - JSpace.xs, height: 22)
            .background {
                Capsule().fill(action.prominent ? JColor.accent.opacity(hovered ? 1 : 0.85)
                                                : Color.white.opacity(hovered ? 0.24 : 0.13))
            }
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 1) }
            }
            .frame(width: action.width.rawValue)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(action.title)
        .help(action.title)
    }
}

extension EnvironmentValues {
    /// The closed island's glyph square (ADR 0022), nil outside it.
    @Entry var notchIslandGlyph: CGFloat?
}

/// A progress ring around an island glyph, like the timer's in a Dynamic Island.
struct NotchIslandRing: View {
    let progress: Double
    let tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 2.2)
            Circle().trim(from: 0, to: min(1, max(0, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(1.1)
        .accessibilityHidden(true)
    }
}

/// The focus timer's ring around its island icon, in the phase color. Like ``CompactFocusDigits`` it alone observes
/// the once-a-second value.
struct CompactFocusRing: View {
    let model: ProductivityModel

    var body: some View {
        let timer = model.state.timer
        let remaining = model.liveRemainingSeconds ?? model.remainingSeconds
        NotchIslandRing(progress: NotchAgenda.progress(duration: timer.duration, remaining: remaining),
                        tint: timer.phaseColor)
            .opacity(timer.phase == .paused ? 0.6 : 1)
    }
}
