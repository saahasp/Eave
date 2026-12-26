import AppKit
import EaveDomain
import QuartzCore
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). The now-playing activity's trailing slot: a Core
// Animation waveform in the closed island's right ear, and on the floating tab the waveform beside the track title as
// a marquee. The activity itself is `MediaActivityProvider` (SystemStats.swift); the service is NotchMusic.swift.

/// The now-playing activity's value. In the island's right ear (``EnvironmentValues/notchIslandGlyph`` set) it is the
/// waveform alone; on the floating tab the title scrolls beside it when it doesn't fit. Only this view reads the
/// playback state and the accent, so a pause or a new cover redraws just this slot.
struct NotchMusicActivityValue: View {
    let music: NotchMusic
    var animated = true
    /// The floating tab's full form shows the title; its compact form (beside another activity) doesn't.
    var showsTitle = true
    @Environment(\.notchIslandGlyph) private var islandGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// The longest the floating tab's title runs before it scrolls.
    static let titleWidth: CGFloat = 112

    var body: some View {
        let playing = music.nowPlaying?.playing ?? false
        // Measured against the black island; on the floating glass the title carries the text, not the tint.
        let tint = NotchMusicTint(average: music.accent, attached: true, colorScheme: .dark, contrast: contrast)
        let waveform = NotchWaveform(playing: playing, color: tint.color, animated: animated && !reduceMotion)
            .frame(width: NotchWaveform.size.width, height: NotchWaveform.size.height)
        if islandGlyph == nil, showsTitle, let title = music.nowPlaying?.title {
            HStack(spacing: 6) {
                waveform
                NotchFittedMarquee(text: title, maximumWidth: Self.titleWidth, animated: animated && !reduceMotion)
            }
        } else {
            waveform
        }
    }
}

/// A marquee as wide as its text, up to `maximumWidth`, so a short title doesn't leave a gap on the tab.
private struct NotchFittedMarquee: View {
    let text: String
    let maximumWidth: CGFloat
    let animated: Bool
    @State private var natural: CGFloat = 0

    var body: some View {
        NotchMarqueeText(text: text, font: .callout, color: .secondary, animated: animated)
            .frame(width: min(maximumWidth, max(1, natural.rounded(.up))))
            .background(alignment: .leading) {
                Text(text).font(.callout).lineLimit(1).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { natural = $0 }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Waveform

// Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: soft bars looping on Core Animation keyframes with
// staggered durations and phases, settling smoothly from their current height on pause (Veylit's `Waveform` and
// `WaveformLayerView` in src/Design.swift). Eave adds the flat, dimmed paused state, stops the loops while the view
// is off screen and holds a still pattern without motion.

/// Five soft bars in the artwork tint. Playing, they loop in the window server's render loop, so the app does no
/// per-frame work; paused, they settle flat and dim. Without motion (Reduce Motion or **Animate** off) a playing
/// waveform holds a still pattern.
struct NotchWaveform: NSViewRepresentable {
    static let size = CGSize(width: 22, height: 14)

    var playing: Bool
    var color: Color
    var animated = true

    func makeNSView(context: Context) -> NotchWaveformView { NotchWaveformView() }

    func updateNSView(_ view: NotchWaveformView, context: Context) {
        view.update(playing: playing, animated: animated, color: NSColor(color))
    }
}

final class NotchWaveformView: NSView {
    private static let barCount = 5
    /// Each bar's loop, as fractions of the full height.
    private static let patterns: [[CGFloat]] = [[0.35, 1.0, 0.5, 0.85, 0.35], [0.6, 0.3, 0.95, 0.45, 0.6],
                                                [0.3, 0.75, 0.4, 1.0, 0.3], [0.8, 0.45, 0.7, 0.3, 0.8],
                                                [0.4, 0.9, 0.3, 0.6, 0.4]]
    /// The still pattern without motion.
    private static let still: [CGFloat] = [0.45, 0.8, 0.6, 0.95, 0.5]
    private static let flat: CGFloat = 0.18
    private static let pausedOpacity: Float = 0.4

    private let bars = (0..<NotchWaveformView.barCount).map { _ in CALayer() }
    private var color = NSColor.white
    private var playing = false
    private var animated = true
    private var configured = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for bar in bars {
            bar.backgroundColor = color.cgColor
            bar.transform = CATransform3DMakeScale(1, Self.flat, 1)
            layer?.addSublayer(bar)
        }
        // The activity's label already says what's playing; the bars are decoration.
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NotchWaveform.size }

    override func layout() {
        super.layout()
        let count = CGFloat(bars.count)
        let width = max(2, min(3, bounds.width / (count * 2)))
        let gap = (bounds.width - width * count) / max(1, count - 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
    }

    func update(playing: Bool, animated: Bool, color: NSColor) {
        if color != self.color {
            self.color = color
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            bars.forEach { $0.backgroundColor = color.cgColor }
            CATransaction.commit()
        }
        guard !configured || playing != self.playing || animated != self.animated else { return }
        let settles = configured && self.playing && !playing
        configured = true
        self.playing = playing
        self.animated = animated
        apply(settling: settles)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Off screen nothing draws, so the loops come off; they start again from a fresh phase when it returns.
        apply(settling: false)
    }

    private func apply(settling: Bool) {
        let looping = playing && animated && window != nil
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        layer?.opacity = playing ? 1 : Self.pausedOpacity
        CATransaction.commit()
        for (index, bar) in bars.enumerated() {
            if looping {
                guard bar.animation(forKey: "wave") == nil else { continue }
                bar.removeAnimation(forKey: "settle")
                let wave = CAKeyframeAnimation(keyPath: "transform.scale.y")
                wave.values = Self.patterns[index % Self.patterns.count]
                wave.keyTimes = [0, 0.25, 0.5, 0.75, 1]
                wave.calculationMode = .cubic
                wave.duration = 0.95 + Double(index) * 0.18
                wave.repeatCount = .infinity
                wave.beginTime = CACurrentMediaTime() - Double(index) * 0.21
                bar.add(wave, forKey: "wave")
                continue
            }
            let target = playing ? Self.still[index % Self.still.count] : Self.flat
            // Settle smoothly from wherever the bar is right now.
            let current = (bar.presentation()?.value(forKeyPath: "transform.scale.y") as? CGFloat) ?? target
            bar.removeAnimation(forKey: "wave")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.transform = CATransform3DMakeScale(1, target, 1)
            CATransaction.commit()
            if settling && animated {
                let settle = CABasicAnimation(keyPath: "transform.scale.y")
                settle.fromValue = current
                settle.toValue = target
                settle.duration = 0.3
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bar.add(settle, forKey: "settle")
            }
        }
    }
}
