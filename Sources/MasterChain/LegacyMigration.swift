import Foundation

/// MasterChain used to be called MultiStereo (bundle ID de.multistereo.app). On the first
/// launch under the new name, this takes over the old settings, saved chains, presets and
/// window positions, so nothing is lost by the rename.
enum LegacyMigration {
    static let oldBundleID = "de.multistereo.app"
    private static let doneKey = "migratedFromMultiStereo"

    static func runOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)

        // Settings (only keys not set under the new name yet).
        if let old = defaults.persistentDomain(forName: oldBundleID) {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                // Window positions were saved under names starting with the old app name.
                let newKey = key.replacingOccurrences(of: "NSWindow Frame MultiStereo", with: "NSWindow Frame MasterChain")
                defaults.set(value, forKey: newKey)
            }
        }

        // ~/Library/Application Support/MultiStereo (FX Chains, JSFX Presets) → …/MasterChain
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldFolder = support.appendingPathComponent("MultiStereo", isDirectory: true)
        let newFolder = support.appendingPathComponent("MasterChain", isDirectory: true)
        if fm.fileExists(atPath: oldFolder.path), !fm.fileExists(atPath: newFolder.path) {
            try? fm.moveItem(at: oldFolder, to: newFolder)
        }
    }
}
