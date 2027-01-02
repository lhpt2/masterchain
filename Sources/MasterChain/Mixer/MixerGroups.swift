import MasterChainCore
import MasterChainModel
import SwiftUI

/// A mute group's button in a member's strip: mutes every strip of the group.
struct MuteGroupButton: View {
    @Environment(RouterModel.self) private var model
    let group: MixerGroup
    /// The column beside the meters they are stacked in (`GroupColumn`).
    static let width: CGFloat = 26

    var body: some View {
        Button {
            model.updateGroup(group.id) { $0.muted.toggle() }
        } label: {
            Text(verbatim: group.shortName)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
                .frame(width: Self.width, height: 18)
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

/// The mixer's groups bar (on the right): the mute groups as toggle buttons, below them the
/// fader links, each with a menu of the strips in it.
struct MixerGroupBar: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let groups = model.mixerGroups
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 6) {
                header("Mute groups", kind: .mute)
                ForEach(groups.filter { $0.kind == .mute }) { group in
                    HStack(spacing: 4) {
                        Toggle(isOn: Binding(get: { group.muted }, set: { on in model.updateGroup(group.id) { $0.muted = on } })) {
                            Text(verbatim: group.name).lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .toggleStyle(.button)
                        .tint(.orange)
                        .help(Text("Mute group “\(group.name)”: mutes all its strips"))
                        GroupMembersMenu(group: group)
                    }
                }
                Divider().padding(.vertical, 4)
                header("Fader links", kind: .link)
                // The volume keys' faders: a fixed group, moved by the keys and OSC only (by as
                // much each, as VCA) – not linked to each other.
                HStack(spacing: 4) {
                    Image(systemName: "speaker.wave.2.circle").font(.caption).foregroundStyle(.secondary)
                    Text("Volume keys").lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: "\(model.volumeKeyStripCount)").font(.caption).foregroundStyle(.secondary)
                    VolumeKeysMembersMenu()
                }
                .help(Text("The faders the volume keys (and OSC) move, each by as much (as VCA). They don't move each other: not a link."))
                ForEach(groups.filter { $0.kind == .link }) { group in
                    HStack(spacing: 4) {
                        Image(systemName: "link").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: group.name).lineLimit(1).helpWhenTruncated(group.name)
                        Spacer(minLength: 0)
                        Text(verbatim: "\(group.members.count)").font(.caption).foregroundStyle(.secondary)
                        GroupMembersMenu(group: group)
                    }
                }
            }
            .padding(8)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private func header(_ title: LocalizedStringKey, kind: MixerGroup.Kind) -> some View {
        HStack {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            Button {
                model.addGroup(kind)
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help(kind == .mute ? Text("New mute group") : Text("New fader link"))
        }
    }
}

/// A group's strips: each in or out with a click (sources under their mix), rename, delete.
struct GroupMembersMenu: View {
    @Environment(RouterModel.self) private var model
    let group: MixerGroup

    var body: some View {
        let strips = model.groupableStrips
        Menu {
            ForEach(strips.filter { $0.inMix == nil }) { strip in
                let sources = strips.filter { $0.inMix == strip.id }
                if sources.isEmpty {
                    item(strip, title: strip.title)
                } else {
                    Menu(strip.title) {
                        item(strip, title: String(localized: "The mix itself"))
                        Divider()
                        ForEach(sources) { source in
                            item(source, title: source.title.split(separator: ": ", maxSplits: 1).last.map(String.init) ?? source.title)
                        }
                    }
                }
            }
            Divider()
            Button("Rename…") {
                if let name = askForNewName(String(localized: "Rename “\(group.name)”"), current: group.name) {
                    model.updateGroup(group.id) { $0.name = name }
                }
            }
            Button("Delete", role: .destructive) { model.removeGroup(group.id) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("The strips in “\(group.name)”"))
    }

    private func item(_ strip: RouterModel.GroupableStrip, title: String) -> some View {
        Button {
            model.toggleMember(strip.id, of: group.id)
        } label: {
            if group.members.contains(strip.id) { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// The volume keys' group: which output pairs and mixes the keys move (the same switches as the
/// menu bar's and the settings'). Fixed: no rename, no delete, no sources.
struct VolumeKeysMembersMenu: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let strips = model.groupableStrips.filter { $0.inMix == nil }
        Menu {
            ForEach(strips) { strip in
                let on = model.followsVolumeKeys(strip.id)
                Button {
                    model.setFollowsVolumeKeys(strip.id, !on)
                } label: {
                    if on { Label(strip.title, systemImage: "checkmark") } else { Text(strip.title) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("The strips the volume keys move"))
    }
}

/// A strip's switch for the volume keys' group (an output pair's, a mix's): a checkbox with a
/// speaker, narrow enough for any strip (the name in its tooltip) – the same as the groups bar's.
struct VolumeKeysToggle: View {
    @Environment(RouterModel.self) private var model
    let strip: UUID

    var body: some View {
        Toggle(isOn: Binding(get: { model.followsVolumeKeys(strip) }, set: { model.setFollowsVolumeKeys(strip, $0) })) {
            Image(systemName: "speaker.wave.2").font(.caption)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .fixedSize()
        .help("Volume keys: the keyboard's volume keys (and OSC) move this fader, as the others in the group (Volume keys in the groups bar)")
    }
}
