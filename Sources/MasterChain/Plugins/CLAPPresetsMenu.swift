#if CLAP
    import AppKit
    import Foundation
    import MasterChainCore
    import MasterChainModel
    import SwiftUI

    /// Presets of a CLAP effect: your saved ones.
    struct CLAPPresetsMenu: View {
        @Environment(RouterModel.self) private var model
        let slotID: UUID
        var compact = false

        var body: some View {
            let shared = model.reaperCLAPPresets(slotID)
            return Menu {
                if shared.isEmpty {
                    Text("No presets yet")
                } else {
                    Section("Your presets") {
                        ForEach(shared, id: \.name) { preset in
                            Button(preset.name) { model.applyCLAPPreset(state: preset.state, named: preset.name, slot: slotID) }
                        }
                    }
                }
                Divider()
                Button("Save preset…") { model.saveCLAPPreset(slot: slotID) }
                Button("Import preset…") { model.importCLAPPreset(slot: slotID) }
                Button("Export preset…") { model.exportCLAPPreset(slot: slotID) }
                Button("Export preset library…") { model.exportCLAPLibrary(slot: slotID) }
                    .disabled(shared.isEmpty)
                if !shared.isEmpty {
                    Menu("Delete preset") {
                        ForEach(shared, id: \.name) { preset in
                            Button(preset.name) { model.deleteCLAPPreset(named: preset.name, slot: slotID) }
                        }
                    }
                }
                Divider()
                Button("Show presets folder") { model.revealCLAPPresets(slot: slotID) }
            } label: {
                if compact {
                    Image(systemName: "list.bullet.rectangle")
                } else {
                    Text("Presets")
                }
            }
            .fixedSize()
            .disabled(model.clapNode(slotID) == nil)
            .help("Presets")
        }
    }
#endif
