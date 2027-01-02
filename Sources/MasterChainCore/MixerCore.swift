import Foundation
import MasterChainRust

/// What the input mixer does to the mixes, by the Rust foundation (`masterchain_core::mixer`, the
/// same for every system): the mixes and the operation's other values cross as JSON. Once per
/// change: a mix or source comes back with what is worked out of it (`facts`).
enum MixerCore {
    /// Runs an operation; its result decoded (nil: the operation or arguments weren't understood).
    static func call<Result: Decodable>(_ operation: String, mixes: [InputMix], _ arguments: [String: Any] = [:],
                                        as _: Result.Type = Result.self) -> Result?
    {
        // The mixes' JSON written straight in (asked on every change: no detour through objects).
        var object = arguments
        object["multichannel"] = InputMix.multichannel
        guard let encoded = try? JSONEncoder().encode(mixes),
              let rest = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        let text = "{\"mixes\":" + String(decoding: encoded, as: UTF8.self) + "," + String(decoding: rest.dropFirst(), as: UTF8.self)
        guard let answer = rustString(mc_mixer(operation, text)) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: Data(answer.utf8))
    }

    /// Runs an operation on the arguments as they are (`multichannel` added).
    static func run<Result: Decodable>(_ operation: String, _ arguments: [String: Any], as _: Result.Type = Result.self) -> Result? {
        var object = arguments
        object["multichannel"] = InputMix.multichannel
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = rustString(mc_mixer(operation, String(decoding: data, as: UTF8.self))) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: Data(text.utf8))
    }

    /// A value as the JSON object it encodes to (for the arguments).
    static func object(_ value: some Encodable) -> Any? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private struct WithFacts<Facts: Decodable>: Decodable {
        var facts: Facts
    }

    /// Runs an operation on one value, its JSON written straight into the arguments (no
    /// detour through objects: asked on every change).
    private static func run<Result: Decodable>(_ operation: String, key: String, _ value: some Encodable, as _: Result.Type) -> Result? {
        guard let encoded = try? JSONEncoder().encode(value) else { return nil }
        let arguments = "{\"multichannel\":\(InputMix.multichannel),\"\(key)\":" + String(decoding: encoded, as: UTF8.self) + "}"
        guard let text = rustString(mc_mixer(operation, arguments)) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: Data(text.utf8))
    }

    /// What is worked out of a mix.
    static func facts(of mix: InputMix) -> InputMix.Facts? {
        run("facts", key: "mix", mix, as: WithFacts<InputMix.Facts>.self)?.facts
    }

    /// What is worked out of a source.
    static func facts(of source: MixSource) -> MixSource.Facts? {
        run("sourceFacts", key: "source", source, as: WithFacts<MixSource.Facts>.self)?.facts
    }

    /// A mix changed by an operation of `masterchain_core::mixer::edit` (nil: not understood).
    static func edited(_ mix: InputMix, _ operation: String, _ arguments: [String: Any]) -> InputMix? {
        guard let object = object(mix) else { return nil }
        return run("edit", ["mix": object, "op": operation, "args": arguments])
    }

    /// A source changed by an operation of `masterchain_core::mixer::edit_source`.
    static func edited(_ source: MixSource, _ operation: String, _ arguments: [String: Any]) -> MixSource? {
        guard let object = object(source) else { return nil }
        return run("editSource", ["source": object, "op": operation, "args": arguments])
    }

    /// Channel names and downmix shares per count of channels, asked once.
    struct Tables: Decodable, Sendable {
        var names: [[String]] = []
        var downmix: [[[Float]]] = []

        func name(_ channel: Int, of count: Int) -> String {
            count >= 0 && count < names.count && channel >= 0 && channel < names[count].count ? names[count][channel] : "\(channel + 1)"
        }

        func downmix(_ channel: Int, of count: Int) -> (left: Float, right: Float) {
            let list = downmix.indices.contains(count) ? downmix[count] : downmix.last ?? []
            guard channel >= 0, channel < list.count, list[channel].count == 2 else { return channel % 2 == 0 ? (0.7071, 0) : (0, 0.7071) }
            return (list[channel][0], list[channel][1])
        }
    }

    static let tables: Tables = run("tables", [:]) ?? Tables()
}
