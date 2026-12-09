import Foundation

/// What undo and redo bring back: the setup the user changes (routing, volumes, chains and their
/// effects' settings, EQs, mixes and their sources, input gains) on one device.
public struct SetupSnapshot: Equatable, Sendable {
    public var device: String
    public var routes: [ChannelSource]
    public var pairVolumes: [PairVolume]
    public var pairEffects: [[EffectSlot]]
    public var chainBypassed: [Bool]
    public var chainAutoGain: [Bool]
    public var eqProfiles: [EQProfile]
    public var inputMixes: [InputMix]
    public var sourceChains: [SourceChain]
    public var sourceInputGains: [String: Double]
    public var newAppMixIDs: [UUID]

    public init(device: String, routes: [ChannelSource], pairVolumes: [PairVolume], pairEffects: [[EffectSlot]],
                chainBypassed: [Bool], chainAutoGain: [Bool], eqProfiles: [EQProfile], inputMixes: [InputMix],
                sourceChains: [SourceChain], sourceInputGains: [String: Double], newAppMixIDs: [UUID])
    {
        self.device = device
        self.routes = routes
        self.pairVolumes = pairVolumes
        self.pairEffects = pairEffects
        self.chainBypassed = chainBypassed
        self.chainAutoGain = chainAutoGain
        self.eqProfiles = eqProfiles
        self.inputMixes = inputMixes
        self.sourceChains = sourceChains
        self.sourceInputGains = sourceInputGains
        self.newAppMixIDs = newAppMixIDs
    }

    /// The part of the setup a step changed (for its name).
    public enum Part: Sendable {
        case effects, eq, mixer, routing, volume
    }

    /// Without the plugins' own saved states (they are copied in now and then: no change).
    public var comparable: SetupSnapshot {
        var state = self
        state.pairEffects = pairEffects.map { $0.map(\.withoutOwnState) }
        state.sourceChains = sourceChains.map { chain in
            var chain = chain
            chain.effects = chain.effects.map(\.withoutOwnState)
            return chain
        }
        return state
    }

    /// What changed from `old` to this (both `comparable`).
    public func changedPart(from old: SetupSnapshot) -> Part {
        if pairEffects != old.pairEffects || sourceChains != old.sourceChains || chainBypassed != old.chainBypassed
            || chainAutoGain != old.chainAutoGain
        {
            return .effects
        }
        if eqProfiles != old.eqProfiles {
            return .eq
        }
        if inputMixes != old.inputMixes || newAppMixIDs != old.newAppMixIDs || sourceInputGains != old.sourceInputGains {
            return .mixer
        }
        if routes != old.routes {
            return .routing
        }
        return .volume
    }
}
