import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): the quick start's stage. One desktop and one island persist across every quick-start
// screen; the island springs between faces (the bare notch, the closed island, the open island, Google's connection,
// the extras, the tour and the finish) instead of being rebuilt per screen. Synthetic content only. Decorative except
// on Your Notch, where hovering and clicking the island behaves like the real one.

/// What the island shows. Each face has its own size; faces of the same `kind` keep their content and only update it.
enum SetupIslandFace: Equatable {
    case notch
    case resting
    case open
    case google
    case extras
    case tour(SetupTourStop, after: Bool)
    case done

    var size: CGSize {
        switch self {
        case .notch: CGSize(width: 150, height: 26)
        case .resting: CGSize(width: 214, height: 28)
        case .open: CGSize(width: 360, height: 124)
        case .google: CGSize(width: 330, height: 98)
        case .extras: CGSize(width: 300, height: 66)
        case .done: CGSize(width: 300, height: 104)
        case .tour(let stop, let after):
            switch stop {
            case .hover: after ? CGSize(width: 340, height: 112) : CGSize(width: 214, height: 28)
            case .pin: CGSize(width: 340, height: 112)
            case .swipe: CGSize(width: 330, height: 100)
            case .commandBar, .menuBar: CGSize(width: 214, height: 28)
            }
        }
    }

    var bottomRadius: CGFloat { size.height > 40 ? 22 : size.height > 27 ? 11 : 8 }

    /// Content identity: a new kind cross-fades in, the same kind updates in place.
    var kind: String {
        switch self {
        case .notch: "notch"
        case .resting: "resting"
        case .open: "open"
        case .google: "google"
        case .extras: "extras"
        case .done: "done"
        case .tour(let stop, let after):
            switch stop {
            case .hover: after ? "open" : "resting"
            case .pin: after ? "pinned" : "open"
            case .swipe: "music"
            case .commandBar, .menuBar: "resting"
            }
        }
    }
}

struct SetupStage: View {
    let setup: SetupCoordinator
    let services: SetupServices
    @State private var hovering = false
    @State private var pinned = false
    @State private var clockStep: SetupStep?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    private var notch: NotchPreferences { services.notch }

    private struct ClockKey: Equatable {
        let step: SetupStep
        let active: Bool
        let canvasHowTo: Bool
    }

    /// The Canvas card's how-to is open: the only thing on Add More that moves with the clock.
    private var canvasHowTo: Bool { setup.expandedExtra == .canvas && !services.canvas.connected }

    var body: some View {
        let face = face
        let step = setup.step
        SetupScreen(tint: step.tint, statusItem: statusItem(face)) {
            island(face)
        }
        .overlay(alignment: .top) { SetupTourProps(face: face).allowsHitTesting(false) }
        .overlay(alignment: .bottom) {
            if step == .welcome {
                SetupWelcomeChips().padding(.bottom, 22).transition(.opacity)
            } else if let caption {
                SetupStageCaption(text: caption).padding(.bottom, 12).transition(.opacity)
            }
        }
        .animation(SetupMotion.island(reduceMotion: reduceMotion), value: face)
        .onChange(of: step) {
            hovering = false
            pinned = false
        }
        // The clock runs only while something on screen moves with it, and pauses while the window is in the
        // background, so an idle setup window costs nothing.
        .task(id: ClockKey(step: step, active: appearsActive, canvasHowTo: canvasHowTo)) { await runClock(step) }
    }

    // MARK: Island

    private func island(_ face: SetupIslandFace) -> some View {
        let glowing = face == .done || (setup.step == .notch && notch.enabled)
        return SetupMorphIsland(size: face.size, bottomRadius: face.bottomRadius,
                                animation: SetupMotion.island(reduceMotion: reduceMotion)) {
            SetupIslandFaceView(face: face, services: services)
                .id(face.kind)
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.08)),
                                        removal: .opacity.animation(.easeIn(duration: 0.12))))
        }
        .background {
            // A soft glow under the island when the notch turns on or setup finishes. A gradient rather than a blur,
            // so it's cheap to animate and draws in a capture.
            RadialGradient(colors: [(face == .done ? JColor.complete : SetupStep.notch.tint).opacity(0.45), .clear],
                           center: .center, startRadius: 0, endRadius: 160)
                .frame(width: 440, height: 340)
                .opacity(glowing ? 1 : 0)
                .allowsHitTesting(false)
        }
        .opacity(setup.step == .notch && !notch.enabled ? 0.9 : 1)
        .contentShape(.rect)
        .onHover { inside in
            guard setup.step == .notch else { return }
            withAnimation(SetupMotion.island(reduceMotion: reduceMotion)) { hovering = inside }
        }
        .onTapGesture {
            guard setup.step == .notch, notch.enabled, notch.click else { return }
            withAnimation(SetupMotion.island(reduceMotion: reduceMotion)) { pinned.toggle() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Notch preview")
        .accessibilityValue(notch.enabled ? (pinned ? "Pinned open" : "Closed") : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard notch.enabled else { return }
            withAnimation(SetupMotion.island(reduceMotion: reduceMotion)) { pinned.toggle() }
        }
    }

    private var face: SetupIslandFace {
        let beat = setup.beat
        switch setup.step {
        case .welcome:
            // The notch blooms into the island once and holds it open. Under Reduce Motion it is open from the start.
            if reduceMotion { return .open }
            return [.notch, .resting, .open][min(beat, 2)]
        case .notch:
            guard notch.enabled else { return .notch }
            return pinned || (hovering && notch.hover) ? .open : .resting
        case .google: return .google
        case .extras: return .extras
        case .tour:
            let stops = SetupTourStop.allCases
            // Under Reduce Motion each stop holds its result, one after another.
            if reduceMotion { return .tour(stops[beat % stops.count], after: true) }
            return .tour(stops[(beat / 2) % stops.count], after: beat % 2 == 1)
        case .finish: return .done
        default: return .resting
        }
    }

    private func statusItem(_ face: SetupIslandFace) -> SetupStatusItem {
        guard case .tour(.menuBar, let after) = face else { return .plain }
        return after ? .open : .highlighted
    }

    private var caption: String? {
        switch setup.step {
        case .notch:
            guard notch.enabled else { return "Off · turn it on below" }
            if pinned { return "Pinned open · click again to close" }
            if hovering && notch.hover { return "That’s it · move away to close" }
            return notch.click ? "Hover the notch, or click to pin it" : "Hover the notch"
        case .tour:
            guard case .tour(let stop, _) = face else { return nil }
            return stop.title
        default:
            return nil
        }
    }

    // MARK: Clock

    /// Advances the stage on the screens that animate by themselves. A new screen starts from its first beat; coming
    /// back to the window carries on where it paused. The gallery holds its preview beat.
    private func runClock(_ step: SetupStep) async {
        guard !setup.frozen else { return }
        if clockStep != step {
            clockStep = step
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { setup.beat = 0 }
        }
        let animates: Bool = switch step {
        // The welcome bloom plays once and holds the open island; under Reduce Motion it is open from the start.
        case .welcome: !reduceMotion && setup.beat < 2
        case .extras: canvasHowTo
        case .tour: true
        default: false
        }
        guard animates, appearsActive else { return }
        // A first beat soon after the page lands, then a steady rhythm. Under Reduce Motion, a slower cross-fade.
        let interval: Duration = reduceMotion ? .seconds(3) : step == .welcome ? .milliseconds(1100) : .milliseconds(1500)
        try? await Task.sleep(for: .milliseconds(600))
        while !Task.isCancelled {
            withAnimation(SetupMotion.island(reduceMotion: reduceMotion)) { setup.beat += 1 }
            if step == .welcome && setup.beat >= 2 { return }
            try? await Task.sleep(for: interval)
        }
    }
}

/// The black island at a given size, springing to each new size and corner radius like the real notch.
struct SetupMorphIsland<Content: View>: View {
    let size: CGSize
    let bottomRadius: CGFloat
    let animation: Animation
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .top) { content }
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(.black, in: SetupIslandShape(bottomRadius: bottomRadius))
            .clipShape(SetupIslandShape(bottomRadius: bottomRadius))
            .overlay(alignment: .top) {
                // The camera housing, so the ears visibly sit either side of it.
                Capsule().fill(Color(white: 0.13)).frame(width: 7, height: 7).padding(.top, 9)
            }
            .shadow(color: .black.opacity(size.height > 40 ? 0.45 : 0.2), radius: size.height > 40 ? 16 : 4,
                    y: size.height > 40 ? 8 : 2)
            .animation(animation, value: size)
            .animation(animation, value: bottomRadius)
            .preference(key: SetupIslandWidthKey.self, value: size.width)
    }
}

// MARK: Faces

private struct SetupIslandFaceView: View {
    let face: SetupIslandFace
    let services: SetupServices

    var body: some View {
        switch face.kind {
        case "resting":
            SetupIslandEars {
                Image(systemName: "timer").foregroundStyle(JColor.focus)
            } trailing: {
                Text("18:24").monospacedDigit()
            }
        case "open":
            SetupOpenIsland()
        case "pinned":
            SetupOpenIsland()
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(35))
                        .padding(.top, 9)
                        .padding(.trailing, 20)
                        .transition(.scale.combined(with: .opacity))
                }
        case "music":
            SetupMusicFace(next: face == .tour(.swipe, after: true))
        case "google":
            SetupGoogleFace(google: services.googleActions)
        case "extras":
            SetupExtrasFace(services: services)
        case "done":
            VStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(JColor.complete)
                    .symbolEffect(.bounce, options: .nonRepeating, value: face)
                Text("You’re all set").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            }
            .padding(.top, 30)
        default:
            Color.clear
        }
    }
}

/// Google on the island: Tasks and Calendar, each with its live status.
private struct SetupGoogleFace: View {
    let google: SetupGoogleActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            row(.tasks, symbol: "checklist", tint: JColor.googleTasks)
            row(.calendar, symbol: "calendar", tint: Color(nsColor: .systemRed))
        }
        .padding(.horizontal, 22)
        .padding(.top, 32)
    }

    private func row(_ source: GoogleSource, symbol: String, tint: Color) -> some View {
        let state = google.state(source)
        return HStack(spacing: 9) {
            SetupTile(symbol: symbol, tint: tint, size: 20)
            Text(source == .tasks ? "Google Tasks" : "Google Calendar").font(.system(size: 11, weight: .semibold))
            Spacer(minLength: 0)
            Group {
                switch state {
                case .connected:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(JColor.complete)
                        .transition(.scale.combined(with: .opacity))
                case .waiting, .syncing:
                    // A symbol rather than a ProgressView, so it spins on the island's black and draws in a capture.
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.white.opacity(0.85))
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
                case .needsReconnect:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(JColor.attention)
                case .notConnected:
                    Image(systemName: "circle.dashed").foregroundStyle(.white.opacity(0.4))
                }
            }
            .font(.system(size: 13))
            .frame(width: 16, height: 16)
        }
        .foregroundStyle(.white)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: state)
    }
}

/// The extras on the island: one glyph each, lit once it's on.
private struct SetupExtrasFace: View {
    let services: SetupServices

    var body: some View {
        HStack(spacing: 14) {
            ForEach(SetupExtra.allCases) { extra in
                let on = services.isOn(extra)
                Image(systemName: extra.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(on ? .white : .white.opacity(0.4))
                    .frame(width: 26, height: 26)
                    .background(on ? extra.tint.opacity(0.85) : .white.opacity(0.08), in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if on {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white, JColor.complete)
                                .offset(x: 3, y: -3)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .scaleEffect(on ? 1 : 0.92)
                    .animation(.spring(response: 0.35, dampingFraction: 0.65), value: on)
            }
        }
        .padding(.top, 30)
    }
}

/// Music on the open island, for the swipe stop: the track changes as the swipe lands.
private struct SetupMusicFace: View {
    let next: Bool

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: next ? [.teal, .blue] : [.pink, .orange],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(next ? "Second Song" : "First Song").font(.system(size: 11, weight: .semibold))
                    .contentTransition(.opacity)
                Text("Example Artist").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.62))
                Capsule().fill(.white.opacity(0.14)).frame(width: 130, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.7)).frame(width: next ? 8 : 70, height: 4)
                    }
            }
            Spacer(minLength: 0)
            Image(systemName: "forward.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.top, 36)
    }
}

// MARK: Props

/// What the tour points at outside the island: the pointer, a click, a swipe and the command bar.
private struct SetupTourProps: View {
    let face: SetupIslandFace

    var body: some View {
        ZStack(alignment: .top) {
            if case .tour(let stop, let after) = face {
                switch stop {
                case .hover:
                    pointer.offset(x: after ? 40 : 120, y: after ? 70 : 118)
                case .pin:
                    pointer.offset(x: 40, y: 70)
                        .overlay {
                            Circle().strokeBorder(.white.opacity(after ? 0 : 0.8), lineWidth: 2)
                                .frame(width: after ? 34 : 10, height: after ? 34 : 10)
                                .offset(x: 34, y: 64)
                        }
                case .swipe:
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").opacity(after ? 1 : 0.3)
                        Image(systemName: "hand.draw.fill").font(.system(size: 18))
                        Image(systemName: "chevron.right").opacity(after ? 0.3 : 1)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: after ? -36 : 36, y: 118)
                case .commandBar:
                    VStack(spacing: 10) {
                        SetupKeycaps(keys: ["⌃", "⌥", "Space"])
                            .opacity(after ? 0 : 1)
                            .scaleEffect(after ? 0.9 : 1)
                        SetupMiniCommandBar()
                            .opacity(after ? 1 : 0)
                            .offset(y: after ? -40 : -24)
                            .scaleEffect(after ? 1 : 0.96, anchor: .top)
                    }
                    .padding(.top, 64)
                case .menuBar:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var pointer: some View {
        Image(systemName: "cursorarrow")
            .font(.system(size: 20))
            .foregroundStyle(.white, .black)
            .symbolRenderingMode(.palette)
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
    }
}

struct SetupKeycaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, key.count > 1 ? 12 : 0)
                    .frame(minWidth: 28, minHeight: 28)
                    .background(.white.opacity(0.16), in: .rect(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.25)) }
            }
        }
    }
}

private struct SetupMiniCommandBar: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                Text("Read chapter 4 tomorrow").font(.system(size: 11))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 7))
            HStack(spacing: 6) {
                Image(systemName: "checklist").foregroundStyle(JColor.googleTasks)
                Text("New task · Tomorrow").font(.system(size: 10, weight: .medium))
                Spacer(minLength: 0)
                Text("↩").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(JColor.accent.opacity(0.35), in: .rect(cornerRadius: 6))
        }
        .foregroundStyle(.white)
        .padding(7)
        .frame(width: 270)
        .background(Color(white: 0.14).opacity(0.96), in: .rect(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.12)) }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
    }
}

/// What Eave brings together, under the welcome island.
private struct SetupWelcomeChips: View {
    private let features: [(String, String, Color)] = [
        ("timer", "Focus", JColor.focus), ("checklist", "Tasks", JColor.googleTasks),
        ("calendar", "Calendar", Color(nsColor: .systemRed)), ("music.note", "Music", Color(nsColor: .systemPink)),
        ("tray.fill", "Shelf", Color(nsColor: .systemTeal)),
    ]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                Label {
                    Text(feature.1).foregroundStyle(.white)
                } icon: {
                    Image(systemName: feature.0).foregroundStyle(feature.2)
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    Capsule().fill(.black.opacity(0.4))
                        .overlay { Capsule().inset(by: 0.5).stroke(.white.opacity(0.12), lineWidth: 1) }
                }
                .setupEntrance(index + 2)
            }
        }
    }
}

private struct SetupStageCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(JFont.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.black.opacity(0.4), in: Capsule())
            .contentTransition(.opacity)
            .id(text)
            .transition(.opacity)
    }
}
