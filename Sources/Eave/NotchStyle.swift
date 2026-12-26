import EaveDomain
import SwiftUI

// Owner: shell stream (ADR 0022, "Open panel"). The notch's one set of style tokens, so every module reads as one
// surface on the island's pure black. The look follows Atoll's open notch, reimplemented from a written spec: flat
// black, explicit white levels instead of `.primary` opacities, clear icon buttons that show a soft capsule only under
// the pointer, and space rather than dividers between sections.
//
// Colors are ``NotchTone`` shape styles (`.notchPrimary`, `.notchSecondary`, `.notchCard` and so on). Each adapts:
// on the black notch (dark scheme) it is an explicit white level, on the detached glass and translucent appearances
// in light mode the equivalent black level, and Increase Contrast raises it. ``NotchPalette`` resolves the same
// tones into plain colors for views that need a `Color`. ``NotchStyle`` holds the levels, fonts, radii and helpers.

enum NotchStyle {
    // MARK: Levels (white on black). The single source for ``NotchTone`` and ``NotchPalette``.

    /// Subtitles, artists, metadata and unselected tab glyphs. About 7.8:1 on black.
    static let secondaryLevel = 0.62
    /// Hints, ended events and disabled rows. About 3.9:1 on black: never for text a reader needs.
    static let tertiaryLevel = 0.42

    // MARK: Text, as plain colors on the black notch

    /// Titles, values and selected glyphs.
    static let textPrimary = Color.white
    static let textSecondary = Color(white: secondaryLevel)
    static let textTertiary = Color(white: tertiaryLevel)

    // MARK: Fills

    /// A clear icon button's capsule under the pointer (``NotchIconButtonStyle``).
    static let buttonHover = Color.gray.opacity(0.2)
    /// The same capsule while pressed.
    static let buttonPressed = Color.gray.opacity(0.32)
    /// The tab bar's selection capsule.
    static let selection = Color.white.opacity(0.14)

    // MARK: Fonts

    /// Section titles in a module ("Notes", "Clipboard"): 16-point semibold rounded.
    static let sectionHeader = Font.system(size: 16, weight: .semibold, design: .rounded)
    /// Track titles: 13-point semibold.
    static let title = Font.headline
    /// The line under a title (an artist, a location): 13-point medium.
    static let subtitle = Font.headline.weight(.medium)
    /// List row titles inside a module.
    static let rowTitle = Font.callout.weight(.medium)
    /// Metadata under rows: 11-point.
    static let meta = Font.caption
    /// Elapsed and remaining times: 11-point medium with monospaced digits.
    static let time = Font.system(size: 11, weight: .medium).monospacedDigit()
    /// Glyphs in the tab bar and in 30-point icon buttons.
    static let iconGlyph = Font.system(size: 14, weight: .medium)
    /// Large timer digits.
    static func digits(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }

    // MARK: Layout

    /// The shell's horizontal inset from the open panel's frame (the island's, shoulders included) to its content.
    /// The shell applies it around every module: modules don't add it again.
    static let panelInset: CGFloat = 26
    /// The shell's inset from the open panel's bottom edge to its content. The resize grips sit in the corners.
    static let panelBottomInset: CGFloat = 12
    /// Spacing between the open panel's sections, which are separated by space rather than dividers.
    static let sectionSpacing: CGFloat = 8
    /// Cards, tiles and fields.
    static let cardRadius: CGFloat = 12
    /// List rows inside a module.
    static let rowRadius: CGFloat = 10
    /// A panel-sized drop zone or empty state.
    static let panelRadius: CGFloat = 13
    /// The calendar color bar beside an event.
    static let colorBarWidth: CGFloat = 3

    /// Whether the panel is the flat black surface these tokens are tuned for: the island, the attached panel, or the
    /// black floating appearance. Glass and translucent floating panels keep semantic styles.
    static func isFlatBlack(attachment: NotchGeometry.Attachment, appearance: NotchAppearance) -> Bool {
        attachment != .detached || appearance == .black
    }

    /// Black or white, whichever contrasts more with `color` (WCAG relative luminance), for labels on a solid tint.
    static func label(on color: Color.Resolved) -> Color {
        let luminance = 0.2126 * Double(color.linearRed) + 0.7152 * Double(color.linearGreen)
            + 0.0722 * Double(color.linearBlue)
        let onWhite = 1.05 / (luminance + 0.05)
        let onBlack = (luminance + 0.05) / 0.05
        return onBlack > onWhite ? .black : .white
    }

    /// The dashed border for drop zones and empty states.
    static func dash(_ contrast: ColorSchemeContrast) -> StrokeStyle {
        StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.5, lineCap: .round, dash: [6, 5])
    }
}

/// A white level on the notch, or the equivalent black level in light mode.
struct NotchTone: ShapeStyle {
    /// The white level on black.
    let dark: Double
    /// The black opacity in light mode.
    let light: Double
    /// How much Increase Contrast adds, as a fraction of the way to full strength.
    var boost: Double = 0.5
    /// Fills use opacity (white or black over the surface); text uses an opaque gray on black.
    var isFill = false

    func resolve(in environment: EnvironmentValues) -> Color {
        let increased = environment.colorSchemeContrast == .increased
        if environment.colorScheme == .dark {
            let level = increased ? dark + (1 - dark) * boost : dark
            return isFill ? Color.white.opacity(level) : Color(white: level)
        }
        let level = increased ? light + (1 - light) * boost : light
        return Color.black.opacity(level)
    }
}

extension ShapeStyle where Self == NotchTone {
    /// Titles and values: white.
    static var notchPrimary: NotchTone { NotchTone(dark: 1, light: 0.88) }
    /// Metadata and quiet glyphs: about white 0.6.
    static var notchSecondary: NotchTone { NotchTone(dark: NotchStyle.secondaryLevel, light: 0.55, boost: 0.6) }
    /// Hints, out-of-month days and timestamps: about white 0.4.
    static var notchTertiary: NotchTone { NotchTone(dark: NotchStyle.tertiaryLevel, light: 0.38, boost: 0.6) }
    /// Resting card and tile fill.
    static var notchCard: NotchTone { NotchTone(dark: 0.06, light: 0.04, boost: 0.08, isFill: true) }
    /// Hovered card or row.
    static var notchHover: NotchTone { NotchTone(dark: 0.12, light: 0.07, boost: 0.1, isFill: true) }
    /// Text fields and icon chips.
    static var notchField: NotchTone { NotchTone(dark: 0.08, light: 0.05, boost: 0.08, isFill: true) }
    /// Hairlines, tracks and the dashed drop border.
    static var notchHairline: NotchTone { NotchTone(dark: 0.12, light: 0.12, boost: 0.5, isFill: true) }
    /// A scrubber's unplayed track.
    static var notchTrack: NotchTone { NotchTone(dark: 0.16, light: 0.16, boost: 0.6, isFill: true) }
}

/// The notch tones resolved to plain colors, for views that take a `Color` (the Music module's marquee, artwork and
/// scrubber). Read it from the environment as `\.notchPalette`; the Music module sets it from its own environment.
struct NotchPalette {
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let hover: Color
    let pressed: Color
    /// A scrubber's unplayed track and its played fill.
    let track: Color
    let fill: Color
    /// Placeholder artwork and quiet tiles.
    let placeholder: Color
    /// Whether the surface is the black notch, so glows and dark overlays read.
    let onBlack: Bool

    init(_ environment: EnvironmentValues, onBlack: Bool) {
        primary = NotchTone.notchPrimary.resolve(in: environment)
        secondary = NotchTone.notchSecondary.resolve(in: environment)
        tertiary = NotchTone.notchTertiary.resolve(in: environment)
        let increased = environment.colorSchemeContrast == .increased
        hover = increased ? NotchStyle.buttonPressed : NotchStyle.buttonHover
        pressed = increased ? Color.gray.opacity(0.45) : NotchStyle.buttonPressed
        track = NotchTone.notchTrack.resolve(in: environment)
        fill = primary
        placeholder = NotchTone.notchField.resolve(in: environment)
        self.onBlack = onBlack
    }

    /// The black notch at standard contrast.
    static let black: NotchPalette = {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        return NotchPalette(environment, onBlack: true)
    }()
}

extension EnvironmentValues {
    @Entry var notchPalette = NotchPalette.black
}



/// The notch's one clear icon button: no resting fill, a soft gray capsule under the pointer, a slight spring press
/// and the system focus ring around the capsule. (A custom `isFocused` ring isn't drawn: inside a focused list it is
/// true for every button.) Increase Contrast gives the capsule an edge.
///
/// - Default: a white glyph in the 14-point icon font, for header and toolbar buttons. `active` tints the glyph and
///   adds a faint capsule at rest, for a toggle that is on (state also needs `.isSelected` or an accessibility value).
/// - ``quiet(size:tint:)``: a secondary glyph that turns white under the pointer, for buttons inside modules. Works
///   for `Menu` with `.menuStyle(.button)`.
/// - ``transport(size:)``: keeps the label's own font and color, for the Music module's transport row.
struct NotchIconButtonStyle: ButtonStyle {
    enum Glyph { case primary, quiet, inherit }

    var size: CGFloat = 30
    var tint: Color? = nil
    var active: Color? = nil
    var glyph: Glyph = .primary

    init(size: CGFloat = 30, active: Color? = nil) {
        self.size = size
        self.active = active
    }

    private init(size: CGFloat, tint: Color?, glyph: Glyph) {
        self.size = size
        self.tint = tint
        self.glyph = glyph
    }

    static func quiet(size: CGFloat = 26, tint: Color? = nil) -> Self { Self(size: size, tint: tint, glyph: .quiet) }
    static func transport(size: CGFloat = 30) -> Self { Self(size: size, tint: nil, glyph: .inherit) }

    func makeBody(configuration: Configuration) -> some View {
        NotchIconButtonBody(configuration: configuration, style: self)
    }
}

private struct NotchIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: NotchIconButtonStyle
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = Capsule()
        let pressed = configuration.isPressed
        styled(configuration.label.labelStyle(.iconOnly))
            .frame(minWidth: style.size, minHeight: style.size)
            .background { shape.fill(fill(pressed: pressed)).allowsHitTesting(false) }
            .overlay {
                if contrast == .increased, hovered && enabled || style.active != nil {
                    shape.strokeBorder(.notchSecondary, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .contentShape(.interaction, shape)
            .contentShape(.focusEffect, shape)
            .scaleEffect(pressed && !reduceMotion ? 0.9 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: hovered)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.65), value: pressed)
            .onHover { hovered = $0 && enabled }
    }

    @ViewBuilder private func styled(_ label: some View) -> some View {
        switch style.glyph {
        case .inherit:
            label
        case .primary, .quiet:
            label
                .font(style.glyph == .quiet && style.size < 30 ? .system(size: 12.5, weight: .medium) : NotchStyle.iconGlyph)
                .foregroundStyle(foreground)
        }
    }

    private var foreground: AnyShapeStyle {
        if !enabled { return AnyShapeStyle(NotchTone.notchTertiary) }
        if let tint = style.active ?? style.tint { return AnyShapeStyle(tint) }
        if style.glyph == .quiet, !hovered, !configuration.isPressed { return AnyShapeStyle(NotchTone.notchSecondary) }
        return AnyShapeStyle(NotchTone.notchPrimary)
    }

    private func fill(pressed: Bool) -> Color {
        if pressed { return NotchStyle.buttonPressed }
        if hovered { return NotchStyle.buttonHover }
        if let active = style.active { return active.opacity(0.18) }
        return .clear
    }
}

/// A 3pt rounded bar in a calendar's color, the only place the color appears in a row.
struct NotchColorBar: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: NotchStyle.colorBarWidth / 2)
            .fill(color)
            .frame(width: NotchStyle.colorBarWidth)
            .accessibilityHidden(true)
    }
}

/// A section header in the notch's rounded style, with an optional count and trailing controls.
struct NotchModuleHeader<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    var tint: Color? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: JSpace.s) {
            Text(title).font(NotchStyle.sectionHeader)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(NotchTone.notchPrimary))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text(count, format: .number).font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: JSpace.s)
            trailing
        }
        .frame(minHeight: 26)
    }
}

extension NotchModuleHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, tint: Color? = nil) {
        self.init(title: title, count: count, tint: tint) { EmptyView() }
    }
}

/// A text capsule button. Quiet ones are a white 0.1 capsule; prominent ones fill with `tint` and pick a black or white
/// label, whichever has more contrast, so the label always clears 3:1 (usually far more).
struct NotchPillButtonStyle: ButtonStyle {
    var prominent = false
    var tint: Color = JColor.accent

    func makeBody(configuration: Configuration) -> some View {
        NotchPillBody(configuration: configuration, prominent: prominent, tint: tint)
    }
}

private struct NotchPillBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let tint: Color
    @State private var hovered = false
    @Environment(\.self) private var environment
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = Capsule()
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .frame(minHeight: 24)
            .background { shape.fill(fill) }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(prominent ? AnyShapeStyle(NotchTone.notchPrimary) : AnyShapeStyle(NotchTone.notchSecondary),
                                       lineWidth: 1)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hovered)
    }

    private var fill: AnyShapeStyle {
        if prominent {
            return AnyShapeStyle(tint.opacity(configuration.isPressed ? 0.8 : hovered && isEnabled ? 0.92 : 1))
        }
        let base = environment.colorScheme == .dark ? Color.white : Color.black
        guard isEnabled else { return AnyShapeStyle(base.opacity(0.05)) }
        return AnyShapeStyle(base.opacity(configuration.isPressed ? 0.22 : hovered ? 0.16 : 0.1))
    }

    private var foreground: AnyShapeStyle {
        guard prominent else { return AnyShapeStyle(NotchTone.notchPrimary) }
        return AnyShapeStyle(NotchStyle.label(on: tint.resolve(in: environment)))
    }

}

/// A card surface: the resting fill, a hover fill when `hoverable`, and a hairline under Increase Contrast.
struct NotchCardModifier: ViewModifier {
    var radius: CGFloat = NotchStyle.cardRadius
    var hoverable = false
    var selected = false
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if selected {
                    shape.fill(JColor.accent.opacity(contrast == .increased ? 0.4 : 0.22))
                } else {
                    shape.fill(hovered ? AnyShapeStyle(NotchTone.notchHover) : AnyShapeStyle(NotchTone.notchCard))
                }
            }
            .overlay {
                if selected {
                    shape.strokeBorder(JColor.accent.opacity(contrast == .increased ? 1 : 0.8),
                                       lineWidth: contrast == .increased ? 2 : 1)
                } else if contrast == .increased {
                    shape.strokeBorder(.notchSecondary, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .onHover { if hoverable { hovered = $0 } }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hovered)
    }
}

/// A row that fills subtly on hover and accent-tints when selected, with no resting fill.
struct NotchRowModifier: ViewModifier {
    var selected = false
    var emphasized = true
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: NotchStyle.rowRadius, style: .continuous)
        content
            .background {
                if selected {
                    shape.fill(JColor.accent.opacity(contrast == .increased ? 0.42 : emphasized ? 0.28 : 0.16))
                } else if hovered {
                    shape.fill(.notchCard)
                }
            }
            .overlay {
                if selected, contrast == .increased { shape.strokeBorder(JColor.accent, lineWidth: 1) }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: hovered)
    }
}

extension View {
    /// A card: white 0.06 on the notch, 0.12 on hover when `hoverable`.
    func notchCard(radius: CGFloat = NotchStyle.cardRadius, hoverable: Bool = false,
                   selected: Bool = false) -> some View {
        modifier(NotchCardModifier(radius: radius, hoverable: hoverable, selected: selected))
    }

    /// A list row with a hover fill and a selection tint.
    func notchRow(selected: Bool = false, emphasized: Bool = true) -> some View {
        modifier(NotchRowModifier(selected: selected, emphasized: emphasized))
    }
}
