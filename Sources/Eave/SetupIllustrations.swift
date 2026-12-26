import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): each step's animated illustration. They're decorative (hidden from VoiceOver), draw
// only synthetic content, loop through `SetupLoop` and hold a still frame under Reduce Motion.

// MARK: Step illustrations

/// Welcome: the notch springs open into the island, then settles back, over what Eave brings together.
struct SetupWelcomeArt: View {
    private let features: [(String, String, Color)] = [
        ("timer", "Focus", JColor.focus), ("checklist", "Tasks", JColor.googleTasks),
        ("calendar", "Calendar", Color(nsColor: .systemRed)), ("music.note", "Music", Color(nsColor: .systemPink)),
        ("tray.fill", "Shelf", Color(nsColor: .systemTeal)), ("sparkles", "Agents", Color(nsColor: .systemPurple)),
    ]
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        SetupScreen {
            island
        }
        .overlay(alignment: .bottom) {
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
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 10)
                    .animation(reduceMotion || gallery ? nil : .spring(response: 0.5, dampingFraction: 0.8)
                        .delay(0.5 + Double(index) * 0.08), value: shown)
                }
            }
            .padding(.bottom, 22)
        }
        .onAppear { shown = true }
    }

    private var island: some View {
        SetupLoop(phases: [false, true, true], still: true, animation: { $0 ? SetupMotion.island.delay(0.9) : SetupMotion.island.delay(1.6) }) { open in
            SetupIsland(expanded: open, open: CGSize(width: 360, height: 124), animation: nil) { expanded in
                if expanded {
                    SetupOpenIsland().transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                } else {
                    SetupIslandEars {
                        Image(systemName: "timer").foregroundStyle(JColor.focus)
                    } trailing: {
                        Text("18:24").monospacedDigit()
                    }
                    .transition(.opacity)
                }
            }
        }
    }
}

/// Appearance: light and dark window previews, the chosen one lifted, and the command bar typing a capture.
struct SetupBasicsArt: View {
    let appearance: WorkspaceAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            SetupTintCard(tint: SetupStep.basics.tint)
            HStack(spacing: 18) {
                HStack(spacing: -26) {
                    window(dark: false, chosen: appearance != .dark)
                    window(dark: true, chosen: appearance != .light)
                }
                commandBar
            }
            .padding(.horizontal, 20)
        }
        .animation(SetupMotion.step(reduceMotion: reduceMotion), value: appearance)
    }

    private func window(dark: Bool, chosen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 5, height: 5) }
            }
            Text("Today").font(.system(size: 11, weight: .bold))
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 4) {
                    Circle().stroke(lineWidth: 1).frame(width: 7, height: 7)
                    Capsule().frame(width: row == 1 ? 46 : 62, height: 4).opacity(0.5)
                }
            }
        }
        .foregroundStyle(dark ? Color.white : Color.black.opacity(0.8))
        .padding(10)
        .frame(width: 112, height: 96, alignment: .topLeading)
        .background(dark ? Color(white: 0.14) : Color.white, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.black.opacity(dark ? 0.5 : 0.1)) }
        .shadow(color: .black.opacity(chosen ? 0.25 : 0.08), radius: chosen ? 10 : 3, y: chosen ? 6 : 1)
        .scaleEffect(chosen ? 1 : 0.88)
        .opacity(chosen ? 1 : 0.6)
        .zIndex(chosen ? 1 : 0)
    }

    private var commandBar: some View {
        SetupLoop(phases: [0, 1, 2, 3], still: 3, animation: { _ in .easeOut(duration: 0.25).delay(0.6) }) { phase in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text(["", "Read ch", "Read chapter 4 tom", "Read chapter 4 tomorrow"][phase])
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌃⌥Space").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.background.opacity(0.9), in: .rect(cornerRadius: 9))
                HStack(spacing: 6) {
                    Image(systemName: "checklist").foregroundStyle(JColor.googleTasks)
                    Text("New task · Tomorrow").font(.system(size: 10, weight: .medium))
                    Spacer()
                    Text("↩").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(JColor.accent.opacity(0.14), in: .rect(cornerRadius: 7))
                .opacity(phase == 3 ? 1 : 0)
            }
            .padding(8)
            .frame(width: 252)
            .background(.regularMaterial, in: .rect(cornerRadius: 13))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        }
    }
}

/// Modules: the open island's strip in the chosen order, the selection stepping through it.
struct SetupModulesArt: View {
    let modules: [NotchModule]

    var body: some View {
        SetupScreen(tint: SetupStep.modules.tint) {
            let shown = Array(modules.prefix(9))
            SetupIsland(expanded: true, open: CGSize(width: 380, height: 104)) { _ in
                VStack(spacing: 10) {
                    if shown.isEmpty {
                        Text("No modules shown").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.62))
                            .padding(.top, 40)
                    } else {
                        SetupLoop(phases: Array(shown.indices), still: 0, animation: { _ in .spring(response: 0.34, dampingFraction: 0.9).delay(0.9) }) { index in
                            VStack(spacing: 10) {
                                SetupModuleStrip(modules: shown, selected: index)
                                Label(shown[min(index, shown.count - 1)].rawValue, systemImage: shown[min(index, shown.count - 1)].icon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .contentTransition(.opacity)
                            }
                        }
                        .padding(.top, 30)
                    }
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.9), value: modules)
        }
    }
}

/// Live activities: the closed island widening for one peek after another.
struct SetupActivitiesArt: View {
    private struct Peek: Equatable {
        let symbol: String
        let tint: Color
        let text: String
        let kind: String
        let width: CGFloat
    }

    private let peeks = [
        Peek(symbol: "video.fill", tint: Color(nsColor: .systemGreen), text: "Standup in 4 min", kind: "Meeting countdown", width: 280),
        Peek(symbol: "battery.25percent", tint: Color(nsColor: .systemRed), text: "20% · 38 min", kind: "Low battery", width: 260),
        Peek(symbol: "mic.fill", tint: Color(nsColor: .systemOrange), text: "In use", kind: "Microphone in use", width: 230),
        Peek(symbol: "moon.fill", tint: Color(nsColor: .systemIndigo), text: "Focus", kind: "Focus mode", width: 230),
        Peek(symbol: "timer", tint: JColor.focus, text: "18:24", kind: "Timer", width: 220),
    ]

    var body: some View {
        SetupScreen(tint: SetupStep.activities.tint) {
            SetupLoop(phases: Array(peeks.indices), still: 1, animation: { _ in SetupMotion.island.delay(1.2) }) { index in
                let peek = peeks[index]
                VStack(spacing: 26) {
                    SetupIsland(expanded: false, closed: CGSize(width: peek.width, height: 28), animation: nil) { _ in
                        SetupIslandEars {
                            Image(systemName: peek.symbol).foregroundStyle(peek.tint)
                                .contentTransition(.symbolEffect(.replace))
                        } trailing: {
                            Text(peek.text).contentTransition(.opacity)
                        }
                    }
                    VStack(spacing: 10) {
                        Text(peek.kind)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.opacity)
                        HStack(spacing: 14) {
                            ForEach(Array(peeks.enumerated()), id: \.offset) { other, item in
                                Image(systemName: item.symbol)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(other == index ? item.tint : .white.opacity(0.45))
                                    .frame(width: 28, height: 28)
                                    .background(.white.opacity(other == index ? 0.2 : 0.08), in: Circle())
                                    .scaleEffect(other == index ? 1.1 : 1)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Focus: a progress ring filling with Pomodoro rounds beneath it.
struct SetupFocusArt: View {
    let minutes: Int
    let rounds: Int

    var body: some View {
        ZStack {
            SetupTintCard(tint: JColor.focus)
            HStack(spacing: 28) {
                SetupLoop(phases: [0.18, 0.72], still: 0.62, animation: { $0 > 0.5 ? .easeInOut(duration: 2.4) : .easeInOut(duration: 0.6).delay(0.4) }) { fraction in
                    ZStack {
                        Circle().stroke(JColor.focus.opacity(0.2), lineWidth: 9)
                        Circle().trim(from: 0, to: fraction)
                            .stroke(JColor.focus.gradient, style: .init(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\(minutes):00").font(JFont.timer(22)).monospacedDigit()
                            Text("Focus").font(JFont.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 104, height: 104)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(0..<min(rounds, 8), id: \.self) { round in
                            Capsule().fill(round < 2 ? JColor.focus : JColor.focus.opacity(0.25)).frame(width: 18, height: 6)
                        }
                    }
                    Label("Short break next", systemImage: "cup.and.saucer.fill")
                        .font(JFont.caption.weight(.medium)).foregroundStyle(JColor.shortBreak)
                    Label("Then a final break", systemImage: "leaf.fill")
                        .font(JFont.caption.weight(.medium)).foregroundStyle(JColor.longBreak)
                }
            }
        }
    }
}

/// Notifications: a deadline nudge sliding in, the bell ringing beside it.
struct SetupNotificationsArt: View {
    var body: some View {
        ZStack {
            SetupTintCard(tint: SetupStep.notifications.tint)
            HStack(spacing: 22) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 40))
                    .symbolRenderingMode(.multicolor)
                    .symbolEffect(.wiggle, options: .repeat(.periodic(delay: 2)))
                SetupLoop(phases: [false, true], still: true, animation: { $0 ? .spring(response: 0.4, dampingFraction: 0.8).delay(0.5) : .easeIn(duration: 0.3).delay(2.6) }) { shown in
                    HStack(alignment: .top, spacing: 8) {
                        Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Eave").font(.system(size: 11, weight: .semibold))
                                Spacer()
                                Text("now").font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Text("Problem Set 3 is due in 3 hours").font(.system(size: 11))
                            Text("You have a free hour at 2 PM.").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(width: 260)
                    .background(.regularMaterial, in: .rect(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .offset(x: shown ? 0 : 60)
                    .opacity(shown ? 1 : 0)
                }
            }
        }
    }
}

/// Accounts: each source joining Eave, with a check once it's connected.
struct SetupAccountsArt: View {
    let connected: [Bool]
    private let sources: [(String, Color)] = [("checklist", JColor.googleTasks), ("calendar", Color(nsColor: .systemRed)),
                                              ("graduationcap.fill", JColor.canvas), ("list.bullet", JColor.reminders)]

    var body: some View {
        ZStack {
            SetupTintCard(tint: SetupStep.accounts.tint)
            HStack(spacing: 0) {
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    let on = connected.indices.contains(index) && connected[index]
                    VStack(spacing: 6) {
                        SetupTile(symbol: source.0, tint: source.1, size: 40)
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: on ? "checkmark.circle.fill" : "plus.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white, on ? JColor.complete : Color.gray)
                                    .contentTransition(.symbolEffect(.replace))
                                    .offset(x: 5, y: -5)
                            }
                        SetupLoop(phases: [0.0, 1.0], still: 1.0, animation: { _ in .easeInOut(duration: 1.2).delay(Double(index) * 0.15) }) { flow in
                            Capsule().fill(source.1.opacity(on ? 0.8 : 0.3))
                                .frame(width: 3, height: 30)
                                .mask(alignment: .top) { Rectangle().frame(height: 30 * flow) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 40)
            Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                .offset(y: 44)
        }
    }
}

/// Music and weather: album art and a live waveform on the closed island, with the forecast beside it.
struct SetupMediaArt: View {
    let weather: Bool

    var body: some View {
        SetupScreen(tint: SetupStep.media.tint) {
            VStack(spacing: 14) {
                SetupIsland(expanded: false, closed: CGSize(width: 250, height: 28)) { _ in
                    SetupIslandEars {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 18, height: 18)
                    } trailing: {
                        SetupLoop(phases: [0, 1, 2], still: 1, animation: { _ in .easeInOut(duration: 0.35) }) { phase in
                            HStack(spacing: 2) {
                                ForEach(0..<5, id: \.self) { bar in
                                    Capsule().fill(Color.pink)
                                        .frame(width: 2.5, height: [[5, 9, 12, 7, 4], [10, 5, 8, 12, 6], [7, 12, 5, 9, 11]][phase][bar])
                                }
                            }
                            .frame(height: 14)
                        }
                    }
                }
                HStack(spacing: 10) {
                    chip("sun.max.fill", weather ? "72° Sunny" : "Weather off", tint: .yellow, on: weather)
                    chip("camera.fill", "Mirror on demand", tint: Color(nsColor: .systemGreen), on: true)
                }
            }
        }
    }

    private func chip(_ symbol: String, _ text: String, tint: Color, on: Bool) -> some View {
        Label {
            Text(text).foregroundStyle(.white)
        } icon: {
            Image(systemName: symbol).foregroundStyle(on ? tint : .gray)
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.45), in: Capsule())
        .contentTransition(.opacity)
        .animation(.easeInOut, value: on)
    }
}

/// Shelf: files dropping into the tray one after another.
struct SetupShelfArt: View {
    var body: some View {
        ZStack {
            SetupTintCard(tint: SetupStep.shelf.tint)
            SetupLoop(phases: [0, 1, 2, 3], still: 3, animation: { $0 == 0 ? .easeOut(duration: 0.2).delay(1.4) : .spring(response: 0.45, dampingFraction: 0.7).delay(0.35) }) { dropped in
                ZStack(alignment: .bottom) {
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { index in
                            Image(systemName: ["doc.richtext.fill", "photo.fill", "doc.on.clipboard.fill"][index])
                                .font(.system(size: 28))
                                .foregroundStyle(.white, [Color.blue, .orange, .teal][index])
                                .symbolRenderingMode(.palette)
                                .offset(y: index < dropped ? 0 : -70)
                                .opacity(index < dropped ? 1 : 0)
                        }
                    }
                    .padding(.bottom, 70)
                    Image(systemName: "tray.fill")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(SetupStep.shelf.tint.gradient)
                        .symbolEffect(.bounce, value: dropped)
                }
                .frame(height: 140)
            }
        }
    }
}

/// Privacy: the open island with titles redacted, a shield and Touch ID.
struct SetupPrivacyArt: View {
    let touchID: Bool

    var body: some View {
        SetupScreen(tint: SetupStep.privacy.tint) {
            SetupIsland(expanded: true, open: CGSize(width: 320, height: 104)) { _ in
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach([120, 84, 104] as [CGFloat], id: \.self) { width in
                            Capsule().fill(.white.opacity(0.22)).frame(width: width, height: 7)
                        }
                    }
                    Spacer()
                    SetupLoop(phases: [false, true], still: true, animation: { _ in .easeInOut(duration: 1.1) }) { pulse in
                        Image(systemName: touchID ? "touchid" : "eye.slash.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(SetupStep.privacy.tint)
                            .scaleEffect(pulse ? 1.06 : 0.94)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 40)
            }
        }
    }
}

/// All set: the island blooms open with a glow and a seal.
struct SetupFinishArt: View {
    var body: some View {
        SetupScreen(tint: SetupStep.finish.tint) {
            SetupLoop(phases: [false, true], still: true, animation: { $0 ? .spring(response: 0.5, dampingFraction: 0.7).delay(0.3) : nil }) { open in
                SetupIsland(expanded: open, open: CGSize(width: 300, height: 112), animation: nil) { expanded in
                    if expanded {
                        VStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(JColor.complete)
                                .symbolEffect(.bounce, value: open)
                            Text("You’re all set").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        }
                        .padding(.top, 34)
                        .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .top)))
                    }
                }
                .background {
                    // A soft glow under the island. A gradient rather than a blur, so it also draws in a capture.
                    Ellipse()
                        .fill(RadialGradient(colors: [JColor.complete.opacity(0.55), JColor.complete.opacity(0)],
                                             center: .center, startRadius: 0, endRadius: 170))
                        .frame(width: 420, height: 300)
                        .opacity(open ? 1 : 0)
                }
            }
        }
    }
}
