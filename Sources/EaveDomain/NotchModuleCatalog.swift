import Foundation

/// Which notch modules appear, and in what order, across releases that add modules (ADR 0017).
///
/// Settings store three lists of module names: `notch.order`, `notch.hidden` and `notch.knownModules`, the modules this
/// install has already offered. A module that isn't known yet is new: it joins the end of the order, and it starts hidden
/// unless it is visible by default. Once known, the person's choice to show or hide it is never changed again.
public enum NotchModuleCatalog {
    public struct Arrangement: Equatable, Sendable {
        public var order: [String]
        public var hidden: Set<String>
        public var known: Set<String>

        public init(order: [String], hidden: Set<String>, known: Set<String>) {
            self.order = order
            self.hidden = hidden
            self.known = known
        }
    }

    /// The modules every install offered before `notch.knownModules` existed (2.5 and earlier). An install without the
    /// key has already seen these, whether or not it ever saved an order.
    public static let legacy: Set<String> = ["Focus", "Tasks", "Calendar", "Countdowns", "Music", "Camera"]

    /// - Parameters:
    ///   - all: every module this release offers, in their default order.
    ///   - visibleByDefault: new modules that start visible. Every other new module starts hidden.
    ///   - savedOrder, savedHidden, savedKnown: the stored lists, or nil when never saved.
    public static func arrange(all: [String], visibleByDefault: Set<String>, savedOrder: [String]?,
                               savedHidden: [String]?, savedKnown: [String]?) -> Arrangement {
        let offered = Set(all)
        let known = savedKnown.map(Set.init) ?? legacy
        var order: [String] = []
        for name in savedOrder ?? all where offered.contains(name) && !order.contains(name) {
            order.append(name)
        }
        order += all.filter { !order.contains($0) }
        var hidden = Set(savedHidden ?? []).intersection(offered)
        for name in all where !known.contains(name) && !visibleByDefault.contains(name) {
            hidden.insert(name)
        }
        return Arrangement(order: order, hidden: hidden, known: known.union(offered))
    }
}
