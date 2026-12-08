import MasterChainCore
import SwiftUI

/// The VCA and mute groups as strips, between the mixes and the outputs.
struct MixerGroupsSection: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(model.mixerState.mixerGroups) { group in
                MixerGroupStrip(group: group)
            }
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
    }
}

/// A group's strip: its name, members, mute and (a VCA) its fader.
struct MixerGroupStrip: View {
    @Environment(RouterModel.self) private var model
    let group: MixerGroup

    var body: some View {
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: group.kind == .vca ? "slider.vertical.3" : "speaker.slash").resizable().scaledToFit()
            } title: {
                Text(group.name).lineLimit(1)
                    .help(group.kind == .vca ? Text("VCA group") : Text("Mute group"))
            }
            GroupMembersMenu(group: group)
            MuteButton(muted: group.muted) {
                model.updateGroup(group.id) { $0.muted.toggle() }
            }
            .help("Mutes every mix of the group")
            if group.kind == .vca {
                FaderArea {
                    VerticalFader(db: group.volumeDB, range: MixerGroup.volumeRange,
                                  help: Text("Moves the levels of all the group's mixes; their own faders stay (double-click: 0 dB)"),
                                  name: group.name,
                                  retroAccent: .red)
                    { db in
                        model.updateGroup(group.id) { $0.volumeDB = db }
                    }
                }
                Text(group.volumeDB <= MixerGroup.volumeRange.lowerBound ? "-∞" : String(format: "%+.1f dB", group.volumeDB))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Spacer(minLength: 0)
            }
        }
        .modifier(StripBackground(highlighted: false, tint: nil, key: "group-\(group.id.uuidString)"))
        .contextMenu {
            Button("Rename…") {
                if let name = askForNewName(String(localized: "Rename “\(group.name)”"), current: group.name) {
                    model.updateGroup(group.id) { $0.name = name }
                }
            }
            Button("Delete the group", role: .destructive) { model.removeGroup(group.id) }
        }
    }
}

/// The mixes in a group, to check and uncheck.
struct GroupMembersMenu: View {
    @Environment(RouterModel.self) private var model
    let group: MixerGroup

    var body: some View {
        Menu {
            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                Button {
                    model.toggleMember(mix.id, of: group.id)
                } label: {
                    let title = model.mixName(index)
                    if group.members.contains(mix.id) { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Text(group.members.isEmpty ? String(localized: "No mixes") : String(localized: "\(group.members.count) mixes")).font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// A mix's groups (its context menu): in or out of each, or a new one with it.
struct MixGroupsMenu: View {
    @Environment(RouterModel.self) private var model
    let mix: UUID

    var body: some View {
        Menu("Groups") {
            ForEach(model.mixerState.mixerGroups) { group in
                Button {
                    model.toggleMember(mix, of: group.id)
                } label: {
                    if group.members.contains(mix) { Label(group.name, systemImage: "checkmark") } else { Text(group.name) }
                }
            }
            if !model.mixerState.mixerGroups.isEmpty { Divider() }
            Button("New VCA group with this mix") { model.addGroup(.vca, with: mix) }
            Button("New mute group with this mix") { model.addGroup(.mute, with: mix) }
        }
    }
}
