import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): the page layout, grouped rows, permission cards, entrance motion and buttons every step
// uses.

/// One step: the step's content, chosen by step.
struct SetupStepView: View {
    let step: SetupStep
    let setup: SetupCoordinator
    let services: SetupServices
    let close: () -> Void

    var body: some View {
        switch step {
        case .welcome: SetupWelcomeStep(setup: setup, close: close)
        case .notch: SetupYourNotchStep(notch: services.notch, notched: services.hasNotchedDisplay)
        case .google: SetupGoogleStep(google: services.googleActions)
        case .extras: SetupExtrasStep(setup: setup, services: services)
        case .tour: SetupTourStep(setup: setup, services: services, close: close)
        case .finish: SetupFinishStep(setup: setup, services: services)
        case .basics: SetupBasicsStep(services: services)
        case .notchOptions: SetupNotchStep(notch: services.notch)
        case .modules: SetupModulesStep(notch: services.notch)
        case .activities: SetupActivitiesStep(notch: services.notch)
        case .focus: SetupFocusStep(model: services.model)
        case .notifications: SetupNotificationsStep(model: services.model, nudges: services.nudges)
        case .accounts: SetupAccountsStep(services: services)
        case .media: SetupMediaStep(notch: services.notch)
        case .shelf: SetupShelfStep(notch: services.notch)
        case .privacy: SetupPrivacyStep(notch: services.notch)
        }
    }
}

/// A Customize More step: an illustration, a title and a line of copy, then the live controls.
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A quick-start screen under the stage: a title and a line of copy, then its content, each entering a beat apart.
struct SetupQuickPage<Accessory: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.l) {
            HStack(alignment: .top, spacing: JSpace.m) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(JFont.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(JFont.secondary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory
            }
            .setupEntrance(0)
            content
        }
        .padding(.horizontal, SetupLayout.inset + 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension SetupQuickPage where Accessory == EmptyView {
    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

enum SetupLayout {
    static let inset: CGFloat = 32
    static let topBar: CGFloat = 40
    static let stageGap: CGFloat = 20
    static let illustrationHeight: CGFloat = 150

    /// The stage's height on each quick-start screen. It springs between them with the page.
    static func stageHeight(_ step: SetupStep) -> CGFloat {
        switch step {
        case .welcome: 300
        case .notch: 244
        case .google: 176
        case .extras: 96
        case .tour: 204
        case .finish: 150
        default: illustrationHeight
        }
    }
}

// MARK: Entrance and buttons

/// Content arrives a beat after its page: it rises a few points and fades in, ordered by `order`. Under Reduce Motion
/// it only fades, and the gallery shows it at rest.
private struct SetupEntrance: ViewModifier {
    let order: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 10)
            .onAppear {
                guard !shown else { return }
                guard !gallery else {
                    shown = true
                    return
                }
                withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                              : .spring(response: 0.45, dampingFraction: 0.86).delay(0.08 + Double(order) * 0.05)) {
                    shown = true
                }
            }
    }
}

extension View {
    func setupEntrance(_ order: Int) -> some View { modifier(SetupEntrance(order: order)) }
}

/// The big button a screen is built around (Get Started, Continue with Google, Show Me Around): a tinted capsule that
/// presses in and springs back, and brightens under the pointer.
struct SetupHeroButtonStyle: ButtonStyle {
    var tint: Color = JColor.accent

    func makeBody(configuration: Configuration) -> some View {
        SetupHeroButton(configuration: configuration, tint: tint)
    }
}

private struct SetupHeroButton: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        configuration.label
            .font(JFont.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(minHeight: 40)
            .background {
                Capsule()
                    .fill(tint.gradient)
                    .brightness(configuration.isPressed ? -0.06 : hovered ? 0.05 : 0)
                    .shadow(color: tint.opacity(configuration.isPressed ? 0.15 : 0.32), radius: configuration.isPressed ? 3 : 8, y: 3)
            }
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(.primary.opacity(0.6)) }
            }
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.15), value: hovered)
            .contentShape(Capsule())
            .onHover { hovered = $0 && enabled }
    }
}

extension ButtonStyle where Self == SetupHeroButtonStyle {
    static var setupHero: SetupHeroButtonStyle { SetupHeroButtonStyle() }
    static func setupHero(_ tint: Color) -> SetupHeroButtonStyle { SetupHeroButtonStyle(tint: tint) }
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
