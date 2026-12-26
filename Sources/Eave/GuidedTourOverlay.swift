import AppKit
import EaveDomain
import SwiftUI

// Guided tour (ADR 0030): the overlay one display draws. A dim with a soft spotlight, an arrow that draws itself in and
// morphs between targets, the step card, and short bursts. Nothing here repeats forever: each motion plays once per
// step, so the overlay costs nothing while the person reads.

/// What one display's overlay shows. The controller changes it inside an animation; the views follow.
@Observable @MainActor
final class GuidedTourStage {
    /// The card and its coach marks. Nil on a display that is only dimmed.
    var frame: GuidedTourFrame?
    /// Fades the whole overlay in and out.
    var visible = false
}

/// The card's buttons. The controller supplies them; gallery renders pass no-ops.
struct GuidedTourActions {
    var next: () -> Void = {}
    var back: () -> Void = {}
    var skip: () -> Void = {}
    var perform: (GuidedTourAction) -> Void = { _ in }
}

struct GuidedTourOverlayView: View {
    let stage: GuidedTourStage
    var actions = GuidedTourActions()
    /// Gallery only: draws the celebration burst frozen at this progress instead of playing it.
    var frozenBurst: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let frame = stage.frame
        ZStack(alignment: .topLeading) {
            GuidedTourDim(spotlight: frame?.spotlight, holes: frame?.holes ?? [],
                          strength: contrast == .increased ? 0.46 : 0.26)
            if let ring = frame?.ring {
                GuidedTourRing(rect: ring, pulse: frame?.index ?? 0)
                    .transition(.opacity)
            }
            if let arrow = frame?.arrow {
                GuidedTourArrowView(arrow: arrow, step: frame?.index ?? 0)
                    .transition(.opacity)
            }
            if let frame {
                // The bursts stay in the tree, so a change of their trigger plays them; they draw nothing at rest.
                if !reduceMotion || frozenBurst != nil {
                    GuidedTourBurst(origin: frame.celebrationPoint ?? .zero, trigger: frame.celebration, count: 18,
                                    spread: 70, frozen: frame.celebrationPoint == nil ? nil : frozenBurst)
                    GuidedTourBurst(origin: CGPoint(x: frame.cardRect.midX, y: frame.cardRect.minY + 30),
                                    trigger: frame.card.step == .done ? 1 : 0, count: 72, spread: 240,
                                    frozen: frame.card.step == .done ? frozenBurst : nil)
                }
                GuidedTourCardView(frame: frame, actions: actions)
                    .frame(width: frame.cardRect.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .position(x: frame.cardRect.midX, y: frame.cardRect.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(stage.visible ? 1 : 0)
        .ignoresSafeArea()
    }
}

// MARK: Dim and spotlight

/// The screen dimmed slightly, with soft-edged cut-outs where the person should look.
private struct GuidedTourDim: View {
    let spotlight: CGRect?
    let holes: [CGRect]
    let strength: Double

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(strength))
            .mask {
                ZStack(alignment: .topLeading) {
                    Rectangle()
                    Group {
                        // A spotlight that vanishes shrinks into the top center rather than blinking out.
                        let rect = spotlight ?? CGRect(x: 0, y: 0, width: 0, height: 0)
                        cutout(rect)
                        ForEach(Array(holes.enumerated()), id: \.offset) { _, hole in cutout(hole) }
                    }
                    .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func cutout(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: GuidedTourLayout.spotlightRadius(for: rect.size), style: .continuous)
            .frame(width: max(0, rect.width), height: max(0, rect.height))
            .blur(radius: 7)
            .position(x: rect.midX, y: rect.midY)
    }
}

/// A glowing outline around the target. It swells once when a step appears.
private struct GuidedTourRing: View {
    let rect: CGRect
    let pulse: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GuidedTourLayout.spotlightRadius(for: rect.size) - 2,
                                     style: .continuous)
        shape
            .strokeBorder(Color.white.opacity(contrast == .increased ? 1 : 0.85),
                          lineWidth: contrast == .increased ? 2.5 : 1.5)
            .shadow(color: JColor.accent.opacity(0.9), radius: 8)
            .shadow(color: .black.opacity(0.25), radius: 2)
            .frame(width: rect.width, height: rect.height)
            .keyframeAnimator(initialValue: 0.0, trigger: reduceMotion ? 0 : pulse) { content, value in
                content
                    .scaleEffect(1 + value * 0.06)
                    .opacity(1 - value * 0.5)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(0, duration: 0.3)
                    CubicKeyframe(1, duration: 0.35)
                    SpringKeyframe(0, duration: 0.6, spring: .smooth)
                }
            }
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: Arrow

/// The arrow: a curve that draws itself in once, then reshapes between targets, and an arrowhead that bobs a few
/// times toward the target after each step change.
private struct GuidedTourArrowView: View {
    let arrow: GuidedTourArrow
    let step: Int
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        let width: CGFloat = contrast == .increased ? 4 : 3
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        let halo = StrokeStyle(lineWidth: width + 3.5, lineCap: .round, lineJoin: .round)
        let haloColor = Color.black.opacity(contrast == .increased ? 0.75 : 0.22)
        ZStack {
            GuidedTourArrowShape(arrow: arrow, part: .shaft).trim(from: 0, to: drawn).stroke(haloColor, style: halo)
            GuidedTourArrowShape(arrow: arrow, part: .shaft).trim(from: 0, to: drawn).stroke(.white, style: style)
            Group {
                GuidedTourArrowShape(arrow: arrow, part: .head).stroke(haloColor, style: halo)
                GuidedTourArrowShape(arrow: arrow, part: .head).stroke(.white, style: style)
            }
            .opacity(drawn > 0.92 ? 1 : 0)
            .keyframeAnimator(initialValue: 0.0, trigger: reduceMotion ? 0 : step) { content, bob in
                content.offset(x: cos(arrow.headAngle) * bob, y: sin(arrow.headAngle) * bob)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(0, duration: 0.9)
                    CubicKeyframe(-5, duration: 0.45)
                    CubicKeyframe(0, duration: 0.45)
                    CubicKeyframe(-5, duration: 0.45)
                    CubicKeyframe(0, duration: 0.45)
                    CubicKeyframe(-4, duration: 0.45)
                    CubicKeyframe(0, duration: 0.5)
                }
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion || gallery {
                drawn = 1
            } else {
                withAnimation(.easeOut(duration: 0.75).delay(0.2)) { drawn = 1 }
            }
        }
    }
}

/// The arrow's curve or its head, from the same animatable points, so the head rides the curve's end as it morphs.
private struct GuidedTourArrowShape: Shape {
    enum Part { case shaft, head }

    var arrow: GuidedTourArrow
    let part: Part

    var animatableData: AnimatablePair<AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData>,
                                       AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData>> {
        get {
            AnimatablePair(AnimatablePair(arrow.start.animatableData, arrow.control1.animatableData),
                           AnimatablePair(arrow.control2.animatableData, arrow.end.animatableData))
        }
        set {
            arrow.start.animatableData = newValue.first.first
            arrow.control1.animatableData = newValue.first.second
            arrow.control2.animatableData = newValue.second.first
            arrow.end.animatableData = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch part {
        case .shaft:
            path.move(to: arrow.start)
            path.addCurve(to: arrow.end, control1: arrow.control1, control2: arrow.control2)
        case .head:
            let angle = arrow.headAngle
            let length: CGFloat = 13
            let spread: CGFloat = 0.52
            for side in [-1.0, 1.0] {
                let wing = angle + .pi + side * spread
                path.move(to: CGPoint(x: arrow.end.x + cos(wing) * length, y: arrow.end.y + sin(wing) * length))
                path.addLine(to: arrow.end)
            }
        }
        return path
    }
}

// MARK: Card

struct GuidedTourCardView: View {
    static let width: CGFloat = 344

    let frame: GuidedTourFrame
    let actions: GuidedTourActions
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let card = frame.card
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Label {
                    Text(card.step == .done ? "Tour complete" : "\(frame.index + 1) of \(frame.count)")
                        .monospacedDigit()
                } icon: {
                    Image(systemName: card.step == .done ? "checkmark.seal.fill" : "sparkles")
                        .foregroundStyle(JColor.accent)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Spacer(minLength: JSpace.s)
                if card.step != .done {
                    Button("Skip tour", action: actions.skip)
                        .buttonStyle(GuidedTourButtonStyle(kind: .quiet))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityHint("Ends the tour")
                }
            }
            if card.step == .done {
                GuidedTourBadge(trigger: frame.index)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            let centered = card.step == .done
            Text(card.title)
                .font(centered ? .title2.weight(.semibold) : .title3.weight(.semibold))
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                .padding(.top, 10)
            Text(card.message)
                .font(.callout)
                .contentTransition(.opacity)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                .padding(.top, 5)
            if !card.keys.isEmpty {
                GuidedTourKeycaps(keys: card.keys, trigger: frame.index)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
            }
            if case let .liveActivity(island) = card.illustration {
                GuidedTourActivityDemo(island: island, trigger: frame.index)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
            }
            if let hint = card.hint, frame.waiting, card.keys.isEmpty {
                GuidedTourHint(text: hint, trigger: frame.index)
                    .padding(.top, 12)
            }
            // Show Me does a gesture the step is waiting for, so it goes once the step is done.
            if let action = card.action, action != .showMe || frame.waiting {
                Button(action.title) { actions.perform(action) }
                    .buttonStyle(GuidedTourButtonStyle(kind: .secondary))
                    .accessibilityHint(action == .showMe ? "Eave does this step for you" : "")
                    .padding(.top, 12)
            }
            HStack(spacing: JSpace.s) {
                GuidedTourProgress(index: frame.index, count: frame.count)
                Spacer(minLength: JSpace.s)
                if frame.index > 0, card.step != .done {
                    Button("Back", action: actions.back)
                        .buttonStyle(GuidedTourButtonStyle(kind: .secondary))
                }
                Button(card.step == .done ? "Finish" : "Next", action: actions.next)
                    .buttonStyle(GuidedTourButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(18)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: frame.waiting)
        .background { cardBackground(shape) }
        .overlay {
            shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.6)
                                                       : Color.white.opacity(colorScheme == .dark ? 0.12 : 0.5),
                               lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.22), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Eave tour, step \(frame.index + 1) of \(frame.count)")
    }

    @ViewBuilder private func cardBackground(_ shape: RoundedRectangle) -> some View {
        let base = Color(nsColor: .windowBackgroundColor)
        ZStack {
            shape.fill(base)
            shape.fill(LinearGradient(colors: [JColor.accent.opacity(colorScheme == .dark ? 0.16 : 0.08), .clear],
                                      startPoint: .topLeading, endPoint: .center))
        }
    }
}

/// The card's buttons, drawn the same whether or not the overlay is key, so Next never turns gray.
private struct GuidedTourButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    let kind: Kind
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(kind == .quiet ? .caption.weight(.medium) : .callout.weight(.semibold))
            .padding(.horizontal, kind == .quiet ? 8 : 14)
            .padding(.vertical, kind == .quiet ? 4 : 6)
        return Group {
            switch kind {
            case .primary:
                label.foregroundStyle(.white)
                    .background(Capsule().fill(JColor.accent))
            case .secondary:
                label.foregroundStyle(.primary)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .overlay { if contrast == .increased { Capsule().strokeBorder(Color.primary.opacity(0.5)) } }
            case .quiet:
                label.foregroundStyle(.secondary)
                    .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.1 : 0.0001)))
            }
        }
        .contentShape(Capsule())
        .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// A slim progress bar that fills as the tour goes on. The header says "3 of 12"; the tour can run past 20 steps,
/// too many for dots.
private struct GuidedTourProgress: View {
    let index: Int
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fraction = count > 1 ? CGFloat(index + 1) / CGFloat(count) : 1
        Capsule()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 96, height: 5)
            .overlay(alignment: .leading) {
                Capsule().fill(JColor.accent).frame(width: max(5, 96 * fraction), height: 5)
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: index)
            .accessibilityHidden(true)
    }
}

/// The live activities step's picture: a small closed notch whose ears grow out once with a focus timer, so the
/// step shows what an activity looks like even when nothing is running. Under Reduce Motion it is drawn grown.
private struct GuidedTourActivityDemo: View {
    let island: Bool
    let trigger: Int
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        let housing: CGFloat = island ? 92 : 0
        let ear: CGFloat = grown ? 58 : 0
        let height: CGFloat = 26
        ZStack {
            // A strip of menu bar for the notch to sit in.
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: 260, height: height + 18)
            HStack(spacing: 0) {
                ZStack {
                    Circle().stroke(Color.cyan.opacity(0.25), lineWidth: 2)
                    Circle().trim(from: 0, to: 0.62)
                        .stroke(Color.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
                .frame(width: ear, alignment: .center)
                .opacity(grown ? 1 : 0)
                Color.clear.frame(width: housing)
                Text("24:12")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.cyan)
                    .fixedSize()
                    .frame(width: ear, alignment: .center)
                    .opacity(grown ? 1 : 0)
            }
            .frame(height: height)
            .background {
                UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous)
                    .fill(.black)
            }
            .clipped()
            .frame(height: height + 18, alignment: .top)
        }
        .frame(height: height + 18)
        .accessibilityElement()
        .accessibilityLabel(island ? "Example: a focus timer shown beside the camera" : "Example: a focus timer on the tab")
        .onAppear(perform: grow)
        .onChange(of: trigger) { grown = false; grow() }
    }

    private func grow() {
        if reduceMotion || gallery {
            grown = true
        } else {
            withAnimation(.spring(duration: 0.55, bounce: 0.25).delay(0.5)) { grown = true }
        }
    }
}

/// What to try, with a dot that pulses a few times when the step appears.
private struct GuidedTourHint: View {
    let text: String
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(JColor.accent.opacity(0.25)).frame(width: 16, height: 16)
                    .keyframeAnimator(initialValue: 0.0, trigger: reduceMotion ? 0 : trigger) { content, value in
                        content.scaleEffect(0.6 + value * 0.6).opacity(1 - value * 0.8)
                    } keyframes: { _ in
                        KeyframeTrack {
                            CubicKeyframe(1, duration: 1.0)
                            LinearKeyframe(0, duration: 0.01)
                            CubicKeyframe(1, duration: 1.0)
                            LinearKeyframe(0, duration: 0.01)
                            CubicKeyframe(1, duration: 1.0)
                            LinearKeyframe(0, duration: 0.01)
                            CubicKeyframe(1, duration: 1.0)
                            CubicKeyframe(0, duration: 0.3)
                        }
                    }
                Circle().fill(JColor.accent).frame(width: 7, height: 7)
            }
            Text(text).font(.callout.weight(.medium))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(JColor.accent.opacity(0.1)))
        .accessibilityElement(children: .combine)
    }
}

/// The command bar's shortcut as keycaps that press together twice.
private struct GuidedTourKeycaps: View {
    let keys: [String]
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(keys.enumerated()), id: \.offset) { position, key in
                keycap(key)
                    .keyframeAnimator(initialValue: 0.0, trigger: reduceMotion ? 0 : trigger) { content, pressed in
                        content.offset(y: pressed * 3).scaleEffect(1 - pressed * 0.03)
                    } keyframes: { _ in
                        KeyframeTrack {
                            CubicKeyframe(0, duration: 0.6 + Double(position) * 0.12)
                            SpringKeyframe(1, duration: 0.14, spring: .snappy)
                            CubicKeyframe(1, duration: 0.35)
                            SpringKeyframe(0, duration: 0.3, spring: .bouncy)
                            CubicKeyframe(0, duration: 0.6)
                            SpringKeyframe(1, duration: 0.14, spring: .snappy)
                            CubicKeyframe(1, duration: 0.35)
                            SpringKeyframe(0, duration: 0.3, spring: .bouncy)
                        }
                    }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Shortcut: \(keys.map(Self.spoken).joined(separator: " "))")
    }

    private func keycap(_ key: String) -> some View {
        let wide = key.count > 1
        let face = colorScheme == .dark ? Color(white: 0.22) : Color.white
        let edge = colorScheme == .dark ? Color(white: 0.08) : Color(white: 0.78)
        // Like a Mac keyboard: a modifier's glyph at the top trailing corner and its name at the bottom leading one.
        return ZStack {
            if wide {
                Text(key).font(.callout.weight(.medium))
            } else {
                Text(key).font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 6).padding(.trailing, 8)
                Text(Self.spoken(key).lowercased()).font(.system(size: 9, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 6).padding(.leading, 7)
            }
        }
            .foregroundStyle(.primary)
            .frame(width: wide ? 132 : 56, height: 48)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(edge).offset(y: 3)
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(face)
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
            }
            .padding(.bottom, 3)
    }

    private static func spoken(_ key: String) -> String {
        switch key {
        case "⌃": "Control"
        case "⌥": "Option"
        case "⇧": "Shift"
        case "⌘": "Command"
        default: key
        }
    }
}

// MARK: Burst

/// A short, cheap particle burst: confetti for the last step, a smaller pop when a step completes by itself. It plays
/// once when `trigger` changes and draws nothing afterwards.
struct GuidedTourBurst: View {
    let origin: CGPoint
    let trigger: Int
    let count: Int
    let spread: CGFloat
    var frozen: Double? = nil

    @State private var progress: Double = 1

    var body: some View {
        GuidedTourBurstCanvas(origin: origin, seed: trigger, count: count, spread: spread, progress: frozen ?? progress)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: trigger) {
                withTransaction(Transaction(animation: nil)) { progress = 0 }
                let duration = spread > 100 ? 1.6 : 0.9
                Task { @MainActor in
                    withAnimation(.timingCurve(0.2, 0.7, 0.4, 1, duration: duration)) { progress = 1 }
                }
            }
    }
}

/// The burst's particles at one moment. Animatable, so SwiftUI redraws it each frame only while ``progress`` moves.
private struct GuidedTourBurstCanvas: View, Animatable {
    let origin: CGPoint
    let seed: Int
    let count: Int
    let spread: CGFloat
    var progress: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private static let palette: [Color] = [
        JColor.accent, Color(nsColor: .systemPink), Color(nsColor: .systemYellow), Color(nsColor: .systemMint),
        Color(nsColor: .systemPurple), Color(nsColor: .systemOrange),
    ]

    var body: some View {
        let progress = progress
        let trigger = seed
        let origin = origin
        let count = count
        let spread = spread
        return Canvas { context, _ in
            guard progress > 0, progress < 1 else { return }
            let t = CGFloat(progress)
            for index in 0..<count {
                let seed = Self.noise(index &* 7919 &+ trigger &* 104_729)
                let seed2 = Self.noise(index &* 6007 &+ 17)
                // Mostly upward and outward, in the top-left space; downward from something at the top of the screen.
                let up = origin.y > 140
                let angle = (up ? -CGFloat.pi / 2 : CGFloat.pi / 2) + (seed - 0.5) * CGFloat.pi * (up ? 1.25 : 1.1)
                let speed = spread * (0.55 + seed2 * 0.75)
                let gravity = spread * (up ? 1.1 : 0.5)
                let ease = 1 - pow(1 - t, 2.2)
                let x = origin.x + cos(angle) * speed * ease
                let y = origin.y + sin(angle) * speed * ease + gravity * t * t
                let size = CGSize(width: 4 + seed2 * 4, height: 2.5 + seed * 3)
                var particle = context
                particle.opacity = Double(1 - pow(t, 3))
                particle.translateBy(x: x, y: y)
                particle.rotate(by: .radians(Double(seed * 6 + t * (seed2 - 0.5) * 9)))
                let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
                particle.fill(Path(roundedRect: rect, cornerRadius: 1.2),
                              with: .color(Self.palette[index % Self.palette.count]))
            }
        }
    }

    /// A stable 0…1 value for an integer, so each burst looks the same in every render.
    private static func noise(_ value: Int) -> CGFloat {
        var x = UInt64(bitPattern: Int64(value)) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return CGFloat(x % 10_000) / 10_000
    }
}

/// The last card's seal: a check in an accent disc that springs in once.
private struct GuidedTourBadge: View {
    let trigger: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        ZStack {
            Circle().fill(JColor.accent.opacity(0.16)).frame(width: 74, height: 74)
            Circle().fill(LinearGradient(colors: [JColor.accent.opacity(0.85), JColor.accent],
                                         startPoint: .top, endPoint: .bottom))
                .frame(width: 54, height: 54)
                .shadow(color: JColor.accent.opacity(0.5), radius: 10, y: 4)
            Image(systemName: "checkmark").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
        }
        .scaleEffect(shown ? 1 : 0.4)
        .opacity(shown ? 1 : 0)
        .onAppear {
            if reduceMotion || gallery { shown = true } else {
                withAnimation(.spring(duration: 0.55, bounce: 0.45).delay(0.15)) { shown = true }
            }
        }
        .accessibilityHidden(true)
    }
}
