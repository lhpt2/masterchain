import Foundation

/// How the menu shows each pair's effects (labels and symbols: in the app).
public enum MenuEffectsMode: String, CaseIterable, Identifiable, Sendable {
    /// One line per pair with a summary of its chain.
    case compact
    /// Every effect of the chain, with bypass and buttons to open it.
    case list
    /// One effect at a time (with its graphics), switchable with ‹ ›.
    case single

    public var id: String {
        rawValue
    }
}

/// What new mixes and outputs get (Rules/Defaults): typed, over the table of strings it is kept
/// as (`Keys.outputDefaultChains` in settings.cson, `outputDefaultChains` in scenes) – "mix",
/// "pre", "post" (a saved chain's file name), "limit" (dBFS), "menuShow", "menuView".
public struct NewItemDefaults: Equatable, Sendable {
    /// Which of a new output's chains the menu bar's effects show.
    public enum MenuShows: String, CaseIterable, Sendable {
        case both, pre, post, none

        public func shows(post: Bool) -> Bool {
            self == .both || self == (post ? .post : .pre)
        }
    }

    /// As kept.
    public var table: [String: String] = [:]

    public init(table: [String: String] = [:]) {
        self.table = table
    }

    /// The saved chain a new mix gets.
    public var mixChain: String? {
        get { table["mix"] }
        set { table["mix"] = newValue }
    }

    /// The saved chain a new output gets (before its fader).
    public var outputChain: String? {
        get { table["pre"] }
        set { table["pre"] = newValue }
    }

    /// The saved chain a new output's post-fader chain gets.
    public var outputPostChain: String? {
        get { table["post"] }
        set { table["post"] = newValue }
    }

    /// A new output's brickwall limiter ceiling (nil: off).
    public var limitDB: Double? {
        get { table["limit"].flatMap(Double.init) }
        set { table["limit"] = newValue.map { String($0) } }
    }

    public var menuShows: MenuShows {
        get { table["menuShow"].flatMap(MenuShows.init(rawValue:)) ?? .both }
        set { table["menuShow"] = newValue == .both ? nil : newValue.rawValue }
    }

    /// How the menu bar's effects show a new output (nil: as they show the others).
    public var menuView: MenuEffectsMode? {
        get { table["menuView"].flatMap(MenuEffectsMode.init(rawValue:)) }
        set { table["menuView"] = newValue?.rawValue }
    }
}
