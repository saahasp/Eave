import AppKit
import EaveDomain
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). The Music module's visual pieces: the progress
// scrubber, the marquee line, the artwork glow, hover tilt and track-change flip. Colors and the transport buttons
// come from the shared tokens in NotchStyle.swift (``NotchPalette``, ``NotchIconButtonStyle/transport(size:)``).
// The layout that uses them is NotchMusicModule.swift. The look follows Atoll's open music player (described in
// docs, not copied: Atoll is GPL); the scrubber's hover thickening is adapted from Veylit (see below).

// MARK: - Scrubber

// Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: a capsule track with no thumb that thickens while
// hovered or dragged and follows the pointer 1:1 (Veylit's `CapsuleSlider` in src/Design.swift). Sized and colored
// for Eave's notch; seeking and accessibility are left to the caller.

/// A thumbless capsule track, 8 points at rest and 14 while hovered or dragged. A click jumps the playhead and a drag
/// scrubs; `onPreview` reports the fraction while dragging and `onCommit` once on release.
struct NotchMusicScrubber: View {
    /// The played fraction, 0...1.
    var fraction: Double
    var interactive = true
    /// Glides the fill between once-a-second updates while playing.
    var glides = false
    var restingHeight: CGFloat = 8
    var activeHeight: CGFloat = 14
    var fillColor: Color?
    var onPreview: (Double) -> Void = { _ in }
    var onCommit: (Double) -> Void = { _ in }

    @Environment(\.notchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragFraction: Double?
    @State private var hovered = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let shown = Self.clamped(dragFraction ?? fraction)
            let active = interactive && (hovered || dragFraction != nil)
            ZStack(alignment: .leading) {
                Rectangle().fill(palette.track)
                Rectangle().fill(fillColor ?? palette.fill)
                    .frame(width: width * shown)
                    .animation(glides && dragFraction == nil && !reduceMotion ? .linear(duration: 1) : nil, value: shown)
            }
            .clipShape(Capsule())
            .frame(height: active ? activeHeight : restingHeight)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard interactive else { return }
                    let value = Self.clamped(drag.location.x / width)
                    dragFraction = value
                    onPreview(value)
                }
                .onEnded { drag in
                    guard interactive else { return }
                    onCommit(Self.clamped(drag.location.x / width))
                    dragFraction = nil
                }, including: interactive ? .all : .subviews)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .bouncy.speed(1.4), value: active)
        }
        .frame(height: activeHeight)
    }

    static func clamped(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
}

// MARK: - Marquee

/// One line of text that scrolls when it doesn't fit: it waits three seconds, slides left at 30 points a second with
/// a 20-point gap before the repeat, then rests again. Without motion (Reduce Motion or Animate changes off) it
/// truncates instead. Accessibility reads the text once; callers label the combined element.
struct NotchMarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    var animated = true

    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var scrolls: Bool { MarqueeTiming.scrolls(textWidth: textWidth, lineWidth: boxWidth, motion: animated) }

    var body: some View {
        let scrolls = scrolls
        // The hidden line sets the height and takes the offered width, so a long title never widens the column.
        Text(text).font(font).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background(alignment: .leading) {
                Text(text).font(font).lineLimit(1).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if scrolls {
                    HStack(spacing: MarqueeTiming.gap) {
                        line
                        line.accessibilityHidden(true)
                    }
                    .fixedSize()
                    .offset(x: offset)
                } else {
                    line.truncationMode(.tail)
                }
            }
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0),
                                       .init(color: .black, location: scrolls ? 0.9 : 1),
                                       .init(color: .black.opacity(scrolls ? 0 : 1), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .help(text)
            .task(id: MarqueeRun(text: text, scrolls: scrolls, width: textWidth)) { await run(scrolls: scrolls) }
    }

    private var line: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1)
    }

    private func run(scrolls: Bool) async {
        reset()
        guard scrolls else { return }
        let (distance, duration) = MarqueeTiming.loop(textWidth: textWidth)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(MarqueeTiming.pause)) } catch { return }
            withAnimation(.linear(duration: duration)) { offset = -distance }
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            // The copy now sits where the text started, so snapping back is invisible.
            reset()
        }
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { offset = 0 }
    }
}

private struct MarqueeRun: Equatable {
    let text: String
    let scrolls: Bool
    let width: CGFloat
}

// MARK: - Artwork effects

/// The soft bloom behind the artwork: a pre-blurred copy (made off the main actor by `ArtworkProcessor.glow`), faded
/// out radially, stretched and turned a quarter so it doesn't mirror the cover, at half opacity while playing.
struct NotchArtworkGlow: View {
    let image: NSImage?
    let side: CGFloat
    let visible: Bool

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.medium).scaledToFill()
                .frame(width: side, height: side)
                .clipped()
                .scaleEffect(x: 1.3, y: 1.4)
                .rotationEffect(.degrees(92))
                // The mask fades to clear at the stretched copy's nearest edge, so no edge of it shows.
                .frame(width: side * 1.6, height: side * 1.6)
                .mask {
                    RadialGradient(colors: [.white, .white.opacity(0.7), .clear], center: .center,
                                   startRadius: 0, endRadius: side * 0.65)
                }
                .frame(width: side, height: side)
                .opacity(visible ? 0.5 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A gentle 3D tilt toward the pointer while hovering (at most 6° each way, with a 1.02 lift). Off without motion.
struct NotchArtworkTilt: ViewModifier {
    let enabled: Bool
    @State private var tilt = (x: 0.0, y: 0.0)
    @State private var hovering = false
    @State private var size = CGSize(width: 1, height: 1)

    func body(content: Content) -> some View {
        let tilt = enabled ? tilt : (x: 0.0, y: 0.0)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard enabled else { return }
                switch phase {
                case let .active(point):
                    withAnimation(.interactiveSpring(response: 0.1, dampingFraction: 0.5)) {
                        self.tilt = ArtworkTilt.degrees(pointer: point, in: size)
                        hovering = true
                    }
                case .ended:
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) {
                        self.tilt = (0, 0)
                        hovering = false
                    }
                }
            }
            .scaleEffect(enabled && hovering ? 1.02 : 1)
            .rotation3DEffect(.degrees(tilt.x), axis: (x: 1, y: 0, z: 0))
            .rotation3DEffect(.degrees(tilt.y), axis: (x: 0, y: 1, z: 0))
    }
}

private struct NotchArtworkFlip: ViewModifier {
    let degrees: Double

    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(degrees), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
    }
}

extension AnyTransition {
    /// The artwork's track change: the old cover turns edge-on, then the new one turns in from the other side, the
    /// way the user skipped (`direction` +1 forward, -1 back). Each half shows its cover facing the viewer, so neither
    /// is ever mirrored. A crossfade without motion.
    static func notchArtworkFlip(direction: Int, animated: Bool) -> AnyTransition {
        guard animated else { return .opacity.animation(.easeInOut(duration: 0.2)) }
        let turn = direction < 0 ? -90.0 : 90.0
        return .asymmetric(
            insertion: .modifier(active: NotchArtworkFlip(degrees: -turn), identity: NotchArtworkFlip(degrees: 0))
                .animation(.easeOut(duration: 0.225).delay(0.225)),
            removal: .modifier(active: NotchArtworkFlip(degrees: turn), identity: NotchArtworkFlip(degrees: 0))
                .animation(.easeIn(duration: 0.225)))
    }
}

/// The app-icon badge on the artwork: no backing, a small press scale and the accent ring under keyboard focus.
struct NotchMusicBadgeStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        NotchMusicBadgeBody(configuration: configuration)
    }
}

private struct NotchMusicBadgeBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .overlay {
                if focused { shape.strokeBorder(JColor.accent, lineWidth: 2).padding(-2).allowsHitTesting(false) }
            }
            .contentShape(.interaction, shape)
            .contentShape(.focusEffect, shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
