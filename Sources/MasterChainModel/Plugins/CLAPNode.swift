#if CLAP
    import AppKit
    import Foundation
    import MasterChainAudio
    import MasterChainCore
    import MasterChainRust

    /// An installed CLAP effect (from the shared CLAP host, the same as on Linux).
    package struct CLAPEffect: Identifiable, Hashable {
        package let id: String
        package let name: String
        package let vendor: String
        /// The `.clap` bundle.
        package let path: String
        /// Its CLAP features ("audio-effect", "reverb", …).
        package let features: [String]
    }

    /// A CLAP effect's parameter.
    package struct CLAPParam: Identifiable, Equatable {
        package let id: UInt32
        package let name: String
        /// Its group, e.g. "Filter/Envelope" (may be empty).
        package let module: String
        package let min: Double
        package let max: Double
        package let defaultValue: Double
        package let stepped: Bool
        /// Names of the values of a stepped parameter with few values.
        package let choices: [String]
    }

    /// The installed CLAP effects (`$CLAP_PATH`, ~/Library/Audio/Plug-Ins/CLAP,
    /// /Library/Audio/Plug-Ins/CLAP). Main thread.
    package enum CLAPHost {
        /// Looked for once; `rescan` looks again.
        package static func installed() -> [CLAPEffect] {
            (0 ..< mc_clap_effect_count()).compactMap { index -> CLAPEffect? in
                var info = McClapInfo()
                guard mc_clap_effect(index, &info) else { return nil }
                let features = text(info.features).split(separator: ",").map(String.init)
                return CLAPEffect(id: text(info.id), name: text(info.name), vendor: text(info.vendor),
                                  path: text(info.path), features: features)
            }
        }

        package static func rescan() {
            mc_clap_rescan()
        }

        /// Sets the folders looked in besides the usual ones (and looks again).
        package static func setFolders(_ folders: [String]) {
            let copies = folders.map { strdup($0) }
            defer { copies.forEach { free($0) } }
            let pointers = copies.map { UnsafePointer($0) }
            mc_clap_set_folders(pointers, pointers.count)
        }

        /// The folders looked in: `$CLAP_PATH`, the usual ones, the extra ones.
        package static func searchPaths() -> [String] {
            (0 ..< mc_clap_search_path_count()).compactMap { index in
                var buffer = [CChar](repeating: 0, count: 4096)
                return mc_clap_search_path(index, &buffer, buffer.count) ? String(cString: buffer) : nil
            }
        }

        /// The folder for the user's CLAP plugins.
        package static var userFolder: URL {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Audio/Plug-Ins/CLAP", isDirectory: true)
        }

        fileprivate static func text(_ pointer: UnsafePointer<CChar>?) -> String {
            pointer.map { String(cString: $0) } ?? ""
        }
    }

    package struct CLAPLoadError: LocalizedError {
        package let message: String
        package var errorDescription: String? {
            message
        }
    }

    /// A CLAP effect in a chain: the shared CLAP host (Rust, as on Linux) loads it and runs it in
    /// the engine's chain; parameters are set any time, its state and latency read on the main
    /// thread (the plugins' main thread).
    package final class CLAPNode: EffectNode {
        package let pluginID: String
        package let name: String
        package let sampleRate: Double
        package let params: [CLAPParam]
        /// The shared host's effect. Chains that run it keep it alive.
        private let clap: OpaquePointer

        /// Loads an effect with saved parameter values and/or its whole saved state.
        package init(id: String, name: String, values: [Int: Double], state: Data?, sampleRate: Double, blockSize: Int) throws {
            pluginID = id
            self.name = name
            self.sampleRate = sampleRate
            let ids = values.keys.sorted()
            let paramIDs = ids.map { UInt32(clamping: $0) }
            let paramValues = ids.map { values[$0] ?? 0 }
            var error = [CChar](repeating: 0, count: 2048)
            let loaded: OpaquePointer? = (state ?? Data()).withUnsafeBytes { raw in
                mc_clap_load(id, sampleRate, blockSize, paramIDs, paramValues, paramIDs.count,
                             state == nil ? nil : raw.bindMemory(to: UInt8.self).baseAddress, state?.count ?? 0,
                             &error, error.count)
            }
            guard let loaded else {
                let message = String(cString: error)
                throw CLAPLoadError(message: message.isEmpty ? String(localized: "The CLAP plugin could not be loaded.") : message)
            }
            clap = loaded
            params = (0 ..< mc_clap_param_count(loaded)).compactMap { index -> CLAPParam? in
                var p = McClapParam()
                guard mc_clap_param(loaded, index, &p) else { return nil }
                let choices = (0 ..< p.choice_count).map { CLAPHost.text(mc_clap_param_choice(loaded, index, $0)) }
                return CLAPParam(id: p.id, name: CLAPHost.text(p.name), module: CLAPHost.text(p.module),
                                 min: p.min, max: p.max, defaultValue: p.default_value, stepped: p.stepped, choices: choices)
            }
            // The files name the values (see `ReadableChains`).
            ReadableChains.clapParamNames[id] = Dictionary(params.map { (Int($0.id), $0.name) }, uniquingKeysWith: { first, _ in first })
            super.init()
        }

        deinit {
            // Main thread; a chain that still runs the effect keeps it until it is replaced.
            mc_clap_free(clap)
        }

        package override func addToChain(_ chains: OpaquePointer, pair: Int) {
            mc_chains_add_clap(chains, pair, clap, stage)
        }

        /// Its latency as it reports it (CLAP latency extension).
        package override func latencyFrames(sampleRate _: Double) -> Int {
            Int(mc_clap_latency(clap))
        }

        /// A parameter's current value (also as the plugin changed it).
        package func value(_ id: UInt32) -> Double? {
            let value = mc_clap_value(clap, id)
            return value.isNaN ? nil : value
        }

        /// Sets a parameter; it takes effect at the next block.
        package func set(_ id: UInt32, _ value: Double) {
            mc_clap_set(clap, id, value)
        }

        /// All parameters' current values, by parameter ID (as saved with the slot).
        package var values: [Int: Double] {
            Dictionary(params.compactMap { p in value(p.id).map { (Int(p.id), $0) } }, uniquingKeysWith: { a, _ in a })
        }

        // MARK: Its window (embedded into a view of ours)

        /// Whether it has a window MasterChain can show.
        package var hasGUI: Bool {
            mc_clap_gui_supported(clap)
        }

        /// Puts its window into `view` and shows it; its size in points.
        package func openGUI(in view: NSView) -> Result<CGSize, CLAPLoadError> {
            var width: UInt32 = 0, height: UInt32 = 0
            var error = [CChar](repeating: 0, count: 1024)
            let pointer = Unmanaged.passUnretained(view).toOpaque()
            guard mc_clap_gui_open(clap, pointer, &width, &height, &error, error.count) else {
                let message = String(cString: error)
                return .failure(CLAPLoadError(message: message.isEmpty ? String(localized: "The plugin's window couldn't be shown.") : message))
            }
            return .success(CGSize(width: CGFloat(width), height: CGFloat(height)))
        }

        package func closeGUI() {
            mc_clap_gui_close(clap)
        }

        package var guiCanResize: Bool {
            mc_clap_gui_can_resize(clap)
        }

        /// Asks its window for this size; the size it took, or nil.
        package func setGUISize(_ size: CGSize) -> CGSize? {
            var width = UInt32(max(1, size.width.rounded())), height = UInt32(max(1, size.height.rounded()))
            guard mc_clap_gui_set_size(clap, &width, &height) else { return nil }
            return CGSize(width: CGFloat(width), height: CGFloat(height))
        }

        /// The size it asked its window to have since the last call.
        package func takeGUIResizeRequest() -> CGSize? {
            var width: UInt32 = 0, height: UInt32 = 0
            guard mc_clap_gui_take_resize_request(clap, &width, &height) else { return nil }
            return CGSize(width: CGFloat(width), height: CGFloat(height))
        }

        /// Whether it closed its window itself since the last call.
        package func takeGUIClosed() -> Bool {
            mc_clap_gui_take_closed(clap)
        }

        /// Loads a whole saved state into the running plugin (a preset); its values are read back.
        /// False if it has no state support or refused it.
        @discardableResult
        package func loadState(_ data: Data) -> Bool {
            guard !data.isEmpty else { return false }
            return data.withUnsafeBytes { raw in
                mc_clap_load_state(clap, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
            }
        }

        /// The plugin's whole state (CLAP state extension), nil if it has none.
        package var stateData: Data? {
            var size = 0
            guard let bytes = mc_clap_save_state(clap, &size) else { return nil }
            defer { mc_clap_state_free(bytes, size) }
            return Data(bytes: bytes, count: size)
        }
    }
#endif
