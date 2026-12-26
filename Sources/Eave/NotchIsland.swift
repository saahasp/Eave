import AppKit
import EaveDomain
import Observation
import SwiftUI

// Owner: shell stream (ADR 0022). The island notch: one fixed transparent window over the housing, and in it one black
// SwiftUI shape that springs between the closed island, a peek and the open panel. SwiftUI animates the shape on its
// render loop; the controller only changes targets when the state changes, never per frame. Unnotched displays keep the
// two classic panels (NotchContent).

/// What the island shows. Frames are in the fixed window's coordinates: origin at the window's top-left, y down.
@Observable @MainActor
final class NotchIslandModel {
    /// The shape's target. Changed inside `withAnimation`, so SwiftUI springs the shape to it.
    var shape = NotchIslandOutline(frame: .zero, bottomRadius: NotchGeometry.islandClosedRadius,
                                   shoulder: NotchGeometry.islandShoulder)
    /// Where the closed island's ears and the open panel's content lay out. Changed without animation, so a module
    /// lays out once per change rather than on every animation frame; the shape reveals and clips it.
    var closedFrame: CGRect = .zero
    var openFrame: CGRect = .zero
    /// The open content is in. The closed ears show otherwise.
    var showsOpen = false
    /// Off under Reduce Motion and with **Animate** off: content cross-fades briefly instead of focusing in.
    var motion = true
    /// The shadow shows while the island is open or the pointer is over it (ADR 0022, "Open panel").
    var shadowed = false
    /// The closed island's rubber band during a sideways track swipe, in points: negative stretches it left
    /// (``NotchTrackSwipe``). Only the shape stretches; the ears stay put so nothing slides under the housing. Set
    /// inside an interactive spring, and ignored while the island is open.
    var stretch: CGFloat = 0

    /// The outline as drawn: the shape's target, stretched toward a track swipe while closed.
    var outline: NotchIslandOutline {
        guard stretch != 0, !showsOpen else { return shape }
        var stretched = shape
        stretched.frame = NotchTrackSwipe.stretched(shape.frame, by: stretch)
        return stretched
    }
}

/// The island's outline (``NotchIslandShape``) placed at `frame` within the view: a flush top edge, concave shoulders
/// and continuous bottom corners. Position, size and bottom radius animate together.
struct NotchIslandOutline: Shape, Equatable {
    var frame: CGRect
    var bottomRadius: CGFloat
    /// The concave top corners: ``NotchGeometry/islandShoulder`` closed, widening to
    /// ``NotchGeometry/islandOpenShoulder`` as the island opens.
    var shoulder: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(frame.minX, frame.width),
                           AnimatablePair(frame.height, AnimatablePair(bottomRadius, shoulder)))
        }
        set {
            frame = CGRect(x: newValue.first.first, y: frame.minY, width: max(0, newValue.first.second),
                           height: max(0, newValue.second.first))
            bottomRadius = max(0, newValue.second.second.first)
            shoulder = max(0, newValue.second.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        Path(NotchIslandShape.path(size: frame.size, bottomRadius: bottomRadius, shoulder: shoulder))
            .offsetBy(dx: rect.minX + frame.minX, dy: rect.minY + frame.minY)
    }
}

/// The island window's content: the black shape, and clipped to it the closed ears or the open panel.
struct NotchIslandRoot: View {
    let controller: NotchController
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection

    var body: some View {
        let island = controller.island
        let outline = island.outline
        ZStack(alignment: .topLeading) {
            if island.showsOpen {
                NotchContent(controller: controller, google: google, writes: writes, reminders: reminders,
                             canvas: canvas, isCompact: false)
                    .frame(width: island.openFrame.width, height: island.openFrame.height)
                    .offset(x: island.openFrame.minX, y: island.openFrame.minY)
                    .transition(Self.openTransition(motion: island.motion))
            } else {
                NotchCompactTab(controller: controller, google: google)
                    .contextMenu { NotchQuickActions(controller: controller) }
                    .frame(width: island.closedFrame.width, height: island.closedFrame.height)
                    .offset(x: island.closedFrame.minX, y: island.closedFrame.minY)
                    .transition(Self.earsTransition(motion: island.motion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(outline)
        // The black surface and its shadow are a separate copy of the silhouette behind the clipped content, so
        // content changes never redraw the shadow. A zero radius lets SwiftUI skip the blur while it's hidden.
        .background(alignment: .topLeading) {
            outline.fill(.black)
                .compositingGroup()
                .shadow(color: .black.opacity(island.shadowed ? 0.6 : 0), radius: island.shadowed ? 10 : 0)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
    }

    /// The open content focuses in as the shape grows: it fades in from a 30-point blur, moving down slightly from
    /// the housing; the header follows 0.1 s later (``NotchContent``). It leaves quickly, so the shape closes empty.
    static func openTransition(motion: Bool) -> AnyTransition {
        guard motion else { return .opacity.animation(.easeInOut(duration: 0.12)) }
        return .asymmetric(
            insertion: .modifier(active: NotchFocusIn(shown: false, blur: 30, offset: 10),
                                 identity: NotchFocusIn(shown: true, blur: 30, offset: 10))
                .animation(.smooth.speed(0.9)),
            removal: .opacity.animation(.easeIn(duration: 0.1)))
    }

    /// The ears fade and shrink toward the housing as the island opens, and return once it has nearly closed.
    static func earsTransition(motion: Bool) -> AnyTransition {
        guard motion else { return .opacity.animation(.easeInOut(duration: 0.12)) }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.9, anchor: .center))
                .animation(.easeOut(duration: 0.18).delay(0.12)),
            removal: .opacity.combined(with: .scale(scale: 0.85, anchor: .center)).animation(.easeIn(duration: 0.1)))
    }
}

/// The root of each notch panel's hosting view. On a display with a housing the expanded panel is the island's one
/// window and the compact panel stays empty; elsewhere each shows its classic ``NotchContent``.
struct NotchPanelRoot: View {
    let controller: NotchController
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let isCompact: Bool

    var body: some View {
        if controller.presentation.attachment == .island {
            if !isCompact {
                NotchIslandRoot(controller: controller, google: google, writes: writes, reminders: reminders,
                                canvas: canvas)
            }
        } else {
            NotchContent(controller: controller, google: google, writes: writes, reminders: reminders, canvas: canvas,
                         isCompact: isCompact)
        }
    }
}
