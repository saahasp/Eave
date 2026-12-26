import AppKit
import EaveDomain
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). The Music module, its second player row and the Now
// Playing row. The playback service is NotchMusic.swift; the module's visual pieces (palette, buttons, scrubber,
// marquee, glow, tilt, flip) are NotchMusicStyle.swift; the now-playing activity's waveform is NotchWaveform.swift.

extension NotchModuleLayout {
    static let music = NotchModuleLayout(naturalSize: CGSize(width: 640, height: 214), sizesItself: true,
                                         showsNowPlaying: false)
    /// The second player row and the space above it.
    static let musicSecondPlayerHeight: CGFloat = NotchSecondPlayerRow.height + JSpace.s
}

struct NotchMusicModule: View {
    let controller: NotchController

    var body: some View {
        let music = controller.music
        let height = NotchModuleLayout.music.naturalSize.height
            + (music.track != nil && music.other != nil ? NotchModuleLayout.musicSecondPlayerHeight : 0)
        ScrollView {
            NotchMusicView(music: music, attached: controller.presentation.attachment != .detached,
                           animated: controller.settings.animated)
        }
        .scrollBounceBehavior(.basedOnSize)
        // The artwork's glow and badge bleed past the row, the way light spills on the black panel.
        .scrollClipDisabled()
        .onChange(of: height, initial: true) { _, height in controller.sizeExpandedModule(.music, height: height) }
    }
}

/// The artwork accent as a control tint: the artwork's average color, adjusted for 3:1 contrast against the panel
/// (4.5:1 with Increase Contrast), or the system accent for near-grey artwork and tracks without art.
struct NotchMusicTint {
    let color: Color
    /// The glyph color for a control filled with `color`.
    let foreground: Color
    /// True when `color` comes from the artwork rather than the system-accent fallback.
    let fromArtwork: Bool

    init(average: AccentRGB?, attached: Bool, colorScheme: ColorScheme, contrast: ColorSchemeContrast) {
        // Attached panels are black. The floating glass is close to these greys in each appearance.
        let background: AccentRGB = attached ? .black
            : colorScheme == .dark ? AccentRGB(red: 0.14, green: 0.14, blue: 0.15) : AccentRGB(red: 0.93, green: 0.93, blue: 0.94)
        let minimum = contrast == .increased ? ArtworkAccent.increasedContrast : ArtworkAccent.minimumContrast
        let fallback = NSColor.controlAccentColor.usingColorSpace(.sRGB).map {
            AccentRGB(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent)
        } ?? AccentRGB(red: 0, green: 0.48, blue: 1)
        let artwork = average.flatMap { ArtworkAccent.tint(from: $0, background: background, minimumContrast: minimum) }
        let tint = artwork ?? ArtworkAccent.adjusted(fallback, against: background, minimumContrast: minimum)
        color = Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue)
        foreground = ArtworkAccent.foreground(on: tint) == .black ? .black : .white
        fromArtwork = artwork != nil
    }

    /// The artist line and time labels: the artwork tint, or the palette's secondary text for grey or missing art
    /// (the system accent would read as a link).
    func text(_ palette: NotchPalette) -> Color { fromArtwork ? color : palette.secondary }
}

struct NotchNowPlayingView: View {
    let music: NotchMusic
    let openMusic: () -> Void
    @Environment(\.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let track = music.track, track.playing {
            // Measured against the floating panel's grey, which is stricter than the black notch.
            let tint = NotchMusicTint(average: music.accent, attached: false, colorScheme: colorScheme, contrast: contrast)
            HStack(spacing: 8) {
                NotchTrackArtwork(artwork: music.artwork, size: 28, radius: 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(track.title).font(.callout.weight(.semibold)).lineLimit(1)
                    if !track.artist.isEmpty {
                        Text(track.artist).font(.caption.weight(.medium))
                            .foregroundStyle(tint.fromArtwork ? AnyShapeStyle(tint.color) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button { music.send(.pause, playerPID: track.pid) } label: {
                    Image(systemName: "pause.fill").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(NotchIconButtonStyle.transport(size: 28))
                .disabled(music.commandRunning)
                .accessibilityLabel("Pause playback")
                .help("Pause playback")
                Button(action: openMusic) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .buttonStyle(NotchIconButtonStyle.transport(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Open Music controls")
                .help("Open Music controls")
            }
            .environment(\.notchPalette, NotchPalette(environment, onBlack: false))
        }
    }
}

private struct NotchTrackArtwork: View {
    let artwork: NSImage?
    let size: CGFloat
    var radius: CGFloat?
    var placeholder: Color = .primary.opacity(0.08)
    var glyph: Color = .secondary

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? size / 8, style: .continuous)
        Group {
            if let artwork {
                Image(nsImage: artwork).resizable().interpolation(.high).scaledToFill()
            } else {
                Image(systemName: "music.note").font(.system(size: size * 0.32, weight: .medium))
                    .foregroundStyle(glyph)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(placeholder)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

struct NotchMusicView: View {
    let music: NotchMusic
    var attached = true
    /// The notch's Animate changes setting. Motion also stops under Reduce Motion.
    var animated = true
    @Environment(\.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var showsOptions = false

    /// As tall as the content row, like Atoll's player.
    static let artworkSide: CGFloat = 120

    private var motion: Bool { animated && !reduceMotion }
    private var palette: NotchPalette { NotchPalette(environment, onBlack: attached) }

    var body: some View {
        Group {
            if let track = music.track {
                player(track, tint: NotchMusicTint(average: music.accent, attached: attached, colorScheme: colorScheme,
                                                   contrast: contrast))
            } else {
                emptyPlayer
            }
        }
        .environment(\.notchPalette, palette)
    }

    private func player(_ track: NotchMusic.Track, tint: NotchMusicTint) -> some View {
        let palette = palette
        return VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack(alignment: .top, spacing: 14) {
                NotchMusicArtwork(music: music, track: track, side: Self.artworkSide, motion: motion,
                                  glows: palette.onBlack && !reduceTransparency)

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 1) {
                        NotchMarqueeText(text: track.title, font: .headline, color: palette.primary, animated: motion)
                        if !track.artist.isEmpty {
                            NotchMarqueeText(text: track.artist, font: .headline.weight(.medium),
                                             color: tint.text(palette), animated: motion)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(track.artist.isEmpty ? track.title : "\(track.title), \(track.artist)")

                    NotchPlaybackTimeline(track: track, canSeek: music.canSeek(track), commandRunning: music.commandRunning,
                                          labelColor: tint.text(palette), glides: motion) {
                        music.seek(to: $0, in: track)
                    }
                    .id(track.identity)
                    .padding(.top, 8)

                    Spacer(minLength: JSpace.xs)
                    controls(track, tint: tint)
                }
                .padding(.top, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: Self.artworkSide)
            // Room for the badge that hangs off the artwork's corner.
            .padding(.bottom, 10)

            if let other = music.other {
                NotchSecondPlayerRow(music: music, other: other, motion: motion)
                    .padding(.top, JSpace.s - JSpace.xs)
                    .transition(.opacity.combined(with: .offset(y: motion ? 6 : 0)))
            }

            if let message = music.message ?? (music.outputs.failed ? "macOS didn’t switch the audio output." : nil) {
                Text(message).font(JFont.caption).foregroundStyle(palette.secondary)
            }
        }
        .onChange(of: track.identity.pid) { _, _ in showsOptions = false }
        .animation(motion ? .smooth(duration: 0.3) : nil, value: music.other?.player)
    }

    /// Transport by default; the trailing button swaps in volume, output and favorite in the same row.
    private func controls(_ track: NotchMusic.Track, tint: NotchMusicTint) -> some View {
        ZStack {
            if showsOptions {
                options(track, tint: tint)
                    .transition(.opacity.combined(with: .offset(y: motion ? 6 : 0)))
            } else {
                transport(track, tint: tint)
                    .transition(.opacity.combined(with: .offset(y: motion ? -6 : 0)))
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            let title = showsOptions ? "Hide volume and output" : "Show volume and output"
            Button { showsOptions.toggle() } label: {
                Image(systemName: showsOptions ? "xmark" : outputSymbol(track))
                    .font(.system(size: showsOptions ? 11 : 13, weight: .semibold))
                    .foregroundStyle(palette.secondary)
                    .contentTransition(motion ? .symbolEffect(.replace) : .identity)
            }
            .buttonStyle(NotchIconButtonStyle.transport(size: 30))
            .accessibilityLabel(title)
            .accessibilityAddTraits(showsOptions ? .isSelected : [])
            .help(title)
        }
        .animation(motion ? .smooth(duration: 0.25) : nil, value: showsOptions)
        .frame(height: 40)
    }

    private func outputSymbol(_ track: NotchMusic.Track) -> String {
        guard let volume = track.options.volume else { return music.outputs.currentDevice?.symbol ?? "hifispeaker" }
        return volume == 0 ? "speaker.slash" : "speaker.wave.2"
    }

    private func transport(_ track: NotchMusic.Track, tint: NotchMusicTint) -> some View {
        let options = track.options
        return HStack(spacing: JSpace.s) {
            if let shuffle = options.shuffle {
                NotchMusicToggle(title: "Shuffle", icon: "shuffle", on: shuffle, tint: tint.color) {
                    music.send(.shuffle(!shuffle), playerPID: track.pid)
                }
            } else {
                Color.clear.frame(width: 30, height: 30).accessibilityHidden(true)
            }
            NotchSkipButton(forward: false, motion: motion) { music.send(.previous, playerPID: track.pid) }
            Button { music.send(track.playing ? .pause : .play, playerPID: track.pid) } label: {
                Image(systemName: track.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .contentTransition(motion ? .symbolEffect(.replace) : .identity)
            }
            .buttonStyle(NotchIconButtonStyle.transport(size: 40))
            .accessibilityLabel(track.playing ? "Pause playback" : "Play playback")
            .help(track.playing ? "Pause" : "Play")
            NotchSkipButton(forward: true, motion: motion) { music.send(.next, playerPID: track.pid) }
            if let mode = options.repeatMode {
                NotchMusicToggle(title: "Repeat", icon: mode.symbol, on: mode != .off, value: mode.title,
                                 tint: tint.color) {
                    music.send(.repeatMode(mode.next(supportsOne: options.supportsRepeatOne)), playerPID: track.pid)
                }
            } else {
                Color.clear.frame(width: 30, height: 30).accessibilityHidden(true)
            }
        }
        .disabled(music.commandRunning)
        .opacity(music.commandRunning ? 0.55 : 1)
    }

    /// Favorite where the player supports it, then the player's volume and the Mac's output device. The trailing
    /// close button sits over the row's end, so the row leaves room for it.
    private func options(_ track: NotchMusic.Track, tint: NotchMusicTint) -> some View {
        let options = track.options
        return HStack(spacing: JSpace.s) {
            if let favorited = options.favorited {
                NotchMusicToggle(title: "Favorite", icon: favorited ? "star.fill" : "star", on: favorited,
                                 tint: tint.color) {
                    music.send(.favorite(!favorited), playerPID: track.pid)
                }
            }
            if let volume = options.volume {
                NotchVolumeSlider(volume: volume, disabled: music.commandRunning) {
                    music.send(.volume($0), playerPID: track.pid)
                }
                .id(track.identity.pid)
            } else {
                Spacer(minLength: 0)
            }
            NotchOutputPicker(outputs: music.outputs)
            Color.clear.frame(width: 30, height: 30).accessibilityHidden(true)
        }
        .disabled(music.commandRunning)
    }

    private var emptyPlayer: some View {
        let details = emptyDetails
        let palette = palette
        return HStack(alignment: .top, spacing: 14) {
            NotchTrackArtwork(artwork: nil, size: 96, radius: 13, placeholder: palette.placeholder, glyph: palette.tertiary)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: JSpace.xs) {
                    Text(details.title).font(.headline).foregroundStyle(palette.primary)
                    Text(details.description).font(.callout).foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 10) {
                    if details.canConnect {
                        Button(music.connected ? "Check Automation Access…" : "Connect Local Players…", action: music.connect)
                    }
                    Menu("Open Player") {
                        ForEach(NotchPlayer.allCases, id: \.self) { player in
                            Button(player.rawValue) { music.open(player) }
                        }
                    }
                    .fixedSize()
                }
                if let message = music.message {
                    Text(message).font(JFont.caption).foregroundStyle(palette.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyDetails: (title: String, description: String, canConnect: Bool) {
        switch music.status {
        case .checking:
            ("Checking for a player", "Looking for Spotify and Apple Music.", false)
        case .closed:
            ("No player open", "Open Spotify or Apple Music and start playback.", false)
        case .permissionRequired:
            ("Automation access needed", "Connect to a running player. You can review access in System Settings → Privacy & Security → Automation.", true)
        case let .noTrack(player):
            ("No track selected", "Choose something to play in \(player.rawValue).", true)
        case .unavailable, .ready:
            ("Playback unavailable", "Open the player to check playback.", true)
        }
    }
}

/// The square cover with Atoll's states: full size while playing, shrunk to 0.85 under a dark veil while paused, a
/// glow behind it and an accent shadow, a hover tilt and a flip on track change. The player's app icon hangs off the
/// bottom-trailing corner and opens the player.
private struct NotchMusicArtwork: View {
    let music: NotchMusic
    let track: NotchMusic.Track
    let side: CGFloat
    let motion: Bool
    let glows: Bool
    @Environment(\.notchPalette) private var palette
    @State private var badgeShown = false

    var body: some View {
        let key = track.artworkKey
        ZStack {
            if glows {
                ZStack {
                    NotchArtworkGlow(image: music.glow, side: side, visible: track.playing)
                        .id(key)
                        .transition(.opacity)
                }
                .animation(motion ? .easeInOut(duration: 0.45) : nil, value: music.glow)
            }
            ZStack {
                cover
                    .id(key)
                    .transition(.notchArtworkFlip(direction: music.skipDirection, animated: motion))
            }
            .modifier(NotchArtworkTilt(enabled: motion))
        }
        .frame(width: side, height: side)
        .animation(motion ? .spring(response: 0.42, dampingFraction: 0.72) : nil, value: track.playing)
        .animation(.easeInOut(duration: motion ? 0.45 : 0.2), value: key)
        .overlay(alignment: .bottomTrailing) { badge.offset(x: 10, y: 10) }
        .onAppear {
            guard motion else { badgeShown = true; return }
            withAnimation(.bouncy.delay(0.3)) { badgeShown = true }
        }
    }

    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let accent = music.accent.map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) }
        return NotchTrackArtwork(artwork: music.artwork, size: side, radius: 13, placeholder: palette.placeholder,
                                 glyph: palette.tertiary)
            // A hairline keeps dark covers from dissolving into the black panel.
            .overlay { shape.strokeBorder(Color.white.opacity(palette.onBlack ? 0.07 : 0), lineWidth: 1) }
            .overlay {
                // A soft black veil while paused, feathered so it darkens the middle most.
                Rectangle().fill(.black).blur(radius: 50).opacity(track.playing ? 0 : 0.8)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .animation(motion ? .easeInOut(duration: 0.3) : nil, value: music.artwork)
            .scaleEffect(track.playing ? 1 : 0.85)
            .shadow(color: (accent ?? .clear).opacity(palette.onBlack && track.playing ? 0.3 : 0), radius: 14)
    }

    @ViewBuilder private var badge: some View {
        let player = track.player
        Button { music.open(player) } label: {
            Group {
                if let icon = music.icon(for: player) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(white: 0.18), in: .circle)
                }
            }
            .frame(width: 36, height: 36)
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        }
        .buttonStyle(NotchMusicBadgeStyle())
        .scaleEffect(badgeShown ? 1 : 0.4)
        .opacity(badgeShown ? 1 : 0)
        .accessibilityLabel("Open \(player.rawValue)")
        .accessibilityValue(track.playback.rawValue)
        .help("Open \(player.rawValue) · \(track.playback.rawValue)")
    }
}

// Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: the compact row for the player macOS isn't
// following, with its app icon, title and artist on one line and its own play or pause (Veylit's `SecondPlayerRow` in
// src/SecondPlayer.swift). Eave reads the second player over the same AppleEvents as the first and adds a switch.

/// The other player's row under the main player, while Apple Music and Spotify both have a track: its icon, title and
/// artist, a button that makes the module follow it, and its own play or pause.
struct NotchSecondPlayerRow: View {
    nonisolated static let height: CGFloat = 36

    let music: NotchMusic
    let other: NotchMusic.OtherPlayer
    let motion: Bool
    @Environment(\.notchPalette) private var palette

    var body: some View {
        let app = other.player.rawValue
        HStack(spacing: 10) {
            Group {
                if let icon = music.icon(for: other.player) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "music.note").foregroundStyle(palette.tertiary)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            HStack(spacing: 5) {
                Text(other.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primary)
                    .lineLimit(1)
                if !other.artist.isEmpty {
                    Text(other.artist).font(.system(size: 12)).foregroundStyle(palette.tertiary).lineLimit(1)
                        .layoutPriority(-1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(other.artist.isEmpty ? other.title : "\(other.title), \(other.artist)")
            .accessibilityValue(other.playing ? "Playing" : "Paused")
            Spacer(minLength: 6)
            Button { music.switchToOther() } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondary)
            }
            .buttonStyle(NotchIconButtonStyle.transport(size: 26))
            .accessibilityLabel("Show \(app) controls")
            .help("Show \(app) controls")
            Button { music.toggleOther() } label: {
                Image(systemName: other.playing ? "pause.fill" : "play.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .contentTransition(motion ? .symbolEffect(.replace) : .identity)
            }
            .buttonStyle(NotchIconButtonStyle.transport(size: 26))
            .disabled(music.commandRunning)
            .accessibilityLabel(other.playing ? "Pause \(app)" : "Play \(app)")
            .help(other.playing ? "Pause \(app)" : "Play \(app)")
        }
        .padding(.leading, 8).padding(.trailing, 5)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.placeholder))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Also playing: \(app)")
    }
}

/// Previous or next: two triangles that step in the travel direction when pressed.
private struct NotchSkipButton: View {
    let forward: Bool
    let motion: Bool
    let action: () -> Void
    @Environment(\.notchPalette) private var palette
    @State private var presses = 0

    var body: some View {
        let title = forward ? "Next track" : "Previous track"
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: forward ? "forward.fill" : "backward.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.primary)
                .symbolEffect(forward ? WiggleSymbolEffect.wiggle.forward.byLayer : .wiggle.backward.byLayer,
                              options: .speed(1.6), value: motion ? presses : 0)
        }
        .buttonStyle(NotchIconButtonStyle.transport(size: 30))
        .accessibilityLabel(title)
        .help(title)
    }
}

/// A shuffle, repeat or favorite toggle: the glyph takes the tint while on, with a small dot under it (and a border
/// under Increase Contrast), so state isn't shown by color alone.
private struct NotchMusicToggle: View {
    let title: String
    let icon: String
    let on: Bool
    var value: String?
    let tint: Color
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.notchPalette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? tint : palette.secondary)
                .frame(width: 30, height: 30)
                .overlay(alignment: .bottom) {
                    if on { Circle().fill(tint).frame(width: 3, height: 3).padding(.bottom, 3) }
                }
                .overlay {
                    if on && contrast == .increased { Capsule().strokeBorder(tint, lineWidth: 1) }
                }
        }
        .buttonStyle(NotchIconButtonStyle.transport(size: 30))
        .accessibilityLabel(title)
        .accessibilityValue(value ?? (on ? "On" : "Off"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(value ?? "\(title) \(on ? "on" : "off")")
    }
}

/// The player's own volume on a slim capsule. Dragging previews locally and sends once on release; keyboard and
/// VoiceOver steps send at once.
private struct NotchVolumeSlider: View {
    let volume: Int
    let disabled: Bool
    let set: (Int) -> Void
    @Environment(\.notchPalette) private var palette
    @State private var preview: Double?

    var body: some View {
        let shown = preview ?? Double(volume)
        HStack(spacing: JSpace.s) {
            Image(systemName: shown == 0 ? "speaker.slash.fill" : shown < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.secondary)
                .frame(width: 18).accessibilityHidden(true)
            NotchMusicScrubber(fraction: shown / 100, interactive: !disabled, restingHeight: 5, activeHeight: 8,
                               onPreview: { preview = $0 * 100 },
                               onCommit: { set(Int(($0 * 100).rounded())); preview = $0 * 100 })
                .frame(maxWidth: 180)
                .accessibilityElement()
                .accessibilityLabel("Volume")
                .accessibilityValue("\(Int(shown.rounded())) percent")
                .accessibilityAdjustableAction { direction in
                    guard !disabled else { return }
                    let next = min(100, max(0, Int(shown.rounded()) + (direction == .increment ? 5 : -5)))
                    preview = Double(next)
                    set(next)
                }
        }
        .opacity(disabled ? 0.55 : 1)
        .help("Volume")
        .onChange(of: volume) { _, _ in preview = nil }
    }
}

/// The Mac's audio output device. macOS's own default output, switched through CoreAudio.
private struct NotchOutputPicker: View {
    let outputs: AudioOutputs
    @Environment(\.notchPalette) private var palette

    var body: some View {
        Menu {
            if outputs.devices.isEmpty {
                Text("No outputs found")
            } else {
                Picker("Audio output", selection: Binding(get: { outputs.current }, set: { id in
                    if let device = outputs.devices.first(where: { $0.id == id }) { outputs.select(device) }
                })) {
                    ForEach(outputs.devices) { device in
                        Label(device.name, systemImage: device.symbol).tag(Optional(device.id))
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(outputs.currentDevice?.name ?? "Output", systemImage: outputs.currentDevice?.symbol ?? "hifispeaker")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: 150, minHeight: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(palette.secondary)
        .accessibilityLabel("Audio output")
        .accessibilityValue(outputs.currentDevice?.name ?? "Unknown")
        .help("Audio output: \(outputs.currentDevice?.name ?? "Unknown")")
    }
}

/// The progress scrubber with elapsed and remaining time under it. Ticks once a second (the fill glides between
/// ticks) and holds still while paused.
private struct NotchPlaybackTimeline: View {
    let track: NotchMusic.Track
    let canSeek: Bool
    let commandRunning: Bool
    let labelColor: Color
    let glides: Bool
    let seek: (Double) -> Void

    @Environment(\.notchPalette) private var palette
    @State private var preview: Double?
    @State private var dragging = false

    var body: some View {
        Group {
            if track.playing {
                TimelineView(.periodic(from: track.sampledAt, by: 1)) { context in
                    timeline(at: context.date)
                }
            } else {
                timeline(at: track.sampledAt)
            }
        }
        .onChange(of: track.sampledAt) { _, _ in
            if !dragging && !commandRunning { preview = nil }
        }
        .onChange(of: canSeek) { _, supported in
            if !supported {
                dragging = false
                preview = nil
            }
        }
    }

    private func timeline(at date: Date) -> some View {
        let position = preview ?? track.position(at: date)
        let duration = track.duration
        let fraction = PlaybackClock.fraction(position, of: duration)
        let description = "\(NotchPlaybackClock.spoken(position)) elapsed, \(NotchPlaybackClock.spoken(duration)) total"
        let seekable = canSeek && position != nil && duration != nil && !commandRunning
        return VStack(spacing: 6) {
            NotchMusicScrubber(fraction: fraction, interactive: seekable, glides: glides && track.playing && !dragging,
                               onPreview: { value in
                                   guard let duration else { return }
                                   dragging = true
                                   preview = value * duration
                               },
                               onCommit: { value in
                                   dragging = false
                                   guard let duration else { return }
                                   preview = value * duration
                                   seek(value * duration)
                               })
                .accessibilityElement()
                .accessibilityLabel(canSeek ? "Playback position" : "Track progress")
                .accessibilityValue(description)
                .accessibilityAdjustableAction { direction in
                    guard seekable, let position, let duration else { return }
                    let target = min(duration, max(0, position + (direction == .increment ? 10 : -10)))
                    preview = target
                    seek(target)
                }
            HStack {
                Text(PlaybackClock.elapsed(position))
                Spacer()
                Text(PlaybackClock.remaining(position, of: duration))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(labelColor)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Spoken durations for VoiceOver; the visible clock text is `PlaybackClock` (EaveDomain).
private enum NotchPlaybackClock {
    static func spoken(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "unavailable" }
        return Duration.seconds(seconds.rounded(.down))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

// MARK: - Closed-tab content

/// The compact-stats activity's trailing slot. Only this view reads the 5-second value, so the rest of the tab doesn't
/// rebuild with it.
struct NotchCompactStatText: View {
    let stats: SystemStats
    let stat: NotchCompactStat

    var body: some View {
        Group {
            switch stat {
            case .cpu: Text(stats.cpu.map(SystemFormat.percent) ?? "–")
            case .network: Text(stats.network.map { SystemFormat.compactRate($0.down) + "B/s" } ?? "–")
            case .off: EmptyView()
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}
