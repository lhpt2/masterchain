import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainRust

/// A JSFX plugin in a pair's effect chain: the shared JSFX host (Rust, as on Linux) loads the
/// plugin and runs its audio and sliders in the engine's chain; plugin info, presets, state
/// and graphics use the same ysfx instance through ysfx's C API (main thread).
#if JSFX
package final class JSFXNode: EffectNode {
    package static let maxSliders = 256

    package let path: String
    package let sampleRate: Double
    package let info: JSFXInfo

    /// The shared host's effect; owns `fx`. Chains that run it keep it alive.
    private let jsfx: OpaquePointer
    private let fx: OpaquePointer

    /// The plugin's latency as it declares it (`pdc_delay`, in frames).
    package override func latencyFrames(sampleRate _: Double) -> Int {
        let frames = ysfx_get_pdc_delay(fx)
        return frames.isFinite && frames > 0 ? Int(frames.rounded()) : 0
    }

    /// Main thread: last values handed over, to only queue real changes.
    private var sentValues: [Int: Double] = [:]

    /// Loads and compiles a plugin. Throws with the plugin's error messages if that fails.
    package init(path: String, sampleRate: Double, blockSize: Int) throws {
        self.path = path
        self.sampleRate = sampleRate
        var error = [CChar](repeating: 0, count: 8192)
        guard let loaded = mc_jsfx_load(path, sampleRate, blockSize, &error, error.count) else {
            let message = String(cString: error)
            throw JSFXLoadError(message: message.isEmpty ? String(localized: "The file could not be loaded.") : message)
        }
        guard let handle = mc_jsfx_handle(loaded) else {
            mc_jsfx_free(loaded)
            throw JSFXLoadError(message: String(localized: "The file could not be loaded."))
        }
        jsfx = loaded
        fx = handle

        info = JSFXInfo(name: Self.string(ysfx_get_name(fx)) ?? URL(fileURLWithPath: path).lastPathComponent,
                        author: Self.string(ysfx_get_author(fx)) ?? "",
                        inputs: Int(ysfx_get_num_inputs(fx)),
                        outputs: Int(ysfx_get_num_outputs(fx)),
                        sliders: Self.readSliders(fx),
                        hasGraphics: ysfx_has_section(fx, ysfx_section_gfx.rawValue),
                        factoryBankPath: Self.string(ysfx_get_bank_path(fx)) ?? "")
        super.init()
    }

    /// The plugin's whole state (sliders and its own `@serialize` data), as ysfx saves it.
    package func savedState() -> (sliders: [Int: Double], data: Data)? {
        guard let state = ysfx_save_state(fx) else { return nil }
        defer { ysfx_state_free(state) }
        var sliders: [Int: Double] = [:]
        for i in 0 ..< Int(state.pointee.slider_count) {
            let slider = state.pointee.sliders[i]
            sliders[Int(slider.index)] = slider.value
        }
        let data = state.pointee.data.map { Data(bytes: $0, count: Int(state.pointee.data_size)) } ?? Data()
        return (sliders, data)
    }

    /// Loads a whole state (its `@serialize` data – the settings of plugins like ReEQ – too).
    package func loadState(sliders: [Int: Double], data: Data) {
        let entries = sliders.sorted { $0.key < $1.key }.map { ysfx_state_slider_t(index: UInt32($0.key), value: $0.value) }
        var bytes = [UInt8](data)
        entries.withUnsafeBufferPointer { buffer in
            bytes.withUnsafeMutableBufferPointer { raw in
                var state = ysfx_state_t(sliders: UnsafeMutablePointer(mutating: buffer.baseAddress),
                                         slider_count: UInt32(buffer.count),
                                         data: raw.isEmpty ? nil : raw.baseAddress, data_size: raw.count)
                _ = ysfx_load_state(fx, &state)
            }
        }
        for (index, value) in sliders {
            sentValues[index] = value
        }
    }

    deinit {
        // Main thread; a chain that still runs the effect keeps it until it is replaced.
        mc_jsfx_free(jsfx)
    }

    package override func addToChain(_ chains: OpaquePointer, pair: Int) {
        mc_chains_add_jsfx(chains, pair, jsfx, stage)
    }

    private static func string(_ pointer: UnsafePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        let s = String(cString: pointer)
        return s.isEmpty ? nil : s
    }

    private static func readSliders(_ fx: OpaquePointer) -> [JSFXSlider] {
        (0 ..< maxSliders).compactMap { i -> JSFXSlider? in
            let index = UInt32(i)
            guard ysfx_slider_exists(fx, index) else { return nil }
            var range = ysfx_slider_range_t()
            _ = ysfx_slider_get_range(fx, index, &range)
            var choices: [String] = []
            if ysfx_slider_is_enum(fx, index) {
                let count = ysfx_slider_get_enum_names(fx, index, nil, 0)
                choices = (0 ..< count).map { string(ysfx_slider_get_enum_name(fx, index, $0)) ?? "\($0)" }
            }
            let name = string(ysfx_slider_get_name(fx, index)) ?? "Slider \(i + 1)"
            return JSFXSlider(index: i, name: name, defaultValue: range.def, min: range.min, max: range.max,
                              step: range.inc, choices: choices,
                              isVisible: ysfx_slider_is_initially_visible(fx, index) && !ysfx_slider_is_path(fx, index))
        }
    }

    #if JSFX && !MINIMAL

        // MARK: Graphics (main thread only)

        /// The renderer that gets the mouse now (and until when): the others don't run @gfx
        /// meanwhile (see `JSFXGraphicsRenderer.tick`).
        package var graphicsInputOwner: (renderer: ObjectIdentifier, until: CFTimeInterval)?
        /// `@gfx` runs now (from any renderer of this plugin). It can open a menu that waits in
        /// a nested event loop while ysfx holds the plugin's graphics lock: another renderer of
        /// the same plugin (its window and its view in the menu bar or the mixer) calling ysfx's
        /// graphics functions then would wait for that lock on the same thread – the app froze.
        package var graphicsBusy = false

        /// Size the plugin asks for in its `@gfx` line, in points (0 = no preference).
        package var preferredGraphicsSize: (width: Int, height: Int) {
            var dim: [UInt32] = [0, 0]
            _ = ysfx_get_gfx_dim(fx, &dim)
            return (Int(dim[0]), Int(dim[1]))
        }

        package var graphicsWantsRetina: Bool {
            ysfx_gfx_wants_retina(fx)
        }

        /// Frames per second the plugin asks for (REAPER's default is 30).
        package var graphicsFrameRate: Int {
            let fps = Int(ysfx_get_requested_framerate(fx))
            return fps > 0 ? min(fps, 60) : 30
        }

        /// `embedded`: shown in a small place (mixer slot); the plugin sees `gfx_ext_flags & 1`
        /// and may draw a compact view, as in REAPER's track and mixer panels.
        package func graphicsSetup(_ config: inout ysfx_gfx_config_t, embedded: Bool) {
            mc_ysfx_gfx_set_ext_flags(fx, embedded ? 1 : 0)
            ysfx_gfx_setup(fx, &config)
        }

        /// Runs `@gfx`; returns whether the frame buffer changed.
        package func graphicsRun() -> Bool {
            ysfx_gfx_run(fx)
        }

        package func graphicsUpdateMouse(mods: UInt32, x: Int32, y: Int32, buttons: UInt32, wheel: Double, hwheel: Double) {
            ysfx_gfx_update_mouse(fx, mods, x, y, buttons, wheel, hwheel)
        }

        package func graphicsAddKey(mods: UInt32, key: UInt32, press: Bool) {
            ysfx_gfx_add_key(fx, mods, key, press)
        }

        package func graphicsSetWindowState(focused: Bool, visible: Bool, mouseOver: Bool) {
            ysfx_gfx_set_window_state(fx, focused, visible, mouseOver)
        }
    #endif

    /// Main thread: the plugin's own slider values now – with those it changed itself (its
    /// graphics: ReEQ keeps its bands in hidden sliders) – noted as sent, so `setSliders` sends
    /// what differs from them. Sliders whose value set from here still waits for the next block
    /// keep that value. Nil if the plugin can't say.
    package func currentSliders() -> [Int: Double]? {
        guard let saved = savedState() else { return nil }
        var values: [Int: Double] = [:]
        for slider in info.sliders {
            if mc_jsfx_slider_pending(jsfx, UInt32(slider.index)), let sent = sentValues[slider.index] {
                values[slider.index] = sent
            } else if let value = saved.sliders[slider.index] {
                values[slider.index] = value
                sentValues[slider.index] = value
            }
        }
        return values
    }

    /// Main thread: sets slider values (index → value). Sliders not in `values` get their default.
    /// `immediately`: set them right away on this thread – only while the audio thread doesn't
    /// use the node (a new node, or audio stopped), so the plugin and its graphics show the
    /// values at once instead of at the next processed block.
    package func setSliders(_ values: [Int: Double], immediately: Bool = false) {
        var changes: [(Int, Double)] = []
        for slider in info.sliders {
            let value = slider.constrain(values[slider.index] ?? slider.defaultValue)
            if sentValues[slider.index] != value {
                sentValues[slider.index] = value
                changes.append((slider.index, value))
            }
        }
        guard !changes.isEmpty else { return }
        if immediately {
            for (index, value) in changes {
                ysfx_slider_set_value(fx, UInt32(index), value, true)
            }
            return
        }
        // The shared host applies them right before its next block.
        for (index, value) in changes {
            mc_jsfx_set_slider(jsfx, UInt32(index), value)
        }
    }
}

#else
/// Built without JSFX (`JSFX=0`): no plugin loads; the same interface for the code that asks.
package final class JSFXNode: EffectNode {
    package let path = ""
    package let sampleRate = 0.0
    package let info = JSFXInfo(name: "", author: "", inputs: 0, outputs: 0, sliders: [], hasGraphics: false, factoryBankPath: "")

    package init(path _: String, sampleRate _: Double, blockSize _: Int) throws {
        throw JSFXLoadError(message: String(localized: "This build of MasterChain has no JSFX."))
    }

    package func savedState() -> (sliders: [Int: Double], data: Data)? { nil }
    package func loadState(sliders _: [Int: Double], data _: Data) {}
    package func currentSliders() -> [Int: Double]? { nil }
    package func setSliders(_: [Int: Double], immediately _: Bool = false) {}
}
#endif
