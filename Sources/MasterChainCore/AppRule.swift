import Foundation

/// A rule for an application: what MasterChain does with it on its own.
public struct AppRule: Codable, Equatable, Identifiable, Sendable {
    public enum Action: Codable, Equatable, Hashable, Sendable {
        /// Never processed: left out of the stereo mix, it plays as without MasterChain.
        case exclude
        /// Into this mix (an input mix, or the stereo mix with settings of its own) once it plays.
        case mix(UUID)
    }

    public var id = UUID()
    public var bundleID: String
    public var name: String
    public var action: Action
    /// A saved chain (its file name in the chains folder) the application gets in the mix –
    /// when its chain is still empty.
    public var chain: String?
    public var enabled = true

    public init(id: UUID = UUID(), bundleID: String, name: String, action: Action, chain: String? = nil,
                enabled: Bool = true)
    {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.action = action
        self.chain = chain
        self.enabled = enabled
    }

    /// The mix an enabled "mix" rule puts its application into.
    public var mix: UUID? {
        guard enabled, case let .mix(id) = action else { return nil }
        return id
    }

    /// The mix to put the application into now: its rule's, if that mix is there and no mix has
    /// the application yet.
    public func mixToJoin(in mixes: [InputMix]) -> UUID? {
        let key = MixSource.Kind.app(bundleID: bundleID, name: name).key
        guard let mix, mixes.contains(where: { $0.id == mix }),
              !mixes.contains(where: { $0.sources.contains { $0.kind.key == key } }) else { return nil }
        return mix
    }
}

extension [AppRule] {
    /// The applications left out of the stereo mix (the enabled "exclude" rules).
    public var excluded: Set<String> {
        Set(filter { $0.enabled && $0.action == .exclude }.map(\.bundleID))
    }
}
