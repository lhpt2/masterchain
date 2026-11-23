import MasterChainRust
import Foundation
import MasterChainCore
import os

/// A JSFX plugin in a pair's effect chain, hosted with ysfx.
///
/// Loading and compiling happen on the main thread. Slider changes are queued and applied on
/// the audio thread right before processing, because ysfx's slider setter is not synchronized.
///
/// With the Rust foundation on, the shared JSFX host (as on Linux) loads the plugin and runs
/// its audio and sliders; plugin info, presets, state and graphics use the same ysfx instance
/// through ysfx's C API, as before.
final class JSFXNode: EffectNode {
    static let maxSliders = 256

    let path: String
    let sampleRate: Double
    let info: JSFXInfo

    private let fx: OpaquePointer
    private let log: LogCollector
    /// The shared JSFX host's effect (owns `fx`), if the Rust foundation is on.
    private let rust: OpaquePointer?

    // Owned by the audio thread.
    private let inputs: UnsafeMutablePointer<UnsafePointer<Float>?>
    private let outputs: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>

    // Shared, protected by `lock`: slider values waiting to be applied.
    private let pendingValues: UnsafeMutablePointer<Double>
    private let pendingChanged: UnsafeMutablePointer<Bool>
    private let dirty: UnsafeMutablePointer<Bool>
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Main thread: last values handed over, to only queue real changes.
    private var sentValues: [Int: Double] = [:]

    /// Loads and compiles a plugin. Throws with the plugin's error messages if that fails.
    init(path: String, sampleRate: Double, blockSize: Int) throws {
        self.path = path
        self.sampleRate = sampleRate
        let log = LogCollector()
        self.log = log

        if RustFoundation.isEnabled {
            var error = [CChar](repeating: 0, count: 8192)
            guard let loaded = mc_jsfx_load(path, sampleRate, blockSize, &error, error.count) else {
                let message = String(cString: error)
                throw JSFXLoadError(message: message.isEmpty ? String(localized: "The file could not be loaded.") : message)
            }
            guard let handle = mc_jsfx_handle(loaded) else {
                mc_jsfx_free(loaded)
                throw JSFXLoadError(message: String(localized: "The file could not be loaded."))
            }
            rust = loaded
            fx = handle
        } else {
            rust = nil
            fx = try Self.load(path: path, log: log)
            ysfx_set_sample_rate(fx, sampleRate)
            ysfx_set_block_size(fx, UInt32(blockSize))
            ysfx_init(fx)
        }

        info = JSFXInfo(name: Self.string(ysfx_get_name(fx)) ?? URL(fileURLWithPath: path).lastPathComponent,
                        author: Self.string(ysfx_get_author(fx)) ?? "",
                        inputs: Int(ysfx_get_num_inputs(fx)),
                        outputs: Int(ysfx_get_num_outputs(fx)),
                        sliders: Self.readSliders(fx),
                        hasGraphics: Features.jsfxGraphics && ysfx_has_section(fx, ysfx_section_gfx.rawValue),
                        factoryBankPath: Self.string(ysfx_get_bank_path(fx)) ?? "")

        inputs = .allocate(capacity: 2)
        inputs.initialize(repeating: nil, count: 2)
        outputs = .allocate(capacity: 2)
        outputs.initialize(repeating: nil, count: 2)
        outL = .allocate(capacity: blockSize)
        outL.initialize(repeating: 0, count: blockSize)
        outR = .allocate(capacity: blockSize)
        outR.initialize(repeating: 0, count: blockSize)
        pendingValues = .allocate(capacity: Self.maxSliders)
        pendingValues.initialize(repeating: 0, count: Self.maxSliders)
        pendingChanged = .allocate(capacity: Self.maxSliders)
        pendingChanged.initialize(repeating: false, count: Self.maxSliders)
        dirty = .allocate(capacity: 1)
        dirty.initialize(to: false)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        super.init()
    }

    deinit {
        // Runs on the main thread: the effect engine keeps nodes alive until the audio
        // thread no longer uses them.
        if let rust { mc_jsfx_free(rust) } else { ysfx_free(fx) }
        inputs.deallocate()
        outputs.deallocate()
        [outL, outR].forEach { $0.deallocate() }
        pendingValues.deallocate()
        pendingChanged.deallocate()
        dirty.deallocate()
        lock.deallocate()
    }

    /// Loads and compiles a plugin with ysfx directly (the Rust foundation off).
    private static func load(path: String, log: LogCollector) throws -> OpaquePointer {
        guard let config = ysfx_config_new() else { throw JSFXLoadError(message: "ysfx_config_new failed") }
        ysfx_set_log_reporter(config) { userData, level, message in
            guard userData != 0, let message else { return }
            let collector = Unmanaged<LogCollector>.fromOpaque(UnsafeRawPointer(bitPattern: userData)!).takeUnretainedValue()
            collector.add(level: level, message: String(cString: message))
        }
        ysfx_set_user_data(config, Int(bitPattern: Unmanaged.passUnretained(log).toOpaque()))
        // Lets `import` find shared files (e.g. *.jsfx-inc) in the plugin's folder tree.
        ysfx_guess_file_roots(config, path)
        ysfx_register_builtin_audio_formats(config)

        guard let fx = ysfx_new(config) else {
            ysfx_config_free(config)
            throw JSFXLoadError(message: "ysfx_new failed")
        }
        ysfx_config_free(config) // the effect keeps its own reference

        log.isCollecting = true
        let loaded = ysfx_load_file(fx, path, 0) && ysfx_compile(fx, 0)
        log.isCollecting = false
        guard loaded else {
            ysfx_free(fx)
            let details = log.errors.isEmpty ? String(localized: "The file could not be loaded.") : log.errors.joined(separator: "\n")
            throw JSFXLoadError(message: details)
        }
        return fx
    }

    private static func string(_ pointer: UnsafePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        let s = String(cString: pointer)
        return s.isEmpty ? nil : s
    }

    private static func readSliders(_ fx: OpaquePointer) -> [JSFXSlider] {
        (0..<maxSliders).compactMap { i -> JSFXSlider? in
            let index = UInt32(i)
            guard ysfx_slider_exists(fx, index) else { return nil }
            var range = ysfx_slider_range_t()
            _ = ysfx_slider_get_range(fx, index, &range)
            var choices: [String] = []
            if ysfx_slider_is_enum(fx, index) {
                let count = ysfx_slider_get_enum_names(fx, index, nil, 0)
                choices = (0..<count).map { string(ysfx_slider_get_enum_name(fx, index, $0)) ?? "\($0)" }
            }
            let name = string(ysfx_slider_get_name(fx, index)) ?? "Slider \(i + 1)"
            return JSFXSlider(index: i, name: name, defaultValue: range.def, min: range.min, max: range.max,
                              step: range.inc, choices: choices,
                              isVisible: ysfx_slider_is_initially_visible(fx, index) && !ysfx_slider_is_path(fx, index))
        }
    }

    #if JSFX_GRAPHICS
    // MARK: Graphics (main thread only)

    /// Size the plugin asks for in its `@gfx` line, in points (0 = no preference).
    var preferredGraphicsSize: (width: Int, height: Int) {
        var dim: [UInt32] = [0, 0]
        _ = ysfx_get_gfx_dim(fx, &dim)
        return (Int(dim[0]), Int(dim[1]))
    }

    var graphicsWantsRetina: Bool { ysfx_gfx_wants_retina(fx) }

    /// Frames per second the plugin asks for (REAPER's default is 30).
    var graphicsFrameRate: Int {
        let fps = Int(ysfx_get_requested_framerate(fx))
        return fps > 0 ? min(fps, 60) : 30
    }

    func graphicsSetup(_ config: inout ysfx_gfx_config_t) {
        ysfx_gfx_setup(fx, &config)
    }

    /// Runs `@gfx`; returns whether the frame buffer changed.
    func graphicsRun() -> Bool {
        ysfx_gfx_run(fx)
    }

    func graphicsUpdateMouse(mods: UInt32, x: Int32, y: Int32, buttons: UInt32, wheel: Double, hwheel: Double) {
        ysfx_gfx_update_mouse(fx, mods, x, y, buttons, wheel, hwheel)
    }

    func graphicsAddKey(mods: UInt32, key: UInt32, press: Bool) {
        ysfx_gfx_add_key(fx, mods, key, press)
    }

    func graphicsSetWindowState(focused: Bool, visible: Bool, mouseOver: Bool) {
        ysfx_gfx_set_window_state(fx, focused, visible, mouseOver)
    }
    #endif

    /// Main thread: sets slider values (index → value). Sliders not in `values` get their default.
    /// `immediately`: set them right away on this thread – only while the audio thread doesn't
    /// use the node (a new node, or audio stopped), so the plugin and its graphics show the
    /// values at once instead of at the next processed block.
    func setSliders(_ values: [Int: Double], immediately: Bool = false) {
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
            for (index, value) in changes { ysfx_slider_set_value(fx, UInt32(index), value, true) }
            return
        }
        if let rust {
            for (index, value) in changes { mc_jsfx_set_slider(rust, UInt32(index), value) }
            return
        }
        os_unfair_lock_lock(lock)
        for (index, value) in changes {
            pendingValues[index] = value
            pendingChanged[index] = true
        }
        dirty.pointee = true
        os_unfair_lock_unlock(lock)
    }

    override func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if let rust {
            mc_jsfx_process(rust, left, right, frames)
            return
        }
        // Apply queued slider changes, but never wait for the lock.
        if os_unfair_lock_trylock(lock) {
            if dirty.pointee {
                for i in 0..<Self.maxSliders where pendingChanged[i] {
                    ysfx_slider_set_value(fx, UInt32(i), pendingValues[i], true)
                    pendingChanged[i] = false
                }
                dirty.pointee = false
            }
            os_unfair_lock_unlock(lock)
        }

        inputs[0] = UnsafePointer(left)
        inputs[1] = UnsafePointer(right)
        outputs[0] = outL
        outputs[1] = outR
        ysfx_process_float(fx, inputs, outputs, 2, 2, UInt32(frames))
        left.update(from: outL, count: frames)
        right.update(from: outR, count: frames)
    }
}

/// Collects error messages from ysfx while a plugin is loading (ignored afterwards, so the
/// audio thread never appends to it).
private final class LogCollector {
    var isCollecting = false
    private(set) var errors: [String] = []

    func add(level: ysfx_log_level, message: String) {
        guard isCollecting, level == ysfx_log_error else { return }
        errors.append(message)
    }
}
