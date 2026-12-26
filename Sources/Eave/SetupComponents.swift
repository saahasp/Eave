import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): the page layout, grouped rows and permission cards every step uses.

/// One step: the step's content, chosen by step.
struct SetupStepView: View {
    let step: SetupStep
    let setup: SetupCoordinator
    let services: SetupServices
    let close: () -> Void

    var body: some View {
        switch step {
        case .welcome: SetupWelcomeStep(setup: setup, close: close)
        case .basics: SetupBasicsStep(services: services)
        case .notch: SetupNotchStep(notch: services.notch)
        case .modules: SetupModulesStep(notch: services.notch)
        case .activities: SetupActivitiesStep(notch: services.notch)
        case .focus: SetupFocusStep(model: services.model)
        case .notifications: SetupNotificationsStep(model: services.model, nudges: services.nudges)
        case .accounts: SetupAccountsStep(services: services)
        case .media: SetupMediaStep(notch: services.notch)
        case .shelf: SetupShelfStep(notch: services.notch)
        case .privacy: SetupPrivacyStep(notch: services.notch)
        case .finish: SetupFinishStep(setup: setup, services: services, close: close)
        }
    }
}

/// A settings step: an illustration, a title and a line of copy, then the live controls.
struct SetupPage<Illustration: View, Content: View>: View {
    let step: SetupStep
    let title: String
    let subtitle: String
    /// Steps with their own scrolling list (Modules) turn the page's scroll view off.
    var scrolls = true
    @ViewBuilder var illustration: Illustration
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            illustration
                .frame(maxWidth: .infinity)
                .frame(height: SetupLayout.illustrationHeight)
                .clipShape(.rect(cornerRadius: JRadius.section))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(JFont.title)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(JFont.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, JSpace.l)
            .padding(.bottom, JSpace.s)
            if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: JSpace.m) { content }
                        .padding(.vertical, JSpace.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
                .scrollContentBackground(.hidden)
            } else {
                VStack(alignment: .leading, spacing: JSpace.m) { content }
                    .padding(.vertical, JSpace.s)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.horizontal, SetupLayout.inset)
        .padding(.top, SetupLayout.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

enum SetupLayout {
    static let inset: CGFloat = 28
    static let top: CGFloat = 22
    static let illustrationHeight: CGFloat = 150
}

/// Rows in one rounded card, divided by hairlines, with an optional caption above.
struct SetupGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(JFont.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.leading, JSpace.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().padding(.leading, 42) }
                        row
                    }
                }
            }
            .background(Color.primary.opacity(contrast == .increased ? 0.07 : 0.04), in: .rect(cornerRadius: JRadius.row + 2))
            .overlay {
                RoundedRectangle(cornerRadius: JRadius.row + 2)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.45 : 0.07))
            }
            if let footer {
                Text(footer).font(JFont.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, JSpace.xs)
            }
        }
    }
}

/// One row: a tinted symbol tile, a title with an optional line of detail, and a trailing control.
struct SetupRow<Control: View>: View {
    let symbol: String
    var tint: Color = JColor.accent
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 10) {
            SetupTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(JFont.body)
                if let detail {
                    Text(detail).font(JFont.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }
}

/// A row whose control is a switch. The switch carries the row's title for VoiceOver.
struct SetupToggleRow: View {
    let symbol: String
    var tint: Color = JColor.accent
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SetupRow(symbol: symbol, tint: tint, title: title, detail: detail) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.eaveSwitch)
                .controlSize(.small)
                .accessibilityHint(detail ?? "")
        }
    }
}

/// A small rounded square with a white symbol, like System Settings.
struct SetupTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: .rect(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

/// The one action a step is built around, such as turning the notch on: a large card with a switch.
struct SetupHeroToggle: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @Binding var isOn: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: JSpace.m) {
            SetupTile(symbol: symbol, tint: isOn ? tint : .gray, size: 36)
                .symbolEffect(.bounce, value: isOn)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(JFont.headline)
                Text(detail).font(JFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.eaveSwitch)
                .accessibilityHint(detail)
        }
        .padding(JSpace.m)
        .background(tint.opacity(isOn ? (contrast == .increased ? 0.2 : 0.11) : 0.04), in: .rect(cornerRadius: JRadius.row + 2))
        .overlay {
            RoundedRectangle(cornerRadius: JRadius.row + 2)
                .strokeBorder(tint.opacity(isOn ? 0.45 : contrast == .increased ? 0.45 : 0.12))
        }
        .animation(.easeInOut(duration: 0.25), value: isOn)
    }
}

/// A permission or account card: what it's for, its live status in words and a symbol, and one button.
struct SetupStatusCard<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let status: SetupStatus
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: JSpace.m) {
            SetupTile(symbol: symbol, tint: tint, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: JSpace.s) {
                    Text(title).font(JFont.body.weight(.semibold))
                    SetupStatusLabel(status: status)
                }
                Text(detail).font(JFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: JSpace.s) { actions }
                .fixedSize()
        }
        .padding(JSpace.m)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: JRadius.row + 2))
        .overlay { RoundedRectangle(cornerRadius: JRadius.row + 2).strokeBorder(Color.primary.opacity(0.07)) }
    }
}

/// A status in words, with a symbol and color so color is never the only signal.
struct SetupStatus: Equatable {
    enum Tone { case on, off, working, attention }
    let text: String
    let tone: Tone

    static func on(_ text: String) -> Self { .init(text: text, tone: .on) }
    static func off(_ text: String) -> Self { .init(text: text, tone: .off) }
    static func working(_ text: String) -> Self { .init(text: text, tone: .working) }
    static func attention(_ text: String) -> Self { .init(text: text, tone: .attention) }
}

struct SetupStatusLabel: View {
    let status: SetupStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Label {
            Text(status.text)
        } icon: {
            Image(systemName: symbol)
                .symbolEffect(.rotate, isActive: status.tone == .working && !reduceMotion)
        }
        .font(JFont.caption.weight(.medium))
        .foregroundStyle(color)
        .contentTransition(.opacity)
        .lineLimit(1)
        .animation(.easeInOut(duration: 0.2), value: status)
    }

    private var symbol: String {
        switch status.tone {
        case .on: "checkmark.circle.fill"
        case .off: "circle.dashed"
        case .working: "arrow.triangle.2.circlepath"
        case .attention: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch status.tone {
        case .on: JColor.complete
        case .off, .working: .secondary
        case .attention: JColor.attention
        }
    }
}

// MARK: Looping illustrations

/// Cycles `phases` for an illustration. Under Reduce Motion it holds `still`, and the gallery renders `still` too so
/// captures are deterministic.
struct SetupLoop<Phase: Equatable, Content: View>: View {
    let phases: [Phase]
    let still: Phase
    var animation: (Phase) -> Animation? = { _ in SetupMotion.island }
    @ViewBuilder var content: (Phase) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        if reduceMotion || gallery {
            content(still)
        } else {
            PhaseAnimator(phases, content: content, animation: animation)
        }
    }
}

/// The illustration card's backdrop: a desktop-like wallpaper, the same in light and dark so the black island reads.
struct SetupWallpaper: View {
    var tint: Color = Color(nsColor: .systemIndigo)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.26), Color(red: 0.20, green: 0.14, blue: 0.36)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [tint.opacity(0.55), .clear], center: .bottomLeading, startRadius: 0, endRadius: 320)
            RadialGradient(colors: [Color(nsColor: .systemPink).opacity(0.28), .clear], center: .topTrailing,
                           startRadius: 0, endRadius: 280)
        }
    }
}

/// A soft card in the step's color, for illustrations that aren't about the notch.
struct SetupTintCard: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Rectangle().fill(tint.opacity(scheme == .dark ? 0.22 : 0.14))
            RadialGradient(colors: [tint.opacity(scheme == .dark ? 0.35 : 0.25), .clear], center: .topLeading,
                           startRadius: 0, endRadius: 340)
        }
        .overlay { RoundedRectangle(cornerRadius: JRadius.section).strokeBorder(tint.opacity(0.18)) }
    }
}
