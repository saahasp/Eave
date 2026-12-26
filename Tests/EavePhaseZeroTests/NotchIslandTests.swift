import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Island notch (ADR 0022): the closed island's frame around the housing, the open panel from the screen top, the
// shape's stages, its outline, the springs, the fixed window and its click-through, and proximity growth.

/// A synthetic 1512 × 982 display with a 200-point housing centered at x = 756 and a 32-point top inset.
private enum Display {
    static let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    static let visible = CGRect(x: 0, y: 0, width: 1512, height: 950)
    static let left = CGRect(x: 0, y: 950, width: 656, height: 32)
    static let right = CGRect(x: 856, y: 950, width: 656, height: 32)
    static let center: CGFloat = 756
    static let housing: CGFloat = 200

    static func island(leading: CGFloat = 0, trailing: CGFloat = 0, left: CGRect = left, right: CGRect = right,
                       height: CGFloat = NotchPanelSizing.standardHeight, minimumHeight: CGFloat = NotchPanelSize.minimumHeight,
                       custom: NotchPanelSize? = nil, width: CGFloat = 440) -> NotchGeometry? {
        NotchGeometry(screen: screen, visible: visible, topInset: 32, left: left, right: right, allowUnnotched: false,
                      leadingEarWidth: leading, trailingEarWidth: trailing, expandedWidth: width,
                      minimumHeight: minimumHeight, expandedHeight: height, customSize: custom)
    }
}

@Suite struct NotchIslandGeometryTests {
    let side = NotchGeometry.islandMargin + NotchGeometry.islandShoulder

    @Test func withNoEarsTheIslandIsTheHousingAndAFewPoints() throws {
        let geometry = try #require(Display.island())
        #expect(geometry.attachment == .island)
        #expect(geometry.compact.midX == Display.center)
        #expect(geometry.compact.width == Display.housing + 2 * side)
        #expect(geometry.compact.width - Display.housing <= 24)
        #expect(geometry.compact.maxY == Display.screen.maxY)
        #expect(geometry.compact.height == 32)
        #expect(geometry.housingWidth == Display.housing)
        #expect(geometry.housingHeight == 32)
        #expect(geometry.housingCenter == Display.center)
    }

    @Test func earsWidenTheIslandSymmetricallyAboutTheHousing() throws {
        let geometry = try #require(Display.island(leading: 40, trailing: 90))
        #expect(geometry.compact.midX == Display.center)
        // The wider ear decides both sides, so the island stays centered on the housing.
        #expect(geometry.compact.width == Display.housing + 2 * (90 + side))
        #expect(geometry.compact == (try #require(Display.island(leading: 90, trailing: 40))).compact)
        #expect(geometry.compact.maxY == Display.screen.maxY)
    }

    @Test func earsClampToTheNarrowerMenuBarArea() throws {
        let narrow = CGRect(x: 856, y: 950, width: 120, height: 32)
        let maximum = try #require(NotchGeometry.maximumEarWidth(screen: Display.screen, topInset: 32,
                                                                 left: Display.left, right: narrow))
        #expect(maximum == 120 - side)
        let geometry = try #require(Display.island(leading: 0, trailing: 500, right: narrow))
        #expect(geometry.maximumEarWidth == maximum)
        #expect(geometry.compact.maxX == narrow.maxX)
        #expect(geometry.compact.midX == Display.center)
        #expect(Display.left.union(narrow).contains(geometry.compact.insetBy(dx: 0, dy: 0.5)))
        #expect(geometry.maximumCompactFrameWidth == geometry.compact.width)
    }

    @Test func invalidEarWidthsCountAsNone() throws {
        let none = try #require(Display.island())
        #expect(try #require(Display.island(leading: -40, trailing: .nan)).compact == none.compact)
        #expect(try #require(Display.island(leading: .infinity)).compact == none.compact)
    }

    @Test func theOpenIslandStartsAtTheScreenTopAndAddsTheHousingBand() throws {
        let geometry = try #require(Display.island(height: 210))
        #expect(geometry.expanded.maxY == Display.screen.maxY)
        #expect(geometry.expanded.midX == Display.center)
        #expect(geometry.expanded.height == CGFloat(210 + 32))
        #expect(geometry.housingBand == 32)
        // Minimum and custom heights are module heights, so the band is added to them too.
        let short = try #require(Display.island(height: 40, minimumHeight: 108))
        #expect(short.expanded.height == CGFloat(108 + 32))
        #expect(short.minimumExpandedSize.height == 108)
        let custom = try #require(Display.island(custom: NotchPanelSize(width: 600, height: 300)))
        #expect(custom.expanded.size == CGSize(width: 600, height: 332))
        #expect(custom.maximumExpandedSize.height == Display.screen.maxY - 32 - Display.visible.minY)
    }

    @Test func aResizeDragWorksInModuleSizes() throws {
        let geometry = try #require(Display.island(height: 210))
        let drag = NotchResizeDrag(corner: .bottomRight, pointer: CGPoint(x: 900, y: 300), geometry: geometry)
        #expect(drag.size == CGSize(width: geometry.expanded.width, height: 210))
    }

    @Test func anUnnotchedDisplayKeepsTheFloatingTab() throws {
        let geometry = try #require(NotchGeometry(screen: Display.screen, visible: Display.visible, topInset: 0,
                                                  left: nil, right: nil, allowUnnotched: true,
                                                  leadingEarWidth: 80, trailingEarWidth: 80))
        #expect(geometry.attachment == .detached)
        #expect(geometry.compact.width == NotchActivityLayout.detachedWidth)
        #expect(geometry.compact.maxY == Display.visible.maxY - 3)
        #expect(geometry.expanded.maxY == Display.visible.maxY - 3)
        #expect(geometry.housingBand == 0 && geometry.housingWidth == 0 && geometry.housingHeight == 0)
        #expect(geometry.maximumCompactFrameWidth == .infinity)
    }
}

@Suite struct NotchIslandStageTests {
    @Test func eachStageIsOneFrameTopFlushAndCenteredOnTheHousing() throws {
        let geometry = try #require(Display.island(leading: 40, trailing: 40, height: 210))
        let closed = geometry.islandShape(.closed)
        let peek = geometry.islandShape(.peek)
        let open = geometry.islandShape(.open)
        #expect(closed == geometry.compact)
        #expect(open == geometry.expanded)
        for frame in [closed, peek, open] {
            #expect(frame.maxY == Display.screen.maxY)
            #expect(frame.midX == Display.center)
        }
        // A grown closed island is used as given.
        let grown = NotchProximity.grown(geometry.compact, attachment: .island, proximity: 1)
        #expect(geometry.islandShape(.closed, closed: grown) == grown)
    }

    @Test func aPeekHasTheOpenWidthAndTheStripBelowTheHousing() throws {
        let geometry = try #require(Display.island(height: 210))
        let peek = geometry.islandShape(.peek)
        // Full open width, so the full-width content is never cropped at the sides.
        #expect(peek.width == geometry.expanded.width && peek.minX == geometry.expanded.minX)
        #expect(peek.height == NotchPeek.height + 32)
        // A short module's peek is the whole panel.
        let short = try #require(Display.island(height: 40, minimumHeight: 60))
        #expect(short.islandShape(.peek) == short.expanded)
    }

    @Test func theBottomRadiusScalesBetweenClosedAndOpen() {
        #expect(NotchGeometry.islandRadius(progress: 0, closed: 10, open: 12) == 10)
        #expect(NotchGeometry.islandRadius(progress: 1, closed: 10, open: 12) == 12)
        #expect(NotchGeometry.islandRadius(progress: 0.5, closed: 10, open: 20) == 15)
        #expect(NotchGeometry.islandRadius(progress: 1.03, closed: 10, open: 12) == 12)
        #expect(NotchGeometry.islandRadius(progress: .nan, closed: 10, open: 12) == 12)
    }
}

@Suite struct NotchIslandShapeTests {
    let size = CGSize(width: 300, height: 120)
    let shoulder: CGFloat = 8

    @Test func theOutlineHasAFlushTopFlaringShouldersAndRoundedBottomCorners() {
        let path = NotchIslandShape.path(size: size, bottomRadius: 12, shoulder: shoulder)
        #expect(path.boundingBox.equalTo(CGRect(origin: .zero, size: size)))
        // y grows downward: the top edge is y = 0.
        #expect(path.contains(CGPoint(x: 150, y: 60)))
        // The shoulders flare out along the top edge, thinning to nothing at the outer edge like the hardware's.
        #expect(path.contains(CGPoint(x: shoulder / 2, y: 0.3)))
        #expect(path.contains(CGPoint(x: size.width - shoulder / 2, y: 0.3)))
        #expect(!path.contains(CGPoint(x: shoulder / 2, y: shoulder / 2)))
        // Below the shoulders the sides are transparent, so clicks pass through.
        #expect(!path.contains(CGPoint(x: 2, y: shoulder + 2)))
        #expect(!path.contains(CGPoint(x: size.width - 2, y: 60)))
        #expect(path.contains(CGPoint(x: shoulder + 1, y: 60)))
        // The bottom corners are cut, the bottom edge between them is not.
        #expect(!path.contains(CGPoint(x: shoulder + 1, y: size.height - 1)))
        #expect(!path.contains(CGPoint(x: size.width - shoulder - 1, y: size.height - 1)))
        #expect(path.contains(CGPoint(x: 150, y: size.height - 0.5)))
    }

    @Test func smallAndEmptySizesStayValid() {
        #expect(NotchIslandShape.path(size: .zero, bottomRadius: 10, shoulder: 8).isEmpty)
        let tiny = NotchIslandShape.path(size: CGSize(width: 20, height: 10), bottomRadius: 40, shoulder: 8)
        #expect(!tiny.isEmpty)
        #expect(tiny.boundingBox.width <= 20 && tiny.boundingBox.height <= 10)
        #expect(!NotchIslandShape.path(size: size, bottomRadius: .nan, shoulder: .infinity).isEmpty)
    }
}

@Suite struct NotchIslandSpringTests {
    @Test func openingIsSlightlyUnderdampedAndClosingIsCriticallyDamped() {
        let smooth = NotchSpring()
        let open = smooth.island(opening: true)
        let close = smooth.island(opening: false)
        #expect(open.response == NotchMotion.islandOpenResponse && open.dampingFraction == NotchMotion.islandDampingRatio)
        #expect(close.response == NotchMotion.islandCloseResponse && close.dampingFraction == 1)
        #expect(close.response < open.response)
        // The spring's overshoot, e^(-ζπ/√(1-ζ²)), fits in the window's room.
        let zeta = open.dampingFraction
        let overshoot = exp(-zeta * .pi / (1 - zeta * zeta).squareRoot())
        #expect(overshoot < Double(NotchGeometry.islandOvershootRoom))
    }

    @Test func presetsAndSpeedScaleTheResponse() {
        let snappy = NotchSpring(preset: .snappy).island(opening: true).response
        let smooth = NotchSpring().island(opening: true).response
        let relaxed = NotchSpring(preset: .relaxed).island(opening: true).response
        #expect(snappy < smooth && smooth < relaxed)
        #expect(NotchSpring(speed: 2).island(opening: true).response == NotchMotion.islandOpenResponse / 2)
        #expect(NotchSpring(preset: .snappy).island(opening: false).response
                < NotchSpring().island(opening: false).response)
    }
}

@Suite struct NotchIslandProximityTests {
    let island = CGRect(x: 646, y: 950, width: 220, height: 32)

    @Test func theIslandGrowsSymmetricallyWithItsTopPinned() {
        let grown = NotchProximity.grown(island, attachment: .island, proximity: 1)
        #expect(grown.midX == island.midX)
        #expect(grown.maxY == island.maxY)
        #expect(grown.width == island.width + NotchProximity.islandGrowth.width)
        #expect(grown.height == island.height + NotchProximity.islandGrowth.height)
        let half = NotchProximity.grown(island, attachment: .island, proximity: 0.5)
        #expect(half.midX == island.midX && half.width < grown.width)
        let capped = NotchProximity.grown(island, attachment: .island, proximity: 1, maximumWidth: 226)
        #expect(capped.width == 226 && capped.midX == island.midX)
        #expect(NotchProximity.grown(island, attachment: .island, proximity: 0) == island)
    }

    @Test func centeredChangesEaseAndStayCentered() throws {
        let narrow = try #require(Display.island(leading: 20, trailing: 20)).compact
        let wide = try #require(Display.island(leading: 120, trailing: 60)).compact
        #expect(NotchProximity.canMorph(from: narrow, to: wide))
        #expect(NotchProximity.canMorph(from: narrow, to: NotchProximity.grown(narrow, attachment: .island,
                                                                              proximity: 1)))
        for step in 0...10 {
            let frame = NotchProximity.morph(from: narrow, to: wide, fraction: CGFloat(step) / 10)
            #expect(abs(frame.midX - Display.center) < 1e-9)
            #expect(frame.maxY == Display.screen.maxY)
        }
    }
}

@Suite struct NotchIslandWindowTests {
    @Test func theWindowHoldsEveryShapeWithRoomAndStartsAtTheScreenTop() throws {
        let geometry = try #require(Display.island(leading: 60, trailing: 60, height: 210))
        let closed = NotchProximity.grown(geometry.compact, attachment: .island, proximity: 1)
        let frame = NotchGeometry.islandWindowFrame(containing: [closed, geometry.expanded], screen: Display.screen,
                                                    current: nil)
        #expect(frame.maxY == Display.screen.maxY)
        #expect(Display.screen.contains(frame))
        #expect(frame.contains(closed) && frame.contains(geometry.expanded))
        // Room for the opening spring's overshoot on every free side.
        let over = geometry.expanded.insetBy(dx: -geometry.expanded.width * 0.02, dy: 0)
        #expect(frame.contains(CGRect(x: over.minX, y: over.minY - geometry.expanded.height * 0.04,
                                      width: over.width, height: over.height + geometry.expanded.height * 0.04)))
        #expect(frame.midX == Display.center)
    }

    @Test func theWindowStaysPutUntilAShapeOutgrowsIt() throws {
        let geometry = try #require(Display.island(height: 210))
        let first = NotchGeometry.islandWindowFrame(containing: [geometry.compact, geometry.expanded],
                                                    screen: Display.screen, current: nil)
        // Peeking, closing and smaller modules reuse it exactly.
        let smaller = try #require(Display.island(height: 140))
        #expect(NotchGeometry.islandWindowFrame(containing: [smaller.compact, smaller.expanded],
                                                screen: Display.screen, current: first) == first)
        #expect(NotchGeometry.islandWindowFrame(containing: [geometry.islandShape(.peek)],
                                                screen: Display.screen, current: first) == first)
        // A larger module grows it once, with headroom, still containing the old frame.
        let larger = try #require(Display.island(custom: NotchPanelSize(width: 700, height: 420)))
        let grown = NotchGeometry.islandWindowFrame(containing: [larger.compact, larger.expanded],
                                                    screen: Display.screen, current: first)
        #expect(grown.contains(larger.expanded) && grown.contains(first))
        let slightlyLarger = try #require(Display.island(custom: NotchPanelSize(width: 710, height: 425)))
        #expect(NotchGeometry.islandWindowFrame(containing: [slightlyLarger.expanded], screen: Display.screen,
                                                current: grown) == grown)
    }

    @Test func theWindowKeepsWithinTheScreen() throws {
        let geometry = try #require(Display.island(custom: NotchPanelSize(width: 5000, height: 5000)))
        let frame = NotchGeometry.islandWindowFrame(containing: [geometry.expanded], screen: Display.screen,
                                                    current: nil)
        #expect(Display.screen.contains(frame) && frame.maxY == Display.screen.maxY)
        #expect(NotchGeometry.islandWindowFrame(containing: [], screen: Display.screen, current: nil) == .zero)
        #expect(NotchGeometry.islandWindowFrame(containing: [.null], screen: Display.screen, current: frame) == frame)
    }

    @Test func onlyTheShapeTakesThePointer() {
        let shape = CGRect(x: 646, y: 950, width: 220, height: 32)
        #expect(!NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 756, y: 970), shape: shape, holding: false))
        #expect(!NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 645.5, y: 960), shape: shape, holding: false))
        // The menu bar beside the island stays clickable through the window.
        #expect(NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 400, y: 970), shape: shape, holding: false))
        #expect(NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 756, y: 900), shape: shape, holding: false))
        // A resize drag keeps the window's events wherever the pointer goes.
        #expect(!NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 0, y: 0), shape: shape, holding: true))
        #expect(NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: CGFloat.nan, y: 0), shape: shape, holding: false))
        #expect(NotchGeometry.islandIgnoresMouse(pointer: CGPoint(x: 756, y: 970), shape: .null, holding: false))
    }
}

/// ADR 0022, "Open panel (Atoll style)": one open width, the open radii and the room kept for the shadow.
@Suite struct NotchOpenPanelTests {
    @Test func everyModuleOpensAtOneWidthUnlessASharedWidthIsSaved() throws {
        #expect(NotchPanelSizing.openWidth == 640)
        #expect(NotchPanelSizing.openWidth(saved: nil) == 640)
        #expect(NotchPanelSizing.openWidth(saved: 720) == 720)
        #expect(NotchPanelSizing.openWidth(saved: 100) == NotchPanelSize.minimumWidth)
        #expect(NotchPanelSizing.openWidth(saved: .nan) == 640)
        // Heights differ per module; the width doesn't.
        let short = try #require(Display.island(height: 144, width: 640))
        let tall = try #require(Display.island(height: 336, width: 640))
        #expect(short.expanded.width == 640 && tall.expanded.width == 640)
        #expect(short.expanded.minX == tall.expanded.minX)
        #expect(tall.expanded.height - short.expanded.height == CGFloat(192))
    }

    @Test func theSharedWidthPersistsAndClears() throws {
        let suite = "NotchOpenPanelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(NotchPanelSize.openWidth(from: defaults) == nil)
        NotchPanelSize.saveOpenWidth(700, to: defaults)
        #expect(NotchPanelSize.openWidth(from: defaults) == 700)
        NotchPanelSize.saveOpenWidth(50, to: defaults)
        #expect(NotchPanelSize.openWidth(from: defaults) == NotchPanelSize.minimumWidth)
        NotchPanelSize.saveOpenWidth(nil, to: defaults)
        #expect(NotchPanelSize.openWidth(from: defaults) == nil)
    }

    @Test func theOpenIslandRoundsAtLeast24Points() {
        #expect(NotchGeometry.islandOpenShoulder == 19)
        #expect(NotchGeometry.islandOpenRadius(preference: NotchCornerRadii.standard) == 24)
        #expect(NotchGeometry.islandOpenRadius(preference: 4) == 24)
        #expect(NotchGeometry.islandOpenRadius(preference: 20) == 28)
        #expect(NotchGeometry.islandOpenRadius(preference: .infinity) == 24)
    }

    @Test func theWindowLeavesRoomForTheShadow() throws {
        let geometry = try #require(Display.island(height: 210, width: 640))
        let frame = NotchGeometry.islandWindowFrame(containing: [geometry.expanded], screen: Display.screen,
                                                    current: nil)
        let shadow = geometry.expanded.insetBy(dx: -NotchGeometry.islandShadowSideRoom, dy: 0)
        #expect(frame.contains(CGRect(x: shadow.minX, y: shadow.minY - NotchGeometry.islandShadowBottomRoom,
                                      width: shadow.width, height: shadow.height + NotchGeometry.islandShadowBottomRoom)))
        // The shadow's area still passes clicks through: only the shape takes the pointer.
        let below = CGPoint(x: geometry.expanded.midX, y: geometry.expanded.minY - 9)
        #expect(frame.contains(below))
        #expect(NotchGeometry.islandIgnoresMouse(pointer: below, shape: geometry.expanded, holding: false))
    }
}
