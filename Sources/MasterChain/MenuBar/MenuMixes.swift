import AppKit
import MasterChainCore
import SwiftUI

/// What a speaker's or headphones' own volume buttons change besides the outputs on it.
struct DeviceButtonsPicker: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Picker("Speaker buttons", selection: Bindable(model.audioState).deviceButtonsTarget) {
                Text("Only that speaker").tag(DeviceButtonsTarget.own)
                Text("Like the volume keys").tag(DeviceButtonsTarget.keys)
                Text("Chosen outputs and mixes").tag(DeviceButtonsTarget.mixes)
            }
            .controlSize(.small)
            .fixedSize()
            .help("What a speaker's or headphones' own volume buttons change besides the outputs on it (needs the interfaces' own volume: Settings → Audio)")
            if model.audioState.deviceButtonsTarget == .mixes {
                DeviceButtonsChoice()
            }
            // Linked faders move along with what the buttons change.
            if model.mixerGroups.contains(where: { $0.kind == .link && $0.members.count > 1 }) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Linked faders: what the buttons move takes the others of its link along")
            }
        }
    }
}

/// The outputs and mixes a device's volume buttons change (besides the outputs on it).
struct DeviceButtonsChoice: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let state = model.audioState
        let count = state.deviceButtonPairs.count + model.mixIDs(state.deviceButtonMixes).count
        Menu {
            Section("Outputs") {
                ForEach(0 ..< model.pairCount, id: \.self) { pair in
                    Toggle(model.outputPairTitle(pair), isOn: Binding(
                        get: { state.deviceButtonPairs.contains(pair) },
                        set: { on in
                            state.deviceButtonPairs.removeAll { $0 == pair }
                            if on { state.deviceButtonPairs.append(pair) }
                        },
                    ))
                }
            }
            Section("Mixes") {
                ForEach(model.inputMixes) { mix in
                    Toggle(model.displayName(ofMix: mix.id), isOn: Binding(
                        get: { state.deviceButtonMixes.contains(mix.id.uuidString) },
                        set: { on in
                            state.deviceButtonMixes.removeAll { $0 == mix.id.uuidString }
                            if on { state.deviceButtonMixes.append(mix.id.uuidString) }
                        },
                    ))
                }
            }
        } label: {
            Text(count == 0 ? String(localized: "Choose…") : String(localized: "\(count) chosen"))
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .fixedSize()
        .help("The outputs and mixes the speaker's buttons change")
    }
}

/// A menu of the mixes to tick (stored as their IDs).
struct MixChoiceMenu: View {
    @Environment(RouterModel.self) private var model
    let title: Text
    @Binding var chosen: [String]

    var body: some View {
        Menu {
            ForEach(model.inputMixes) { mix in
                Toggle(model.displayName(ofMix: mix.id), isOn: Binding(
                    get: { chosen.contains(mix.id.uuidString) },
                    set: { on in
                        chosen.removeAll { $0 == mix.id.uuidString }
                        if on { chosen.append(mix.id.uuidString) }
                    },
                ))
            }
            if model.inputMixes.isEmpty {
                Text("No mixes")
            }
        } label: {
            title
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .fixedSize()
    }
}

/// Chosen mixes under the outputs in the menu bar: each with mute, its fader, the outputs it
/// plays on and whether the volume keys change it.
struct MenuMixesView: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let shown = model.mixIDs(model.audioState.menuMixes)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Mixes")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                MixChoiceMenu(title: Text(Image(systemName: "slider.horizontal.3")), chosen: Bindable(model.audioState).menuMixes)
                    .help("Which mixes the menu shows")
            }
            ForEach(shown, id: \.self) { id in
                if let mix = model.inputMixes.first(where: { $0.id == id }) {
                    MenuMixRow(mix: mix)
                }
            }
        }
    }
}

private struct MenuMixRow: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        HStack(spacing: 6) {
            Button {
                model.updateMix(mix.id) { $0.muted.toggle() }
            } label: {
                Image(systemName: mix.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 20)
                    .foregroundStyle(mix.muted ? Color.red : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(mix.muted ? Text("Unmute") : Text("Mute"))

            Text(model.displayName(ofMix: mix.id))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 90, alignment: .leading)

            Slider(value: Binding(
                get: { mix.volumeDB },
                set: { db in model.updateMix(mix.id) { $0.volumeDB = db; $0.muted = false } },
            ), in: InputMix.volumeRange)
                .controlSize(.small)
                .disabled(mix.muted)
                .accessibilityLabel(Text(model.displayName(ofMix: mix.id)))

            Text(String(format: "%+.0f dB", mix.volumeDB))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)

            // The outputs it plays on.
            Menu {
                ForEach(0 ..< model.pairCount, id: \.self) { pair in
                    Toggle(model.outputPairTitle(pair), isOn: Binding(
                        get: { mix.outputPairs.contains(pair) },
                        set: { on in
                            if let index = model.inputMixes.firstIndex(where: { $0.id == mix.id }) {
                                model.setMix(index, onPair: pair, on)
                            }
                        },
                    ))
                }
            } label: {
                Text(mix.outputPairs.isEmpty ? "–" : mix.outputPairs.sorted().map { model.entityLabel($0) }.joined(separator: ", "))
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .frame(maxWidth: 80)
            .help("The outputs this mix plays on")

            if model.volumeKeysEnabled {
                Toggle(isOn: Binding(
                    get: { model.mixFollowsVolumeKeys(mix.id) },
                    set: { model.setMixFollowsVolumeKeys(mix.id, $0) },
                )) {
                    Image(systemName: "keyboard")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Change this mix with the volume keys")
            }
        }
    }
}
