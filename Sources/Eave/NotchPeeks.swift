import AppKit
import EaveDomain
import Observation
import SwiftUI

// Owner: peeks (ADR 0023). A peek briefly widens the closed island for an event: a glyph in the left ear, a short
// label and text in the right ear, for a few seconds. `NotchPeekCenter` runs the pure `NotchPeekQueue` on the clock,
// starts the sources in NotchPeekSources.swift while their settings are on, and announces each peek to VoiceOver.
// The closed tab (NotchCompactTab.swift) draws the current peek in place of its activities.

/// One event for the closed island.
struct NotchPeekEvent: Identifiable, Sendable {
    /// Identifies the event, such as "meeting/<occurrence>#now". Repeats within `dedupeWindow` are dropped.
    let id: String
    let kind: NotchPeekKind
    /// The left ear: a symbol, artwork or app icon.
    var glyph: NotchActivity.Content
    /// Replaces `glyph` while privacy mode is on, when the glyph itself identifies something (album art).
    var privateGlyph: NotchActivity.Content?
    /// Short and generic, such as "Now", "Done" or "Offline". Shown in the glyph's tint.
    var label: String?
    /// Replaces `label` while privacy mode is on, such as "Headphones" for a device peek whose label is empty.
    var privateLabel: String?
    var tint: Color?
    /// The name: the task, event, track, project or device. Hidden while privacy mode is on.
    var text: String?
    /// What VoiceOver announces, and the island's value while it shows.
    var spoken: String
    /// The announcement while privacy mode is on: no names.
    var privateSpoken: String
    /// The module a click opens.
    var module: NotchModule?
    var priority: NotchPeekPriority?
    var coalescingKey: String?
    var dedupeWindow: TimeInterval = 0

    func shownGlyph(privacy: Bool) -> NotchActivity.Content { privacy ? privateGlyph ?? glyph : glyph }
    func shownLabel(privacy: Bool) -> String? { privacy ? privateLabel ?? label : label }
    func shownText(privacy: Bool) -> String? { privacy ? nil : text }
    func shownSpoken(privacy: Bool) -> String { privacy ? privateSpoken : spoken }

    /// The island layout for this peek, from font metrics.
    @MainActor func layout(privacy: Bool, maximumEar: CGFloat) -> NotchIslandLayout.Peek {
        NotchIslandLayout.peek(labelWidth: NotchPeekMetrics.width(shownLabel(privacy: privacy)),
                               textWidth: NotchPeekMetrics.width(shownText(privacy: privacy)), maximumEar: maximumEar)
    }
}

/// The island's peek font, measured with AppKit so the layout never depends on rendered views.
@MainActor
enum NotchPeekMetrics {
    static let size: CGFloat = 13
    static let font = NSFont.systemFont(ofSize: size, weight: .semibold)

    static func width(_ text: String?) -> CGFloat {
        guard let text, !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }
}

/// How a source posts a peek. The center posts it on the next main-actor turn, outside the source's observation.
typealias NotchPeekPost = @MainActor @Sendable (NotchPeekEvent) -> Void

/// Starts and stops one kind of peek. Sources hold their inputs weakly where they are long-lived, start system
/// observers only in `start`, and post through the closure.
@MainActor
protocol NotchPeekSource: AnyObject {
    var kind: NotchPeekKind { get }
    func start(post: @escaping NotchPeekPost)
    func stop()
}

/// Runs the peek queue (ADR 0023). Owned by ``NotchActivityCenter`` as `peeks`.
///
/// It also publishes the showing peek as one critical activity, `eave.peek`, so **Show only when an activity is
/// running** reveals the island for it and the floating tab of an unnotched display shows it as an activity. The
/// island draws the peek itself and never that activity.
@Observable @MainActor
final class NotchPeekCenter: NotchActivityProvider {
    struct Shown: Sendable {
        let peek: NotchPeekEvent
        let started: Date
        let ends: Date
    }

    let providerID = "eave.peek"
    /// The peek on the island now. Observed by the closed tab.
    private(set) var current: Shown?

    @ObservationIgnored private var queue = NotchPeekQueue()
    @ObservationIgnored private var payloads: [String: NotchPeekEvent] = [:]
    @ObservationIgnored private var context: NotchContext?
    @ObservationIgnored private(set) var sources: [any NotchPeekSource] = []
    @ObservationIgnored private var started: Set<NotchPeekKind> = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var announced: String?
    /// Injectable clock and announcer, like `AgentActivity`'s.
    @ObservationIgnored var now: @MainActor () -> Date = { .now }
    @ObservationIgnored var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    init() {}

    /// Called once by the registry, before the notch starts.
    func configure(context: NotchContext) { self.context = context }

    func install(_ source: any NotchPeekSource) {
        sources.removeAll { $0.kind == source.kind }
        sources.append(source)
        if running { reconcileSources() }
    }

    func notchDidStart() {
        guard !running else { return }
        running = true
        observePreferences()
        observeBlocking()
    }

    func notchDidStop() {
        guard running else { return }
        running = false
        generation &+= 1
        for source in sources where started.contains(source.kind) { source.stop() }
        started = []
        tick?.cancel()
        tick = nil
        queue.reset()
        payloads = [:]
        if current != nil { current = nil }
    }

    // MARK: Posting

    /// Offers a peek. Dropped when its kind is off, the notch isn't running, or it repeats within its dedupe window.
    func post(_ peek: NotchPeekEvent) {
        guard running, let preferences, preferences.isOn(peek.kind) else { return }
        let date = now()
        let privacy = context?.presentation.privacyActive ?? false
        let layout = peek.layout(privacy: privacy, maximumEar: context?.presentation.compactMaximumWidth ?? .infinity)
        let duration = NotchPeekTiming.duration(peek.kind, overflow: layout.overflow, scrolls: Self.scrolls(context))
        let request = NotchPeekRequest(id: peek.id, kind: peek.kind, priority: peek.priority, duration: duration,
                                       coalescingKey: peek.coalescingKey, dedupeWindow: peek.dedupeWindow,
                                       requested: date)
        guard queue.offer(request, at: date) else { return }
        payloads[peek.id] = peek
        pump()
    }

    /// Ends the showing peek, such as after a click.
    func dismiss() {
        queue.dismiss()
        pump()
    }

    /// Whether long text scrolls: not under Reduce Motion or with **Animate** off.
    static func scrolls(_ context: NotchContext?) -> Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && (context?.settings.animated ?? true)
    }

    // MARK: Queue

    private var preferences: NotchPeekPreferences? { context?.settings.activity.peeks }

    /// The island can't show a peek: the panel shows, the notch is hidden or off, or the closed island can't be seen
    /// (asleep, unplaced, under a full-screen app). With **Show only when an activity is running** the hidden island
    /// isn't a block, since the peek's own activity reveals it.
    private var blocked: Bool {
        guard running, let context else { return true }
        let presentation = context.presentation
        let settings = context.settings
        return presentation.module != nil || presentation.stage.showsPanel || presentation.hiddenUntil != nil
            || !settings.enabled || (!presentation.compactTabVisible && !settings.interaction.onlyWithActivity)
    }

    private func pump() {
        let date = now()
        let blocked = blocked
        queue.advance(at: date, blocked: blocked)
        if let showing = queue.showing, let peek = payloads[showing.request.id] {
            if current?.peek.id != peek.id || current?.ends != showing.ends {
                current = Shown(peek: peek, started: showing.started, ends: showing.ends)
            }
            if announced != showing.request.id {
                announced = showing.request.id
                announce(peek.shownSpoken(privacy: context?.presentation.privacyActive ?? false))
            }
        } else if current != nil {
            current = nil
        }
        if queue.showing == nil { announced = nil }
        let live = Set(queue.pending.map(\.id) + [queue.showing?.request.id].compactMap { $0 })
        payloads = payloads.filter { live.contains($0.key) }
        schedule(queue.nextDeadline(blocked: blocked))
    }

    private func schedule(_ deadline: Date?) {
        tick?.cancel()
        tick = nil
        guard running, let deadline else { return }
        let delay = max(0.05, deadline.timeIntervalSince(now()))
        tick = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(50)) } catch { return }
            self?.pump()
        }
    }

    /// Re-runs the queue whenever the panel opens or closes, or the notch is hidden or turned off.
    private func observeBlocking() {
        guard running else { return }
        let generation = generation
        _ = withObservationTracking { blocked } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running, generation == self.generation else { return }
                self.pump()
                self.observeBlocking()
            }
        }
    }

    // MARK: Sources

    private func observePreferences() {
        guard running, let preferences else { return }
        let generation = generation
        withObservationTracking {
            _ = preferences.enabled
            _ = NotchPeekKind.allCases.map(preferences.isOn)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running, generation == self.generation else { return }
                self.observePreferences()
            }
        }
        reconcileSources()
    }

    private func reconcileSources() {
        guard running, let preferences else { return }
        for source in sources {
            let wanted = preferences.isOn(source.kind)
            if wanted, !started.contains(source.kind) {
                started.insert(source.kind)
                source.start { [weak self] peek in Task { @MainActor in self?.post(peek) } }
            } else if !wanted, started.contains(source.kind) {
                started.remove(source.kind)
                source.stop()
            }
        }
    }

    // MARK: Activity

    var activities: [NotchActivity] {
        guard let current else { return [] }
        let peek = current.peek
        let privacy = context?.presentation.privacyActive ?? false
        return [NotchActivity(
            id: "peek", priority: .critical, width: .wide, leading: peek.shownGlyph(privacy: privacy),
            trailing: (peek.shownText(privacy: privacy) ?? peek.shownLabel(privacy: privacy)).map { .text($0, tint: nil) },
            accessibilityLabel: peek.shownSpoken(privacy: privacy), module: peek.module, updated: current.started,
            expires: current.ends
        )]
    }

    /// The activity a click on the showing peek opens.
    var activity: NotchActivity? {
        activities.first.map { activity in
            var activity = activity
            activity.source = providerID
            return activity
        }
    }

    // MARK: Gallery

    /// Render gallery only: shows `peek` without the queue, the clock or an announcement.
    func preview(_ peek: NotchPeekEvent, at date: Date = .now) {
        current = Shown(peek: peek, started: date, ends: date.addingTimeInterval(peek.kind.baseDuration))
    }
}

// MARK: Views

/// The right ear of a peek: the label in the tint, then the text, which scrolls once when it doesn't fit.
struct NotchPeekValue: View {
    let peek: NotchPeekEvent
    let layout: NotchIslandLayout.Peek
    let privacy: Bool
    let scrolls: Bool

    var body: some View {
        HStack(spacing: NotchIslandLayout.gap) {
            if layout.showsLabel, let label = peek.shownLabel(privacy: privacy) {
                Text(label)
                    .foregroundStyle(peek.tint ?? .white)
                    .fixedSize()
            }
            if layout.textWidth > 0, let text = peek.shownText(privacy: privacy) {
                NotchPeekMarquee(text: text, width: layout.textWidth, overflow: layout.overflow, scrolls: scrolls)
                    .foregroundStyle(.white)
            }
        }
        .font(.system(size: NotchPeekMetrics.size, weight: .semibold))
        .lineLimit(1)
    }
}

/// One line of text in a fixed width. Text that doesn't fit pauses, scrolls once to its end and stays there; without
/// motion it truncates.
struct NotchPeekMarquee: View {
    let text: String
    let width: CGFloat
    let overflow: CGFloat
    let scrolls: Bool
    @State private var offset: CGFloat = 0

    var body: some View {
        Group {
            if scrolls, overflow > 0 {
                Text(text)
                    .fixedSize()
                    .offset(x: offset)
                    .frame(width: width, alignment: .leading)
                    .clipped()
                    .mask {
                        // Soft edges on whichever side text is hidden.
                        LinearGradient(stops: [.init(color: offset < 0 ? .clear : .black, location: 0),
                                               .init(color: .black, location: 0.08),
                                               .init(color: .black, location: 0.92),
                                               .init(color: offset > -overflow ? .clear : .black, location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                    .task(id: text) {
                        offset = 0
                        do { try await Task.sleep(for: .seconds(NotchPeekTiming.marqueePause)) } catch { return }
                        withAnimation(.linear(duration: TimeInterval(overflow / NotchPeekTiming.marqueeSpeed))) {
                            offset = -overflow
                        }
                    }
            } else {
                Text(text)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The current track's artwork in a peek's left ear, or a note while it loads.
struct NotchPeekArtwork: View {
    let music: NotchMusic
    @Environment(\.notchIslandGlyph) private var islandGlyph

    var body: some View {
        let side = islandGlyph ?? 16
        if let thumbnail = music.thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                .frame(width: side, height: side).clipShape(.rect(cornerRadius: islandGlyph != nil ? 5 : 3))
        } else {
            Image(systemName: "music.note").font(.system(size: side * 0.68, weight: .semibold))
                .foregroundStyle(JColor.accent).frame(width: side, height: side)
        }
    }
}

// MARK: Gallery

extension NotchPeekEvent {
    /// Render gallery fixtures: synthetic titles only. Each is (surface name, peek, privacy mode).
    static let gallery: [(name: String, peek: NotchPeekEvent, privacy: Bool)] = [
        ("notch-island-peek-task", NotchPeekEvent(
            id: "gallery/task", kind: .taskCompleted, glyph: .symbol("checkmark.circle.fill", tint: JColor.complete),
            label: "Done", tint: JColor.complete, text: "Problem set 4", spoken: "Completed Problem set 4",
            privateSpoken: "Task completed", module: .tasks), false),
        ("notch-island-peek-meeting", NotchPeekEvent(
            id: "gallery/meeting", kind: .meeting, glyph: .symbol("video.fill", tint: JColor.accent), label: "in 1 min",
            tint: JColor.accent, text: "Design review", spoken: "Design review starts in 1 minute",
            privateSpoken: "A meeting starts in 1 minute", module: .calendar), false),
        ("notch-island-peek-track", NotchPeekEvent(
            id: "gallery/track", kind: .track, glyph: .symbol("music.note", tint: JColor.accent),
            privateGlyph: .symbol("music.note", tint: JColor.accent), privateLabel: "Now playing",
            text: "A Synthetic Song With a Very Long Title · Example Artist",
            spoken: "Now playing A Synthetic Song With a Very Long Title", privateSpoken: "Track changed",
            module: .music), false),
        ("notch-island-peek-private", NotchPeekEvent(
            id: "gallery/private", kind: .meeting, glyph: .symbol("video.fill", tint: JColor.accent), label: "Now",
            tint: JColor.accent, text: "Design review", spoken: "Design review is starting now",
            privateSpoken: "A meeting is starting now", module: .calendar), true),
    ]

    /// The closed island's width for this peek on the gallery's synthetic display.
    @MainActor func galleryWidth(privacy: Bool) -> CGFloat {
        let ears = layout(privacy: privacy, maximumEar: .infinity).ears
        return GalleryFixtures.islandGeometry(ears: ears)?.compact.width ?? GalleryFixtures.housing.width
    }
}
