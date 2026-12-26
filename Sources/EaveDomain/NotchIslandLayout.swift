import CoreGraphics
import Foundation

// Owner: live activities stream, island layout (ADR 0022). The pure half of the closed island: which activities show
// in the left and right ears beside the camera housing, and how wide each ear is. `NotchCompactTab.swift` draws it and
// reports the widths through `NotchCompactStrip`. The legacy side tab keeps using ``NotchActivityLayout``.

/// The closed island's two ears (ADR 0022).
///
/// Widths come from the activities' declared size classes, never from measuring rendered views, so they are
/// deterministic and can't feed back into the layout. Text that doesn't fit its ear switches to the activity's
/// shorter form, shrinks to 80 % and then truncates.
///
/// **Mapping.** The primary activity's leading content (its symbol, artwork or icon) goes in the left ear and its
/// trailing content (digits, a count, a label, the playing bars) in the right ear, both against the housing, as on a
/// Dynamic Island. An activity with no trailing content shows only its glyph, on the left. A ``Placement/trailing``
/// activity, such as the camera and microphone indicator, puts everything in the right ear, where macOS draws its own
/// privacy indicator.
///
/// **A second activity** of the same tier contributes only its glyph: on the left, outward of the primary's glyph, or,
/// for a trailing activity, on the right, outward of the primary's value. Its own value isn't drawn; VoiceOver reads it
/// and a click opens its module. It shows only when its ear stays within the per-ear maximum. Every other current
/// activity of the tier is counted by a "+N" badge at the right ear's outer edge, when that fits.
///
/// **Balance.** An ear with any content is at least ``minimumEar``. The narrower ear then grows to match the wider one,
/// up to ``balancedEar``, so a timer (icon left, digits right) is symmetric about the housing while a wide headline
/// doesn't push an equally wide empty ear over the app's menus. With nothing to show both ears are 0 and the island
/// hides in the hardware.
public enum NotchIslandLayout {
    public typealias Width = NotchActivityLayout.Width

    // MARK: Metrics

    /// Room between an ear's content and the housing edge. Small: content hugs the camera, as on a Dynamic Island.
    public static let innerInset: CGFloat = 4
    /// Room between an ear's content and the island's outer rounded corner and shoulder.
    public static let outerInset: CGFloat = 11
    /// One symbol, badge, artwork or app icon: a 20-point square, the menu-bar island's height less 12.
    public static let glyphWidth: CGFloat = 20
    /// Between two items in one ear.
    public static let gap: CGFloat = 6
    /// The "+N" badge.
    public static let overflowBadgeWidth: CGFloat = 18
    /// The narrowest ear that shows anything.
    public static let minimumEar: CGFloat = innerInset + glyphWidth + outerInset
    /// The narrower ear grows to match the wider one up to this width: a standard value such as timer digits.
    public static let balancedEar: CGFloat = innerInset + valueWidth(.standard) + outerInset
    /// The widest the right ear grows while the pointer rests on an activity with inline controls.
    public static let maximumHoverEar: CGFloat = 200

    /// The room an activity's trailing value takes in the right ear, by its declared width class: a glyph for
    /// `.minimal`, a short count or label ("4 due", "12°", the playing bars) for `.short`, timer digits or "in 4 min"
    /// for `.standard`, and a headline such as "Focus complete" for `.wide`.
    public static func valueWidth(_ width: Width) -> CGFloat {
        switch width {
        case .minimal: glyphWidth
        case .short: 34
        case .standard: 50
        case .wide: 104
        }
    }

    /// Where an activity's content goes.
    public enum Placement: Equatable, Sendable {
        /// Leading in the left ear, trailing in the right ear.
        case split
        /// Leading and trailing side by side in the right ear, such as the camera and microphone indicator.
        case trailing
    }

    /// One activity, reduced to what the island layout needs.
    public struct Item: Equatable, Identifiable, Sendable {
        public let id: String
        public let priority: NotchActivityPriority
        public let width: Width
        public let hasTrailing: Bool
        public let placement: Placement

        public init(id: String, priority: NotchActivityPriority, width: Width, hasTrailing: Bool,
                    placement: Placement = .split) {
            self.id = id
            self.priority = priority
            self.width = width
            self.hasTrailing = hasTrailing
            self.placement = placement
        }
    }

    /// The widths of the content in each ear, without insets or balance.
    public struct Content: Equatable, Sendable {
        public var leading: CGFloat
        public var trailing: CGFloat

        public init(leading: CGFloat, trailing: CGFloat) {
            self.leading = leading
            self.trailing = trailing
        }
    }

    /// The left and right ear widths beside the housing.
    public struct Ears: Equatable, Sendable {
        public var leading: CGFloat
        public var trailing: CGFloat

        public init(leading: CGFloat, trailing: CGFloat) {
            self.leading = leading
            self.trailing = trailing
        }

        /// Nothing to show: the island is the housing alone.
        public static let hidden = Ears(leading: 0, trailing: 0)

        public var isHidden: Bool { leading == 0 && trailing == 0 }

        /// The whole island: left ear, housing, right ear.
        public func islandWidth(housing: CGFloat) -> CGFloat { leading + housing + trailing }
    }

    public struct Selection: Equatable, Sendable {
        public let primary: Item?
        /// Its glyph shows beside the primary's, in the ear its placement chooses.
        public let secondary: Item?
        /// Current activities of the shown tier that aren't on the island.
        public let overflow: Int
        /// The "+N" badge is drawn at the right ear's outer edge. `ears` includes its room.
        public let showsOverflow: Bool
        public let content: Content
        public let ears: Ears

        public static let empty = Selection(primary: nil, secondary: nil, overflow: 0, showsOverflow: false,
                                            content: .init(leading: 0, trailing: 0), ears: .hidden)
    }

    // MARK: Layout

    /// The island for current activities, highest priority first (``NotchActivityLayout/ordered(_:now:)``). As on the
    /// side tab, critical and live activities share the island with each other, and ambient activities only with
    /// each other. `maximumEar` is the widest either ear may be; infinite when unbounded.
    public static func resolve(_ ordered: [Item], maximumEar: CGFloat = .infinity) -> Selection {
        guard let first = ordered.first else { return .empty }
        let tier = ordered.filter { ($0.priority == .ambient) == (first.priority == .ambient) }
        var content = content(primary: first)
        var secondary: Item?
        if tier.count > 1 {
            let candidate = adding(secondary: tier[1], to: content)
            if fits(candidate, maximumEar: maximumEar) {
                content = candidate
                secondary = tier[1]
            }
        }
        let overflow = tier.count - (secondary == nil ? 1 : 2)
        var showsOverflow = false
        if overflow > 0 {
            let badged = Content(leading: content.leading, trailing: append(content.trailing, overflowBadgeWidth))
            if fits(badged, maximumEar: maximumEar) {
                content = badged
                showsOverflow = true
            }
        }
        return Selection(primary: first, secondary: secondary, overflow: overflow, showsOverflow: showsOverflow,
                         content: content, ears: ears(content, maximumEar: maximumEar))
    }

    /// The island for one glyph and a value of the given class: the completion cue and the calendar preview.
    public static func single(_ width: Width, maximumEar: CGFloat = .infinity) -> Ears {
        ears(Content(leading: glyphWidth, trailing: valueWidth(width)), maximumEar: maximumEar)
    }

    /// The content one activity puts in each ear on its own.
    public static func content(primary item: Item) -> Content {
        switch item.placement {
        case .split:
            Content(leading: glyphWidth, trailing: item.hasTrailing ? valueWidth(item.width) : 0)
        case .trailing:
            Content(leading: 0, trailing: item.hasTrailing ? glyphWidth + gap + glyphWidth : glyphWidth)
        }
    }

    /// Adds a second activity's glyph (both glyphs for a trailing pair, such as camera and microphone).
    public static func adding(secondary item: Item, to content: Content) -> Content {
        switch item.placement {
        case .split:
            Content(leading: append(content.leading, glyphWidth), trailing: content.trailing)
        case .trailing:
            Content(leading: content.leading,
                    trailing: append(content.trailing, item.hasTrailing ? glyphWidth + gap + glyphWidth : glyphWidth))
        }
    }

    /// Ear widths for the given content: insets, the minimum, balance, then the per-ear maximum.
    public static func ears(_ content: Content, maximumEar: CGFloat = .infinity) -> Ears {
        guard content.leading > 0 || content.trailing > 0 else { return .hidden }
        var leading = max(minimumEar, natural(content.leading))
        var trailing = max(minimumEar, natural(content.trailing))
        let balance = min(max(leading, trailing), balancedEar)
        leading = max(leading, balance)
        trailing = max(trailing, balance)
        let cap = max(0, maximumEar)
        return Ears(leading: min(leading, cap), trailing: min(trailing, cap))
    }

    // MARK: Hover

    /// The hovered island: the primary activity and the inline controls that fit after its value.
    public struct Hover: Equatable, Sendable {
        /// How many of the requested controls show, from the first. Zero means the island doesn't expand.
        public let controls: Int
        public let ears: Ears
    }

    /// Expands the primary activity into its inline controls, in the right ear after its value, as many as fit within
    /// `maximumEar` and ``maximumHoverEar``. The second activity and the badge step aside while the pointer stays.
    /// Neither ear narrows, so the island's edge can't slip out from under the pointer and end the hover.
    public static func hover(_ primary: Item, resting: Ears, controls: [NotchActivityLayout.ControlWidth],
                             maximumEar: CGFloat = .infinity) -> Hover {
        let limit = min(maximumEar, maximumHoverEar)
        let base = content(primary: primary)
        var trailing = base.trailing
        var count = 0
        for control in controls {
            // A control's width already includes its gap.
            let next = trailing + control.rawValue
            guard natural(next) <= limit else { break }
            trailing = next
            count += 1
        }
        guard count > 0 else { return Hover(controls: 0, ears: resting) }
        return Hover(controls: count,
                     ears: Ears(leading: resting.leading, trailing: max(resting.trailing, min(limit, natural(trailing)))))
    }

    // MARK: Peek (ADR 0023)

    /// The widest a peek's text may be before it scrolls.
    public static let peekMaximumText: CGFloat = 168

    /// A peek on the closed island: one glyph in the left ear and, in the right ear, an optional label and text.
    public struct Peek: Equatable, Sendable {
        public let ears: Ears
        /// The room the text gets. Zero when there is none, or none fits.
        public let textWidth: CGFloat
        /// How much of the text is hidden: it scrolls once as a marquee, or truncates under Reduce Motion.
        public let overflow: CGFloat
        /// Whether the label shows. It's dropped only when even it doesn't fit the ear.
        public let showsLabel: Bool
    }

    /// Lays out a peek from measured text widths (font metrics, never rendered views). The text is capped at
    /// ``peekMaximumText`` and by the per-ear maximum, after the label; whatever doesn't fit scrolls.
    /// - Parameters:
    ///   - labelWidth: the label's natural width, 0 without one.
    ///   - textWidth: the text's natural width, 0 without one (or while privacy mode hides it).
    public static func peek(labelWidth: CGFloat, textWidth: CGFloat, maximumEar: CGFloat = .infinity) -> Peek {
        let room = max(0, maximumEar - innerInset - outerInset)
        let label = max(0, labelWidth.rounded(.up))
        let text = max(0, textWidth.rounded(.up))
        let showsLabel = label > 0 && label <= room
        let used = showsLabel ? label : 0
        let afterLabel = max(0, room - (used > 0 ? used + gap : 0))
        let shown = text > 0 ? min(text, peekMaximumText, afterLabel) : 0
        // Fewer than two glyphs of text isn't worth showing; it all scrolls into a sliver.
        let visible = shown >= glyphWidth ? shown : 0
        let trailing = used > 0 && visible > 0 ? used + gap + visible : used + visible
        return Peek(ears: ears(Content(leading: glyphWidth, trailing: trailing), maximumEar: maximumEar),
                    textWidth: visible, overflow: visible > 0 ? text - visible : 0, showsLabel: showsLabel)
    }

    // MARK: Reveal

    /// How visible the closed ears are while the island opens: 1 at rest, fading to 0 by the time the reveal is
    /// ``earFadeEnd`` of the way, so the expanded content takes over. Closing reverses it.
    public static func earVisibility(revealProgress: CGFloat) -> CGFloat {
        let t = min(1, max(0, (revealProgress - earFadeStart) / (earFadeEnd - earFadeStart)))
        return 1 - t * t * (3 - 2 * t)
    }

    public static let earFadeStart: CGFloat = 0.02
    public static let earFadeEnd: CGFloat = 0.12

    // MARK: Helpers

    private static func natural(_ content: CGFloat) -> CGFloat { content > 0 ? innerInset + content + outerInset : 0 }

    private static func fits(_ content: Content, maximumEar: CGFloat) -> Bool {
        natural(content.leading) <= maximumEar && natural(content.trailing) <= maximumEar
    }

    /// Two items in one ear, with the gap between them only when there are two.
    private static func append(_ existing: CGFloat, _ added: CGFloat) -> CGFloat {
        existing > 0 ? existing + gap + added : added
    }
}
