import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): the mini island, menu bar desktop and module strip the illustrations are built from.
// Synthetic content only.

/// ``NotchIslandShape`` as a SwiftUI shape, with an animatable bottom radius.
struct SetupIslandShape: Shape {
    var bottomRadius: CGFloat

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(NotchIslandShape.path(size: rect.size, bottomRadius: bottomRadius, shoulder: NotchGeometry.islandShoulder))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// A small black island that springs between its closed and open sizes, like the real notch.
struct SetupIsland<Content: View>: View {
    let expanded: Bool
    var closed = CGSize(width: 210, height: 28)
    var open = CGSize(width: 340, height: 112)
    var animation: Animation? = SetupMotion.island
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        let size = expanded ? open : closed
        ZStack(alignment: .top) {
            content(expanded)
                .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width, height: size.height)
        .background(.black, in: SetupIslandShape(bottomRadius: expanded ? 22 : 11))
        .clipShape(SetupIslandShape(bottomRadius: expanded ? 22 : 11))
        .overlay(alignment: .top) {
            // The camera housing, so the ears visibly sit either side of it.
            Capsule().fill(Color(white: 0.13)).frame(width: 7, height: 7).padding(.top, 10)
        }
        .shadow(color: .black.opacity(expanded ? 0.45 : 0.2), radius: expanded ? 16 : 4, y: expanded ? 8 : 2)
        .animation(animation, value: expanded)
        .preference(key: SetupIslandWidthKey.self, value: size.width)
    }
}

/// The island's current width, so the menu bar behind it can hide the items it covers.
struct SetupIslandWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The closed island's two ears: a glyph left of the camera and a value right of it.
struct SetupIslandEars<Leading: View, Trailing: View>: View {
    var housing: CGFloat = 96
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading.frame(width: 22, alignment: .leading)
            Spacer(minLength: housing)
            trailing.lineLimit(1).fixedSize()
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 28)
    }
}

/// How the desktop's Eave menu bar item looks: plain, highlighted for the tour, or with its menu open.
enum SetupStatusItem: Equatable { case plain, highlighted, open }

/// A desktop with a menu bar and the island at the top center.
struct SetupScreen<Island: View>: View {
    var tint: Color = Color(nsColor: .systemIndigo)
    var statusItem = SetupStatusItem.plain
    @ViewBuilder var island: Island

    var body: some View {
        ZStack(alignment: .top) {
            SetupWallpaper(tint: tint)
            HStack(spacing: 10) {
                Image(systemName: "apple.logo")
                item(Text("Finder").fontWeight(.semibold))
                item(Text("File"))
                item(Text("Edit"))
                Spacer()
                item(eaveItem)
                item(Image(systemName: "wifi"))
                item(Image(systemName: "battery.75percent"))
                Text("Tue 10:30")
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.black.opacity(0.18))
            island
        }
        .coordinateSpace(.named(setupScreenSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .onPreferenceChange(SetupIslandWidthKey.self) { islandWidth = $0 }
    }

    /// Eave's own menu bar item: the timer glyph, with a highlight and a small menu for the tour.
    private var eaveItem: some View {
        Image(systemName: "timer")
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background {
                if statusItem != .plain {
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(statusItem == .open ? 0.3 : 0.2))
                }
            }
            .overlay(alignment: .topTrailing) {
                if statusItem == .open {
                    SetupStatusMenu()
                        .offset(x: 12, y: 22)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
            }
            .animation(SetupMotion.island, value: statusItem)
    }

    @State private var screenWidth: CGFloat = 0
    @State private var islandWidth: CGFloat = 0

    /// A menu bar item that fades out where the island covers it, as macOS keeps items clear of the notch, rather
    /// than showing half a word beside the island.
    private func item(_ content: some View) -> some View {
        let half = islandWidth / 2 + 6
        return SetupMenuBarItem(covered: screenWidth / 2 - half ... screenWidth / 2 + half) { content }
    }
}

private let setupScreenSpace = "setup.screen"

private struct SetupMenuBarItem<Content: View>: View {
    let covered: ClosedRange<CGFloat>
    @ViewBuilder var content: Content
    @State private var frame: ClosedRange<CGFloat> = 0...0

    var body: some View {
        content
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let rect = proxy.frame(in: .named(setupScreenSpace))
                return rect.minX...rect.maxX
            } action: { frame = $0 }
            .opacity(covered.overlaps(frame) ? 0 : 1)
            .animation(SetupMotion.island, value: covered.overlaps(frame))
    }
}

/// The open island's content: the module strip under the housing, then a module.
struct SetupOpenIsland: View {
    var modules: [NotchModule] = [.focus, .tasks, .calendar, .music, .shelf]
    var selected = 0

    var body: some View {
        VStack(spacing: 8) {
            SetupModuleStrip(modules: modules, selected: selected).padding(.top, 30)
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 4)
                    Circle().trim(from: 0, to: 0.62).stroke(JColor.focus, style: .init(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("18:24").font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Read chapter 4").font(.system(size: 11, weight: .semibold))
                    Text("Due today, 5:00 PM").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.62))
                    Capsule().fill(.white.opacity(0.14)).frame(width: 120, height: 5)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
        }
    }
}

/// A row of module glyphs with the selection capsule behind one of them.
struct SetupModuleStrip: View {
    let modules: [NotchModule]
    var selected: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(modules.enumerated()), id: \.element) { index, module in
                Image(systemName: module.icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(index == selected ? 1 : 0.62))
                    .frame(width: 26, height: 20)
                    .background {
                        if index == selected { Capsule().fill(.white.opacity(0.16)) }
                    }
            }
        }
    }
}

/// The menu bar extra's menu, drawn small for the tour.
private struct SetupStatusMenu: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "timer").foregroundStyle(JColor.focus)
                Text("25:00").font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                Spacer(minLength: 0)
                Image(systemName: "play.circle.fill").foregroundStyle(JColor.focus)
            }
            Divider().overlay(.white.opacity(0.15))
            ForEach(["Open Today", "Open Command Bar…", "Settings…"], id: \.self) { title in
                Text(title).font(.system(size: 9.5))
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .frame(width: 140, alignment: .leading)
        .background(Color(white: 0.16).opacity(0.96), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.12)) }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
        .fixedSize()
    }
}
