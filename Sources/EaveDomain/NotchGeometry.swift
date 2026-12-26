import CoreGraphics
import Foundation

public struct NotchPanelSize: Equatable {
    public static let minimumWidth: CGFloat = 390
    public static let minimumHeight: CGFloat = 108
    private static let key = "notch.expandedSize"

    public let width: CGFloat
    public let height: CGFloat

    public init?(width: CGFloat, height: CGFloat) {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        self.width = max(Self.minimumWidth, width)
        self.height = max(Self.minimumHeight, height)
    }

    private static let moduleKey = "notch.moduleSizes.v2"

    public static func moduleSizes(from defaults: UserDefaults) -> [String: Self] {
        guard let saved = defaults.dictionary(forKey: moduleKey) else {
            let migrated = load(from: defaults).map { ["Focus": $0] } ?? [:]
            saveModules(migrated, to: defaults)
            return migrated
        }
        return saved.compactMapValues { value in
            guard let pair = value as? [Double], pair.count == 2 else { return nil }
            return Self(width: pair[0], height: pair[1])
        }
    }

    public static func saveModules(_ sizes: [String: Self], to defaults: UserDefaults) {
        defaults.set(sizes.mapValues { [Double($0.width), Double($0.height)] }, forKey: moduleKey)
    }

    private static let openWidthKey = "notch.openWidth"

    /// The shared open width (ADR 0022, "Open panel"), nil until a resize or the width setting saves one.
    public static func openWidth(from defaults: UserDefaults) -> CGFloat? {
        guard let width = defaults.object(forKey: openWidthKey) as? Double, width.isFinite, width > 0 else { return nil }
        return max(minimumWidth, CGFloat(width))
    }

    public static func saveOpenWidth(_ width: CGFloat?, to defaults: UserDefaults) {
        if let width, width.isFinite, width > 0 {
            defaults.set(Double(max(minimumWidth, width)), forKey: openWidthKey)
        } else {
            defaults.removeObject(forKey: openWidthKey)
        }
    }

    public static func load(from defaults: UserDefaults) -> Self? {
        guard let size = defaults.dictionary(forKey: key),
              let width = size["width"] as? Double, let height = size["height"] as? Double else { return nil }
        return Self(width: width, height: height)
    }

    public static func save(_ size: Self?, to defaults: UserDefaults) {
        if let size {
            defaults.set(["width": Double(size.width), "height": Double(size.height)], forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

public struct NotchGeometry {
    public enum Attachment: Equatable {
        /// Legacy 2.6 tab beside one side of the housing. No longer produced; removed once nothing switches on it.
        case left, right
        /// Island (ADR 0022): one black shape centered on the housing, with a left and a right ear.
        case island
        case detached
    }

    /// Island (ADR 0022): how far the concave top "shoulders" flare outward beyond the island's body on each side.
    /// The compact and expanded frames include them.
    public static let islandShoulder: CGFloat = 6
    /// The open island's concave top corners. They widen as the island opens, so the panel reads as flowing out of
    /// the hardware notch. The body keeps its width: the open outline grows outward by the difference.
    public static let islandOpenShoulder: CGFloat = 19
    /// Added to the corner-radius preference for the open island's bottom corners.
    public static let islandOpenRadiusBonus: CGFloat = 8
    /// The open island's bottom corners are never rounder than the hardware-like 24 points (ADR 0022, "Open panel").
    public static let islandOpenMinimumRadius: CGFloat = 24
    /// Island: the room the fixed window keeps beside and below the largest shape for the open island's shadow.
    public static let islandShadowSideRoom: CGFloat = 14
    public static let islandShadowBottomRoom: CGFloat = 18

    /// The open island's bottom corner radius for a corner radius preference: 24 points, or the preference plus
    /// ``islandOpenRadiusBonus`` when that is rounder.
    public static func islandOpenRadius(preference: CGFloat) -> CGFloat {
        let preference = preference.isFinite ? max(0, preference) : NotchCornerRadii.standard
        return max(islandOpenMinimumRadius, preference + islandOpenRadiusBonus)
    }
    /// Island: black the body adds beyond the housing on each side, outside the ears.
    public static let islandMargin: CGFloat = 2
    /// Island: the bottom corner radius of the closed island, before the corner radius preference limits it.
    public static let islandClosedRadius: CGFloat = 14

    public let compact: CGRect
    /// The open panel. For `.island` its top is the screen top, it covers the housing, and it is
    /// ``housingBand`` taller than the module asked for.
    public let expanded: CGRect
    public let attachment: Attachment
    /// Module (content) sizes, which exclude ``housingBand``. ``NotchResizeDrag`` works in these units, and so do
    /// `expandedHeight`, `minimumHeight` and `customSize`.
    public let minimumExpandedSize: CGSize
    public let maximumExpandedSize: CGSize
    /// The hardware housing's width, 0 when the display has none.
    public let housingWidth: CGFloat
    /// The hardware top inset at the housing, 0 when the display has none.
    public let housingHeight: CGFloat
    /// The housing's horizontal center, in screen coordinates. The screen's center on a display without one.
    public let housingCenter: CGFloat
    /// The band at the top of an island's open panel that the housing covers: `housingHeight` for `.island`, else 0.
    public let housingBand: CGFloat
    /// The widest each island ear may be (see ``maximumEarWidth(screen:topInset:left:right:)``); infinite otherwise.
    public let maximumEarWidth: CGFloat
    /// The widest the closed island's frame may grow, ears and shoulders included; infinite when detached.
    public let maximumCompactFrameWidth: CGFloat

    /// - Parameters:
    ///   - leadingEarWidth: island (ADR 0022) width of the left ear's content, measured outward from the housing.
    ///   - trailingEarWidth: the same for the right ear. The island stays centered on the housing, so both sides of
    ///     the shape extend by the wider ear; each ear is clamped to ``maximumEarWidth``.
    ///   - compactWidth: ignored since ADR 0022 (it sized the 2.6 side tab). Kept so callers keep compiling.
    public init?(
        screen: CGRect, visible: CGRect, topInset: CGFloat,
        left: CGRect?, right: CGRect?, compactWidth: CGFloat = 0, allowUnnotched: Bool,
        leadingEarWidth: CGFloat = 0, trailingEarWidth: CGFloat = 0,
        detachedCompactWidth: CGFloat = NotchActivityLayout.detachedWidth,
        expandedWidth: CGFloat = 440, minimumHeight: CGFloat = NotchPanelSize.minimumHeight,
        expandedHeight: CGFloat = NotchPanelSizing.standardHeight,
        customSize: NotchPanelSize? = nil
    ) {
        guard screen.width > 0, screen.height > 0 else { return nil }
        guard topInset > 0 || allowUnnotched else { return nil }
        let housingBottom = screen.maxY - topInset
        let availableBottom = max(screen.minY, visible.minY)
        var center = screen.midX
        var housing: CGFloat = 0
        var island: CGRect?
        var earLimit = CGFloat.infinity

        if let maximum = Self.maximumEarWidth(screen: screen, topInset: topInset, left: left, right: right),
           let left = left?.intersection(screen), let right = right?.intersection(screen) {
            center = (left.maxX + right.minX) / 2
            housing = right.minX - left.maxX
            earLimit = maximum
            func ear(_ width: CGFloat) -> CGFloat { width.isFinite ? max(0, width) : 0 }
            let extent = min(max(ear(leadingEarWidth), ear(trailingEarWidth)), maximum)
            let half = housing / 2 + Self.islandMargin + extent + Self.islandShoulder
            island = CGRect(x: center - half, y: housingBottom, width: 2 * half, height: topInset)
        }

        // An island's open panel covers the housing; a floating one sits 3 points below the menu bar.
        let top = island != nil ? screen.maxY : min(housingBottom, visible.maxY) - 3
        let band = island != nil ? topInset : 0
        guard top - band > availableBottom else { return nil }
        attachment = island != nil ? .island : .detached
        housingWidth = housing
        housingHeight = island != nil ? topInset : 0
        housingCenter = center
        housingBand = band
        maximumEarWidth = earLimit
        maximumCompactFrameWidth = island != nil ? housing + 2 * (earLimit + Self.islandMargin + Self.islandShoulder)
                                                 : .infinity
        if let island {
            compact = island
        } else {
            let width = min(detachedCompactWidth, screen.width)
            let height = min(30, top - availableBottom)
            let x = min(max(screen.minX, center - width / 2), screen.maxX - width)
            compact = CGRect(x: x, y: top - height, width: width, height: height)
        }
        let safeLeft = max(screen.minX, visible.minX)
        let safeRight = min(screen.maxX, visible.maxX)
        let safeWidth = safeRight - safeLeft
        guard safeWidth > 0 else { return nil }
        let minimumWidth = max(NotchPanelSize.minimumWidth, housing + 64)
        let centerInset = min(minimumWidth, safeWidth) / 2
        let safeCenter = min(max(center, safeLeft + centerInset), safeRight - centerInset)
        let maxWidth = 2 * min(safeCenter - safeLeft, safeRight - safeCenter)
        let maxHeight = top - band - availableBottom
        minimumExpandedSize = CGSize(width: min(minimumWidth, maxWidth),
                                    height: min(minimumHeight, maxHeight))
        maximumExpandedSize = CGSize(width: maxWidth, height: maxHeight)
        let width = min(max(customSize?.width ?? expandedWidth, minimumWidth), maxWidth)
        let height = min(max(customSize?.height ?? expandedHeight, minimumHeight), maxHeight) + band
        expanded = CGRect(x: safeCenter - width / 2, y: top - height, width: width, height: height)
    }

    public static func transition(from start: CGRect, to end: CGRect, fraction: CGFloat) -> CGRect {
        let t = min(1, max(0, fraction))
        let eased = t * t * (3 - 2 * t)
        let width = start.width + (end.width - start.width) * eased
        let height = start.height + (end.height - start.height) * eased
        return CGRect(x: end.midX - width / 2, y: end.maxY - height, width: width, height: height)
    }

    /// The floating panel's reveal: the full-width frame clipped from the top down. Detached displays only; the
    /// island morphs instead (``islandMorph(from:to:progress:)``).
    public static func revealFrame(for frame: CGRect, fraction: CGFloat) -> CGRect {
        let height = frame.height * min(1, max(0, fraction))
        return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    /// Island (ADR 0022): the shape's frame, in screen coordinates, for `stage`. Closed is `closed` (the compact
    /// frame, or its proximity growth), open is ``expanded``, and a peek has the open width, so the full-width
    /// content is never cropped at the sides, and is ``NotchPeek/height`` points of the module below the housing.
    /// The top edge is the screen top in every stage.
    public func islandShape(_ stage: NotchIslandStage, closed: CGRect? = nil) -> CGRect {
        switch stage {
        case .closed: return closed ?? compact
        case .open: return expanded
        case .peek:
            let height = min(expanded.height, housingBand + NotchPeek.height)
            return CGRect(x: expanded.minX, y: expanded.maxY - height, width: expanded.width, height: height)
        }
    }

    /// Island: the one fixed window the island's SwiftUI shape animates in. It contains every frame in `frames` (the
    /// closed island at its largest and the open panel) with a little room for the opening spring's overshoot, its
    /// top is the screen top, and it stays within `screen`. Beyond that room it keeps ``islandShadowSideRoom`` on each
    /// side and ``islandShadowBottomRoom`` below, so the open island's shadow isn't clipped. When `current` already contains them it is returned
    /// unchanged, so the window moves only when the screen or the largest shape changes, never during an animation;
    /// when it must grow it grows with headroom, so a resize drag re-places it rarely.
    public static func islandWindowFrame(containing frames: [CGRect], screen: CGRect, current: CGRect?) -> CGRect {
        let needed = frames.filter { !$0.isNull && !$0.isEmpty && $0.width.isFinite && $0.height.isFinite }
            .reduce(CGRect.null) { $0.union($1) }
        guard !needed.isNull, screen.width > 0, screen.height > 0 else { return current ?? .zero }
        func padded(_ factor: CGFloat) -> CGRect {
            let dx = max(8, needed.width * factor / 2) + islandShadowSideRoom
            let bottom = needed.minY - max(8, needed.height * factor) - islandShadowBottomRoom
            return CGRect(x: needed.minX - dx, y: bottom, width: needed.width + 2 * dx, height: screen.maxY - bottom)
                .integral.intersection(screen)
        }
        let room = padded(islandOvershootRoom)
        if let current, current.maxY == screen.maxY, current.contains(room) { return current }
        let grown = padded(islandOvershootRoom * 3)
        if let current, current.maxY == screen.maxY, screen.contains(current) { return grown.union(current) }
        return grown
    }

    /// Island: the room the window keeps beyond the largest shape, as a fraction of its size. The opening spring
    /// overshoots by about 1.5 %.
    public static let islandOvershootRoom: CGFloat = 0.04

    /// Island: whether the fixed window lets the pointer's events through to whatever is underneath, such as the
    /// menu bar. Only the shape's current target frame, `shape`, takes them (with a point of slack), and the window
    /// keeps them while `holding` (a resize drag) so the drag never loses its window.
    public static func islandIgnoresMouse(pointer: CGPoint, shape: CGRect, holding: Bool) -> Bool {
        if holding { return false }
        guard pointer.x.isFinite, pointer.y.isFinite, !shape.isNull else { return true }
        return !shape.insetBy(dx: -1, dy: -1).contains(pointer)
    }

    /// Island: the bottom corner radius at `progress`, from `closed` to `open`, clamped to that range.
    public static func islandRadius(progress: CGFloat, closed: CGFloat, open: CGFloat) -> CGFloat {
        let p = progress.isFinite ? min(1, max(0, progress)) : 1
        return closed + (open - closed) * p
    }

    /// Island (ADR 0022): the widest each ear may be, so the closed island, with its margin and shoulders, keeps
    /// within the menu bar areas on both sides of the housing (`auxiliaryTopLeftArea` and `auxiliaryTopRightArea`).
    /// The island is symmetric about the housing, so the narrower area decides. Nil on a display without a housing,
    /// where the notch floats as a detached tab.
    public static func maximumEarWidth(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?) -> CGFloat? {
        guard topInset > 0, let left = left?.intersection(screen), let right = right?.intersection(screen),
              !left.isEmpty, !right.isEmpty, left.maxX < right.minX else { return nil }
        return max(0, min(left.width, right.width) - islandMargin - islandShoulder)
    }

    /// The 2.6 rule for the side tab beside the housing: the widest tab that fits inside the menu bar area to the
    /// right of the housing, or failing that to the left. Legacy: the island uses ``maximumEarWidth(screen:topInset:left:right:)``.
    public static func maximumCompactWidth(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?) -> CGFloat? {
        guard topInset > 0, let left = left?.intersection(screen), let right = right?.intersection(screen),
              !left.isEmpty, !right.isEmpty, left.maxX < right.minX else { return nil }
        let housingBottom = screen.maxY - topInset
        func room(_ area: CGRect) -> CGFloat {
            area.contains(CGRect(x: area.minX, y: housingBottom, width: area.width, height: topInset)) ? area.width : 0
        }
        let widest = max(room(right), room(left))
        return widest > 0 ? widest : nil
    }

}

/// The island's outline (ADR 0022): a flush top edge, small concave shoulders that flare outward at both top corners
/// like the hardware notch, and continuous bottom corners. Closed and open are the same path at different sizes.
public enum NotchIslandShape {
    /// How far a bottom corner's curve reaches along each edge, in units of the radius. Above 1, so curvature eases
    /// in like a continuous corner instead of starting at a circle's.
    static let cornerReach: CGFloat = 1.3
    /// Where the curve's control points sit from the corner, in units of the radius.
    static let cornerControl: CGFloat = 0.367

    /// The outline filling `size`, in a top-left origin space where y grows downward (a flipped view's space).
    /// `shoulder` is the outward flare on each side at the top; the body between the shoulders carries the bottom
    /// corners. Radius and shoulder shrink as needed to fit small sizes.
    public static func path(size: CGSize, bottomRadius: CGFloat, shoulder: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let w = size.width.isFinite ? max(0, size.width) : 0
        let h = size.height.isFinite ? max(0, size.height) : 0
        guard w > 0, h > 0 else { return path }
        let s = min(max(0, shoulder.isFinite ? shoulder : 0), w / 4, h / 2)
        let body = w - 2 * s
        let r = min(max(0, bottomRadius.isFinite ? bottomRadius : 0), body / 2 / cornerReach, (h - s) / cornerReach)
        let k = r * cornerReach
        let d = r * cornerControl
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: w, y: 0))
        if s > 0 { path.addQuadCurve(to: CGPoint(x: w - s, y: s), control: CGPoint(x: w - s, y: 0)) }
        path.addLine(to: CGPoint(x: w - s, y: h - k))
        if k > 0 {
            path.addCurve(to: CGPoint(x: w - s - k, y: h), control1: CGPoint(x: w - s, y: h - d),
                          control2: CGPoint(x: w - s - d, y: h))
        }
        path.addLine(to: CGPoint(x: s + k, y: h))
        if k > 0 {
            path.addCurve(to: CGPoint(x: s, y: h - k), control1: CGPoint(x: s + d, y: h),
                          control2: CGPoint(x: s, y: h - d))
        }
        path.addLine(to: CGPoint(x: s, y: s))
        if s > 0 { path.addQuadCurve(to: CGPoint(x: 0, y: 0), control: CGPoint(x: s, y: 0)) }
        path.closeSubpath()
        return path
    }
}

/// Reveal motion for the expanded notch panel (2.5). Opening follows a critically damped spring that starts quickly
/// and settles without overshoot; closing uses a short ease-in-out. The controller samples it on each display frame.
///
/// The island (ADR 0022) isn't sampled: SwiftUI animates its shape with ``NotchSpring/island(opening:)``.
public enum NotchMotion {
    public static let openDuration: TimeInterval = 0.34
    public static let closeDuration: TimeInterval = 0.18
    /// Module size changes and compact tab width changes (2.6) ease over this duration.
    public static let resizeDuration: TimeInterval = 0.21
    /// Spring stiffness in units of the duration: the curve reaches 99.5 % at the end before normalization.
    private static let stiffness = 7.4

    /// Island (ADR 0022): the opening spring's response at the smooth preset and normal speed. SwiftUI animates the
    /// island's shape with it on the render loop; nothing samples it per frame.
    public static let islandOpenResponse: TimeInterval = 0.34
    /// Island: the closing spring's response. Critically damped, so it never bounces.
    public static let islandCloseResponse: TimeInterval = 0.26
    /// Island: the opening spring's damping fraction. Just below 1: a fast, firm settle with a barely visible
    /// overshoot (about 0.2 %), well within ``NotchGeometry/islandOvershootRoom``.
    public static let islandDampingRatio = 0.9

    /// The time to travel from `start` to fully open or closed, scaled by the remaining distance.
    public static func duration(from start: CGFloat, opening: Bool) -> TimeInterval {
        let distance = Double(opening ? 1 - start : start)
        return max(0.08, min(1, max(0, distance)) * (opening ? openDuration : closeDuration))
    }

    /// Eased progress from 0 to 1, monotonic, exactly 1 at or after `duration`.
    public static func progress(elapsed: TimeInterval, duration: TimeInterval, opening: Bool) -> CGFloat {
        guard duration > 0 else { return 1 }
        let t = min(1, max(0, elapsed / duration))
        guard t < 1 else { return 1 }
        if opening {
            let x = stiffness * t
            let end = 1 - (1 + stiffness) * exp(-stiffness)
            return CGFloat((1 - (1 + x) * exp(-x)) / end)
        }
        return CGFloat(t * t * (3 - 2 * t))
    }
}

extension NotchSpring {
    /// Island (ADR 0022): the spring's response and damping for opening or closing, scaled by the preset and speed
    /// in the same proportions as ``duration(from:to:)``.
    public func island(opening: Bool) -> (response: TimeInterval, dampingFraction: Double) {
        let scale = opening ? preset.openDuration / NotchMotion.openDuration
                            : preset.closeDuration / NotchMotion.closeDuration
        let base = opening ? NotchMotion.islandOpenResponse : NotchMotion.islandCloseResponse
        return (base * scale / speed, opening ? NotchMotion.islandDampingRatio : 1)
    }
}

/// Island (ADR 0022): how far the island is open.
public enum NotchIslandStage: Equatable, Sendable {
    case closed, peek, open
}

/// The pointer is in Quartz screen coordinates. Increasing y moves down.
public struct NotchResizeDrag {
    public enum Corner: CaseIterable, Sendable { case bottomLeft, bottomRight }

    private let corner: Corner
    private let minimum: CGSize
    private let maximum: CGSize
    private var pointer: CGPoint
    public private(set) var size: CGSize
    public private(set) var didMove = false

    /// `displayedSize` is the module size on screen, without an island's housing band (``NotchGeometry/housingBand``).
    public init(corner: Corner, pointer: CGPoint, geometry: NotchGeometry, displayedSize: CGSize? = nil) {
        self.corner = corner
        self.pointer = pointer
        size = displayedSize ?? CGSize(width: geometry.expanded.width,
                                       height: geometry.expanded.height - geometry.housingBand)
        minimum = geometry.minimumExpandedSize
        maximum = geometry.maximumExpandedSize
    }

    public mutating func move(to next: CGPoint) {
        guard next.x.isFinite, next.y.isFinite, next != pointer else { return }
        let dx = next.x - pointer.x
        let dy = next.y - pointer.y
        let width = size.width + (corner == .bottomLeft ? -2 : 2) * dx
        size = CGSize(width: min(maximum.width, max(minimum.width, width)),
                      height: min(maximum.height, max(minimum.height, size.height + dy)))
        pointer = next
        didMove = true
    }
}

public enum NotchPanelSizing {
    public static let standardHeight: CGFloat = 210
    /// The open panel's width for every module (ADR 0022, "Open panel"): only the height changes per module, so a
    /// module switch never moves the panel's sides. A resize drag or the width setting replaces it with
    /// ``NotchPanelSize/openWidth(from:)``.
    public static let openWidth: CGFloat = 640

    /// The width every module opens at: the saved shared width, else ``openWidth``. Never below the minimum.
    public static func openWidth(saved: CGFloat?) -> CGFloat {
        guard let saved, saved.isFinite, saved > 0 else { return openWidth }
        return max(NotchPanelSize.minimumWidth, saved)
    }

    public static func countdowns(rows: Int, nowPlaying: Bool) -> CGFloat {
        withPlayback(96 + CGFloat(min(6, max(1, rows))) * 24, nowPlaying: nowPlaying)
    }

    /// `suggestion` is the idle study-gap suggestion (ADR 0010).
    public static func focus(hasSession: Bool, hasDetails: Bool = false, suggestion: Bool = false, editing: Bool,
                             nowPlaying: Bool) -> CGFloat {
        let sessionHeight: CGFloat = hasDetails ? 182 : 164
        let idleHeight: CGFloat = suggestion ? 182 : 144
        return withPlayback(editing ? 208 : hasSession ? sessionHeight : idleHeight, nowPlaying: nowPlaying)
    }

    public static func tasks(groups: Int, rows: Int, capturing: Bool, nowPlaying: Bool) -> CGFloat {
        let listHeight = 96 + CGFloat(groups) * 21 + CGFloat(rows) * 22
        let height = capturing ? max(170, listHeight + 54) : listHeight
        return withPlayback(min(standardHeight, height), nowPlaying: nowPlaying)
    }

    public static func withPlayback(_ height: CGFloat, nowPlaying: Bool) -> CGFloat {
        height + (nowPlaying ? 43 : 0)
    }
}

public enum NotchHoverAction: Equatable {
    case none, openAfterDwell, closeAfterGrace, reopen

    public static func resolve(
        onTab: Bool, onPanel: Bool, showing: Bool, closing: Bool, pinned: Bool,
        suppressed: Bool, opensOnHover: Bool, closesOnExit: Bool
    ) -> Self {
        if onTab || onPanel {
            guard !suppressed, opensOnHover else { return .none }
            if closing { return .reopen }
            if onTab && !showing { return .openAfterDwell }
        } else if showing && !closing && !pinned && closesOnExit {
            return .closeAfterGrace
        }
        return .none
    }
}

public enum NotchPlayer: String, CaseIterable, Sendable {
    case music = "Apple Music"
    case spotify = "Spotify"

    public static func select(preferred: Self?, previous: Self?, playing: [Self], available: [Self]) -> Self? {
        if let preferred, available.contains(preferred) { return preferred }
        if let previous, playing.contains(previous) { return previous }
        return playing.first ?? (previous.flatMap { available.contains($0) ? $0 : nil }) ?? available.first
    }
}
