import MasterChainCore
import SwiftUI

/// A mute group's button in a member's strip: mutes every strip of the group.
struct MuteGroupButton: View {
    @Environment(RouterModel.self) private var model
    let group: MixerGroup

    var body: some View {
        Button {
            model.updateGroup(group.id) { $0.muted.toggle() }
        } label: {
            Text(verbatim: group.shortName)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
                .frame(minWidth: 22, minHeight: 18)
                .padding(.horizontal, 2)
                .foregroundStyle(group.muted ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 3).fill(group.muted ? Color.orange : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(Text("Mute group “\(group.name)”: mutes all its strips"))
    }
}

/// A strip's groups (a mix's, a source's in a mix, an output pair's) (its context menu): in or out of each, a new one with it,
/// rename, delete. Outputs are members by their strip ID (`RouterModel.outputStripID`).
struct MixGroupsMenu: View {
    @Environment(RouterModel.self) private var model
    let mix: UUID

    var body: some View {
        Menu("Groups") {
            let groups = model.mixerState.mixerGroups
            section("Mute groups", groups.filter { $0.kind == .mute })
            Button("New mute group with this strip") { model.addGroup(.mute, with: mix) }
            Divider()
            section("Linked faders", groups.filter { $0.kind == .link })
            Button("New fader link with this strip") { model.addGroup(.link, with: mix) }
            if !groups.isEmpty {
                Divider()
                Menu("Rename") {
                    ForEach(groups) { group in
                        Button(group.name) {
                            if let name = askForNewName(String(localized: "Rename “\(group.name)”"), current: group.name) {
                                model.updateGroup(group.id) { $0.name = name }
                            }
                        }
                    }
                }
                Menu("Delete") {
                    ForEach(groups) { group in
                        Button(group.name, role: .destructive) { model.removeGroup(group.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ groups: [MixerGroup]) -> some View {
        if !groups.isEmpty {
            Section(title) {
                ForEach(groups) { group in
                    Button {
                        model.toggleMember(mix, of: group.id)
                    } label: {
                        if group.members.contains(mix) { Label(group.name, systemImage: "checkmark") } else { Text(group.name) }
                    }
                }
            }
        }
    }
}
