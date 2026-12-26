import EaveDomain
import SwiftUI

// Eave design system (docs/experience.md, 2.2.1). Today, Focus, the notch and the window chrome use these
// tokens. Other screens adopt them over time.

/// Spacing scale in points.
enum JSpace {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

/// Corner radii: controls and chips, rows, and sections.
enum JRadius {
    static let control: CGFloat = 6
    static let row: CGFloat = 10
    static let section: CGFloat = 16
}

/// Text roles built on Dynamic Type styles. Only the timer digits use a fixed size.
enum JFont {
    static let display = Font.largeTitle.weight(.semibold)
    static let title = Font.title2.weight(.semibold)
    static let headline = Font.headline
    static let body = Font.body
    static let secondary = Font.callout
    static let caption = Font.caption
    /// The large search or capture field in the command bar.
    static let field = Font.title2

    /// Timer digits: rounded, tabular and sized by the surface.
    static func timer(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
}

enum JColor {
    /// The app accent comes from the AccentColor asset, so it follows the system accent, and under Multicolor uses
    /// Eave teal.
    static let accent = Color.accentColor

    static let focus = Color(nsColor: .systemCyan)
    static let shortBreak = Color(nsColor: .systemMint)
    static let longBreak = Color(nsColor: .systemPurple)
    static let complete = Color(nsColor: .systemGreen)
    static let skipped = Color(nsColor: .systemOrange)

    static let overdue = Color(nsColor: .systemRed)
    /// Warnings, stale data, pending writes and "due soon". Always paired with a symbol or words.
    static let attention = Color(nsColor: .systemOrange)
    /// A busy but not yet urgent day, such as tomorrow or a day with several deadlines.
    static let caution = Color(nsColor: .systemYellow)
    /// Streaks and goals met.
    static let streak = Color(nsColor: .systemOrange)
    static let googleTasks = Color(nsColor: .systemBlue)
    static let canvas = Color(nsColor: .systemOrange)
    static let reminders = Color(nsColor: .systemIndigo)

    /// Course colors by ``CourseDisplay/colorSlot(for:)``. Always shown with the course label.
    static let coursePalette: [Color] = [
        Color(nsColor: .systemBlue), Color(nsColor: .systemPurple), Color(nsColor: .systemPink),
        Color(nsColor: .systemOrange), Color(nsColor: .systemGreen), Color(nsColor: .systemTeal),
        Color(nsColor: .systemIndigo), Color(nsColor: .systemBrown),
    ]

    static func course(_ code: String) -> Color {
        coursePalette[CourseDisplay.colorSlot(for: code) % coursePalette.count]
    }
}

enum JMotion {
    /// A short, purposeful transition, or none under Reduce Motion.
    static func standard(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .snappy(duration: 0.25) }
    static func slow(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeInOut(duration: 0.45) }
    /// A once-per-second timer change (digits, progress ring), or none under Reduce Motion.
    static func tick(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .linear(duration: 0.3) }
}

// MARK: Section header

/// A section title in the headline role with optional count and trailing controls. No container.
struct JSectionHeader<Trailing: View>: View {
    let title: String
    var symbol: String? = nil
    var count: Int? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
            Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }
            .font(JFont.headline)
            .accessibilityAddTraits(.isHeader)
            if let count {
                Text(count, format: .number).font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: JSpace.s)
            trailing
        }
    }
}

extension JSectionHeader where Trailing == EmptyView {
    init(title: String, symbol: String? = nil, count: Int? = nil) {
        self.init(title: title, symbol: symbol, count: count) { EmptyView() }
    }
}

/// A group label inside a section, such as "Overdue" in Due Soon.
struct JGroupLabel: View {
    let title: String
    var count: Int? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: JSpace.xs) {
            Text(title)
            if let count { Text(count, format: .number).monospacedDigit() }
        }
        .font(JFont.caption.weight(.semibold))
        .foregroundStyle(color)
        .textCase(.uppercase)
        .padding(.top, JSpace.s)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Chips

/// A source or course label: a color dot and text. Color is never the only signal.
struct JChip: View {
    let text: String
    let color: Color
    var symbol: String? = nil
    var accessibilityPrefix: String? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: JSpace.xs) {
            if let symbol {
                Image(systemName: symbol).imageScale(.small).foregroundStyle(color)
            } else {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(text).lineLimit(1)
        }
        .font(JFont.caption.weight(.medium))
        .foregroundStyle(.primary.opacity(contrast == .increased ? 1 : 0.8))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(contrast == .increased ? 0.24 : 0.13), in: .rect(cornerRadius: JRadius.control))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: JRadius.control).strokeBorder(color.opacity(0.7))
            }
        }
        // Full width when there's room; a long course name truncates rather than covering a title or a due time.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityPrefix.map { "\($0), \(text)" } ?? text)
    }
}

extension JChip {
    /// A Canvas course chip: custom name or formatted code, in the course color.
    /// Names and colors key on the course ID when known, otherwise the code (ADR 0010).
    static func course(_ code: String?, courseID: String? = nil, preferences: CanvasPreferences) -> JChip {
        guard let code, let label = preferences.courseLabel(for: code, courseID: courseID) else {
            return JChip(text: "Canvas", color: JColor.canvas, symbol: "graduationcap.fill")
        }
        return JChip(text: label, color: JColor.course(CanvasCourse(code: code, id: courseID).key), accessibilityPrefix: "Course")
    }

    static func taskList(_ title: String) -> JChip {
        JChip(text: title, color: JColor.googleTasks, accessibilityPrefix: "Google Tasks")
    }
}

// MARK: Rows with hover-revealed actions

private struct RowHoveredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var jRowHovered: Bool {
        get { self[RowHoveredKey.self] }
        set { self[RowHoveredKey.self] = newValue }
    }
}

private struct RowActionFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// A list row with a hover highlight that reveals ``JRowActions``. No border, so rows never read as nested cards.
private struct JRowModifier: ViewModifier {
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 6)
            .padding(.horizontal, JSpace.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hovered ? (contrast == .increased ? 0.12 : 0.05) : 0),
                        in: .rect(cornerRadius: JRadius.row))
            .contentShape(.rect(cornerRadius: JRadius.row))
            .onHover { hovered = $0 }
            .environment(\.jRowHovered, hovered)
    }
}

extension View {
    func jRow() -> some View { modifier(JRowModifier()) }

    /// A secondary surface tint for one prominent element, such as Up next. Never nest it.
    func jHighlight(_ color: Color = JColor.accent) -> some View {
        padding(JSpace.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.09), in: .rect(cornerRadius: JRadius.section))
    }
}

/// Actions that appear while the row is hovered or any of them has keyboard focus. They stay in the key view loop
/// and accessibility tree. Rows also offer every action in their context menu and accessibility actions.
struct JRowActions<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.jRowHovered) private var hovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focused = false

    var body: some View {
        HStack(spacing: 2) { content }
            .buttonStyle(JRowActionButtonStyle())
            .opacity(hovered || focused ? 1 : 0)
            .animation(JMotion.standard(reduceMotion), value: hovered || focused)
            .onPreferenceChange(RowActionFocusKey.self) { value in
                Task { @MainActor in focused = value }
            }
    }
}

/// A compact icon button for row actions, reporting keyboard focus so ``JRowActions`` can reveal itself.
struct JRowActionButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .imageScale(.medium)
            .frame(minWidth: 26, minHeight: 24)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : isFocused ? 0.08 : 0),
                        in: .rect(cornerRadius: JRadius.control))
            .contentShape(.rect(cornerRadius: JRadius.control))
            .preference(key: RowActionFocusKey.self, value: isFocused)
    }
}

/// A circular Done or Complete toggle, always visible at the leading edge of a row.
struct JDoneToggle: View {
    let done: Bool
    let label: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? AnyShapeStyle(JColor.complete) : AnyShapeStyle(.secondary))
                .imageScale(.large)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Removal and insertion for rows that complete or are marked Done.
extension AnyTransition {
    static var jRowExit: AnyTransition {
        .asymmetric(insertion: .opacity, removal: .opacity.combined(with: .move(edge: .leading)))
    }
}

// MARK: Phase colors

extension FocusTimer {
    /// The phase color from docs/experience.md: cyan focus, mint short break, purple long break, green complete.
    var phaseColor: Color {
        if phase == .completed { return completionReason == .skipped ? JColor.skipped : JColor.complete }
        switch interval {
        case .focus: return JColor.focus
        case .shortBreak: return JColor.shortBreak
        case .longBreak: return JColor.longBreak
        }
    }
}

/// A thin progress bar in the phase color with an animated color change.
struct JPhaseProgress: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.2))
                Capsule().fill(color).frame(width: max(height, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .animation(JMotion.slow(reduceMotion), value: color)
        .accessibilityElement()
        .accessibilityLabel("Session progress")
        .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
    }
}

// MARK: Liquid Glass (2.5)

/// Liquid Glass for floating surfaces: the detached notch, the command bar and selection highlights. The system
/// renders glass more opaque under Reduce Transparency. Under Increase Contrast it also gets a visible border so the
/// edge never depends on refraction alone.
private struct JGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color?
    var interactive = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .glassEffect(glass, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.55), lineWidth: 1).allowsHitTesting(false)
                }
            }
    }

    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}

extension View {
    /// A Liquid Glass surface in `shape`, with an Increase Contrast border. Use for one floating surface; never nest.
    func jGlass<S: InsettableShape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(JGlassModifier(shape: shape, tint: tint, interactive: interactive))
    }

    /// A Liquid Glass section-radius surface.
    func jGlass() -> some View { jGlass(in: RoundedRectangle(cornerRadius: JRadius.section)) }
}

extension JMotion {
    /// Content replacement inside a fixed frame, such as switching notch modules. Identity under Reduce Motion.
    @MainActor static func replace(_ reduceMotion: Bool) -> AnyTransition { reduceMotion ? .identity : AnyTransition(.blurReplace) }
}
