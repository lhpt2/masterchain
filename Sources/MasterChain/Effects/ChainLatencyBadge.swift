import MasterChainModel
import SwiftUI

/// The delay a chain adds (its effects' lookahead, linear phase …), where the chain is: nothing
/// below half a millisecond, orange from 20 ms (noticeable when monitoring or with video).
/// Read once a second (plugins may change it, e.g. with their lookahead setting).
struct ChainLatencyBadge: View {
    @Environment(RouterModel.self) private var model
    let chainIndex: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let ms = model.chainLatencyMS(chainIndex)
            if ms >= 0.5 {
                Text(String(format: "%.1f ms", ms))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ms >= 20 ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .help(Text("The delay this chain's effects add (lookahead, linear phase …)"))
                    .accessibilityLabel(Text("Latency"))
            }
        }
    }
}
