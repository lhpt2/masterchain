import MasterChainFoundation

#if AUDIO_UNITS
    import AudioToolbox
    import Foundation
    import MasterChainCore

    /// Audio Units (AUv2 `.component` bundles) in folders of the user's choice, besides the ones
    /// macOS knows (`/Library/Audio/Plug-Ins/Components`, `~/Library/Audio/Plug-Ins/Components`):
    /// registered for MasterChain only, while it runs, from each bundle's `AudioComponents` entries
    /// (their factory function). AUv3 plugins come with their app and aren't found in folders.
    package enum AUFolders {
        /// The components registered so far (by bundle path), so a folder searched again doesn't
        /// register them twice.
        private static var registered: [String: [AUComponent]] = [:]

        /// Registers the components in these folders (and their subfolders) that macOS doesn't
        /// know yet; returns all components found there.
        @discardableResult
        package static func register(_ folders: [String]) -> [AUComponent] {
            var found: [AUComponent] = []
            for folder in folders {
                for bundle in componentBundles(in: URL(fileURLWithPath: folder), depth: 0) {
                    found += register(bundle)
                }
            }
            return found
        }

        private static func componentBundles(in folder: URL, depth: Int) -> [URL] {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
            return entries.flatMap { url -> [URL] in
                if url.pathExtension == "component" {
                    return [url]
                }
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return isFolder && depth < 3 ? componentBundles(in: url, depth: depth + 1) : []
            }
        }

        private static func register(_ url: URL) -> [AUComponent] {
            if let known = registered[url.path] {
                return known
            }
            guard let info = Bundle(url: url)?.infoDictionary,
                  let entries = info["AudioComponents"] as? [[String: Any]],
                  let cfBundle = CFBundleCreate(kCFAllocatorDefault, url as CFURL) else { return [] }
            var components: [AUComponent] = []
            for entry in entries {
                guard let type = fourCC(entry["type"]), let subtype = fourCC(entry["subtype"]),
                      let manufacturer = fourCC(entry["manufacturer"]),
                      let factoryName = entry["factoryFunction"] as? String else { continue }
                let fullName = entry["name"] as? String ?? url.deletingPathExtension().lastPathComponent
                let version = (entry["version"] as? NSNumber)?.uint32Value ?? 0
                var description = AudioComponentDescription(componentType: type, componentSubType: subtype,
                                                            componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0)
                // "Vendor: Plugin" – the usual AU name.
                let parts = fullName.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let component = AUComponent(type: type, subtype: subtype, manufacturer: manufacturer,
                                            name: parts.count == 2 ? parts[1] : fullName,
                                            manufacturerName: parts.count == 2 ? parts[0] : "")
                // Known to macOS already (installed in a standard folder too): as it is.
                if AudioComponentFindNext(nil, &description) != nil {
                    components.append(component)
                    continue
                }
                guard CFBundleLoadExecutable(cfBundle),
                      let pointer = CFBundleGetFunctionPointerForName(cfBundle, factoryName as CFString)
                else {
                    Log.plugins.note("%@ has no factory function %@", url.path, factoryName)
                    continue
                }
                let factory = unsafeBitCast(pointer, to: AudioComponentFactoryFunction.self)
                // (Swift sees its result as never nil; a failure shows when the unit is loaded.)
                _ = AudioComponentRegister(&description, fullName as CFString, version, factory)
                Log.plugins.note("registered the Audio Unit %@ from %@", fullName, url.path)
                components.append(component)
            }
            registered[url.path] = components
            return components
        }

        /// A four-character code from Info.plist ("aufx"), or a number.
        private static func fourCC(_ value: Any?) -> UInt32? {
            if let number = value as? NSNumber {
                return number.uint32Value
            }
            guard let text = value as? String, text.utf8.count == 4 else { return nil }
            return text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        }
    }
#endif
