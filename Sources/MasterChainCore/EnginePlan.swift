import Foundation

/// Everything the engine takes of the input mixes, worked out by the Rust foundation at once
/// (`masterchain_core::mixer::engine_plan`): its sources, its mixes (a mix's lanes each one of
/// them) and their order.
public struct EnginePlan: Decodable, Sendable {
    /// A source in an engine mix: its index among the engine's sources, its gains to the
    /// lane's sides.
    public struct LaneSource: Decodable, Sendable {
        public var source: Int
        public var left: Float
        public var right: Float
    }

    /// One engine mix (a lane of a mix).
    public struct Mix: Decodable, Sendable {
        public var index: Int
        public var gain: Float
        /// The balance on its sides.
        public var balance: [Float]
        public var sources: [LaneSource]
        /// Per side: the output channels (low and high 64 bits).
        public var outputs: [[UInt64]]
        /// Per side: the engine mix sides it plays into (bit 2 × mix + side).
        public var into: [[UInt64]]
    }

    public var sources: [InputMixStorage.Source] = []
    public var mixes: [Mix] = []
    /// Per mix: its lanes' engine mixes.
    public var lanes: [[Int]] = []
    /// The engine mixes in the order they are worked out.
    public var order: [Int] = []

    /// The plan of these mixes (none understood: an empty one, all off).
    public static func of(_ mixes: [InputMix]) -> EnginePlan {
        MixerCore.call("plan", mixes: mixes) ?? EnginePlan()
    }
}
