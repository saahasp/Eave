import AppKit
import EaveDomain

/// What the tour's overlay draws on one display: the card, where it sits, the arrow, the spotlight and the
/// celebration. All rectangles are in the overlay's top-left local space (ADR 0030).
struct GuidedTourFrame: Equatable {
    var card: GuidedTourCard
    var index: Int
    var count: Int
    var cardRect: CGRect
    var arrow: GuidedTourArrow?
    /// The undimmed region around the target, nil when nothing is highlighted.
    var spotlight: CGRect?
    /// Other undimmed regions, such as the open command bar.
    var holes: [CGRect] = []
    /// The glowing outline around what the arrow points at.
    var ring: CGRect?
    /// Changes each time a step completes by itself, to play a small burst at ``celebrationPoint``.
    var celebration = 0
    var celebrationPoint: CGPoint?
    /// The step's trigger hasn't fired yet, so its hint shows.
    var waiting: Bool
}

/// The live layout a frame is resolved from, in AppKit screen coordinates (bottom-left origin).
struct GuidedTourScene {
    /// The display the tour's card is on.
    var screen: CGRect
    /// The menu bar's height on that display.
    var menuBarHeight: CGFloat
    /// The notch's placement, when it is placed on this display.
    var geometry: NotchGeometry?
    /// Whether the notch's panel is open.
    var open: Bool
    /// The Eave status item, when it can be located.
    var statusItem: CGRect?
    /// The command bar's frame while it shows.
    var commandBar: CGRect?
    /// The modules in the open panel's strip, in order, for pointing at one tab.
    var modules: [String] = []
    /// Privacy mode's button shows before the pin in the open panel's header.
    var privacy = false
}

/// Turns a card's target into rectangles on screen, and places the card around them.
@MainActor
enum GuidedTourResolver {
    /// The rectangles for a target, in screen coordinates: what the arrow points at, what the card must stay clear of,
    /// the spotlight, and the sides to try.
    struct Target {
        var point: CGRect
        var avoid: CGRect
        var spotlight: CGRect
        var sides: [GuidedTourLayout.Side]
    }

    static func target(_ target: GuidedTourTarget, scene: GuidedTourScene) -> Target? {
        let below: [GuidedTourLayout.Side] = [.below, .trailing, .leading, .above]
        let beside: [GuidedTourLayout.Side] = [.trailing, .leading, .below, .above]
        switch target {
        case .none:
            return nil
        case .menuBar:
            let rect = scene.statusItem?.insetBy(dx: -6, dy: 0)
                ?? GuidedTourSpace.menuBarTrailing(screen: scene.screen, height: scene.menuBarHeight)
            return Target(point: rect, avoid: rect, spotlight: rect.insetBy(dx: -4, dy: -2), sides: below)
        case .housing, .floatingTab, .panel, .moduleStrip, .tab, .pinButton, .settingsButton, .collapseButton, .ears:
            guard let geometry = scene.geometry else { return nil }
            let island = geometry.attachment == .island
            let housing = island
                ? CGRect(x: geometry.housingCenter - geometry.housingWidth / 2, y: geometry.compact.minY,
                         width: geometry.housingWidth, height: geometry.compact.height)
                : geometry.compact
            if scene.open, target != .ears, target != .housing, target != .floatingTab {
                let panel = geometry.expanded
                let spotlight = panel.insetBy(dx: -6, dy: -6)
                let header = GuidedTourHeader.layout(
                    panel: panel, housingWidth: island ? geometry.housingWidth : 0,
                    housingHeight: island ? geometry.housingBand : 0, modules: scene.modules.count,
                    extraButtons: scene.privacy ? 1 : 0)
                let point: CGRect
                switch target {
                case .moduleStrip: point = header.strip
                case let .tab(module):
                    guard let index = scene.modules.firstIndex(of: module), index < header.tabs.count else {
                        point = header.strip
                        break
                    }
                    point = header.tabs[index].insetBy(dx: -3, dy: -3)
                case .pinButton: point = header.pin.insetBy(dx: -2, dy: -2)
                case .settingsButton: point = header.settings.insetBy(dx: -2, dy: -2)
                case .collapseButton: point = header.collapse.insetBy(dx: -2, dy: -2)
                default: point = panel
                }
                // Marks on the header come from below, so the arrow rises to one icon instead of crossing the row.
                let onHeader = point != panel && target != .moduleStrip
                return Target(point: point, avoid: panel, spotlight: spotlight, sides: onHeader ? below : beside)
            }
            if target == .ears, island {
                // The arrow points at the right ear, where values show; the spotlight takes in both.
                // The ears as drawn while an activity runs, or room for typical ones while nothing does.
                let drawn = geometry.compact.maxX - housing.maxX - NotchGeometry.islandShoulder
                let ear = drawn > 12 ? drawn : min(92, geometry.maximumEarWidth)
                let ears = GuidedTourSpace.ears(housing: housing, ear: ear).union(geometry.compact)
                let trailing = CGRect(x: housing.maxX, y: ears.minY, width: ears.maxX - housing.maxX, height: ears.height)
                return Target(point: trailing, avoid: ears, spotlight: ears.insetBy(dx: -8, dy: -6), sides: below)
            }
            let closed = housing.union(geometry.compact)
            return Target(point: closed, avoid: closed, spotlight: closed.insetBy(dx: -10, dy: -8), sides: below)
        }
    }

    /// The frame for `card` on the tour's display. `cardSize` is the card's measured size.
    static func frame(card: GuidedTourCard, index: Int, count: Int, waiting: Bool, scene: GuidedTourScene,
                      cardSize: CGSize, celebration: Int = 0, celebrationPoint: CGPoint? = nil) -> GuidedTourFrame {
        let bounds = CGRect(origin: .zero, size: scene.screen.size)
        let local = { (rect: CGRect) in GuidedTourSpace.local(rect, in: scene.screen) }
        let resolved = target(card.target, scene: scene)
        // The card stays below the menu bar, so it never hides status items or the housing's surroundings.
        let top = max(scene.menuBarHeight, 24)
        let area = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
        let placement = GuidedTourLayout.place(
            card: cardSize, target: resolved.map { local($0.point) }, avoiding: resolved.map { local($0.avoid) },
            in: area, preferred: resolved?.sides ?? [.below])
        var holes: [CGRect] = []
        if let commandBar = scene.commandBar { holes.append(local(commandBar)) }
        return GuidedTourFrame(
            card: card, index: index, count: count, cardRect: placement.card, arrow: placement.arrow,
            spotlight: resolved.map { local($0.spotlight) }, holes: holes,
            ring: resolved.map { local($0.point).insetBy(dx: -4, dy: -3) },
            celebration: celebration, celebrationPoint: celebrationPoint, waiting: waiting)
    }

    /// Where a step's completion burst plays: just below what it pointed at.
    static func celebrationPoint(for target: GuidedTourTarget, scene: GuidedTourScene) -> CGPoint? {
        guard let resolved = self.target(target, scene: scene) else { return nil }
        let rect = GuidedTourSpace.local(resolved.point, in: scene.screen)
        return CGPoint(x: rect.midX, y: rect.maxY + 6)
    }
}
