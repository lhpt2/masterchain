import Foundation
import MasterChainRust

/// What the input mixer does to the mixes, by the Rust foundation (`masterchain_core::mixer`, the
/// same for every system): the mixes and the operation's other values cross as JSON.
enum MixerCore {
    /// Runs an operation; its result decoded (nil: the operation or arguments weren't understood).
    static func call<Result: Decodable>(_ operation: String, mixes: [InputMix], _ arguments: [String: Any] = [:],
                                        as _: Result.Type = Result.self) -> Result?
    {
        var object = arguments
        guard let encoded = try? JSONEncoder().encode(mixes),
              let list = try? JSONSerialization.jsonObject(with: encoded) else { return nil }
        object["mixes"] = list
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = rustString(mc_mixer(operation, String(decoding: data, as: UTF8.self))) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: Data(text.utf8))
    }

    /// A value as the JSON object it encodes to (for the arguments).
    static func object(_ value: some Encodable) -> Any? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }
}
