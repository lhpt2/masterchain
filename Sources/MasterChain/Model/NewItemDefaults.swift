import Foundation

/// What new mixes and outputs get (Rules/Defaults): typed, over the table of strings it is kept
/// as (`Keys.outputDefaultChains` in settings.cson, `outputDefaultChains` in scenes) – "mix",
/// "pre", "post" (a saved chain's file name), "limit" (dBFS), "menuShow", "menuView".
struct NewItemDefaults: Equatable {
    /// Which of a new output's chains the menu bar's effects show.
    enum MenuShows: String, CaseIterable {
        case both, pre, post, none

        func shows(post: Bool) -> Bool {
            self == .both || self == (post ? .post : .pre)
        }
    }

    /// As kept.
    var table: [String: String] = [:]

    /// The saved chain a new mix gets.
    var mixChain: String? {
        get { table["mix"] }
        set { table["mix"] = newValue }
    }

    /// The saved chain a new output gets (before its fader).
    var outputChain: String? {
        get { table["pre"] }
        set { table["pre"] = newValue }
    }

    /// The saved chain a new output's post-fader chain gets.
    var outputPostChain: String? {
        get { table["post"] }
        set { table["post"] = newValue }
    }

    /// A new output's brickwall limiter ceiling (nil: off).
    var limitDB: Double? {
        get { table["limit"].flatMap(Double.init) }
        set { table["limit"] = newValue.map { String($0) } }
    }

    var menuShows: MenuShows {
        get { table["menuShow"].flatMap(MenuShows.init(rawValue:)) ?? .both }
        set { table["menuShow"] = newValue == .both ? nil : newValue.rawValue }
    }

    /// How the menu bar's effects show a new output (nil: as they show the others).
    var menuView: MenuEffectsMode? {
        get { table["menuView"].flatMap(MenuEffectsMode.init(rawValue:)) }
        set { table["menuView"] = newValue?.rawValue }
    }
}
