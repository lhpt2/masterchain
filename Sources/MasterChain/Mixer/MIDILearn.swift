import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// What a control on a strip moves, for MIDI learn: a mix, a source in a mix, or an output pair.
enum MIDITarget: Equatable {
    case mix(UUID)
    case source(UUID, mix: UUID)
    case output(Int)

    enum Control { case volume, mute, pan }

    /// The OSC address the control has (MIDI controls are learned onto these, see
    /// `RemoteControl`); nil if there is none (outputs have no pan).
    @MainActor
    func address(_ control: Control, model: RouterModel) -> String? {
        switch self {
        case let .output(pair):
            switch control {
            case .volume: return "/masterchain/output/\(pair + 1)/volume"
            case .mute: return "/masterchain/output/\(pair + 1)/mute/toggle"
            case .pan: return nil
            }
        case .mix, .source:
            var mix: UUID
            var source: UUID?
            switch self {
            case let .source(id, owner): (mix, source) = (owner, id)
            case let .mix(id): (mix, source) = (id, nil)
            case .output: return nil
            }
            let path = switch control {
            case .volume: "volume"
            case .mute: "mute/toggle"
            case .pan: "pan"
            }
            return model.remoteControl?.trackAddress(mix: mix, source: source, path)
        }
    }
}

extension RouterModel {
    /// Learns the next MIDI control moved onto `address` – MIDI is switched on for it if it was
    /// off (all inputs, unless one is chosen in Settings → Remote control).
    func learnMIDI(_ address: String) {
        if !Stored.bool(Keys.midiEnabled) {
            defaults.set(true, forKey: Keys.midiEnabled)
            remoteControl?.configure()
        }
        remoteControl?.learn(address)
    }
}

/// Right-click on a control: "MIDI Learn" (the next MIDI control moved drives it), the controls
/// learned onto it and forgetting them – as in a DAW. While it learns, the control is outlined.
struct MIDILearnable: ViewModifier {
    @Environment(RouterModel.self) private var model
    let target: MIDITarget
    let control: MIDITarget.Control

    func body(content: Content) -> some View {
        let address = target.address(control, model: model)
        let learning = address != nil && model.viewState.midiLearning == address
        content
            .overlay {
                if learning {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.orange, lineWidth: 2)
                        .padding(-2)
                        .allowsHitTesting(false)
                        .help("Move a MIDI control to assign it (right-click to cancel)")
                }
            }
            .contextMenu {
                if let address {
                    MIDILearnItems(address: address, learning: learning)
                }
            }
    }
}

/// The MIDI learn items of a control's menu (also for menus that have more in them).
struct MIDILearnItems: View {
    @Environment(RouterModel.self) private var model
    let address: String
    let learning: Bool

    var body: some View {
        let _ = model.viewState.fileRevision // the learned controls change
        let learned = model.remoteControl?.learnedControls(for: address) ?? []
        if learning {
            Button("Cancel MIDI Learn") { model.remoteControl?.learn(nil) }
        } else {
            Button(learned.isEmpty ? "MIDI Learn" : "MIDI Learn (another control)") { model.learnMIDI(address) }
        }
        if !learned.isEmpty {
            Text("MIDI: \(learned.joined(separator: ", "))")
            Button("Forget MIDI Control") { model.remoteControl?.forget(address: address) }
        }
    }
}

extension View {
    /// MIDI learn by right-click on this control (see `MIDILearnable`).
    func midiLearnable(_ target: MIDITarget, _ control: MIDITarget.Control) -> some View {
        modifier(MIDILearnable(target: target, control: control))
    }
}
