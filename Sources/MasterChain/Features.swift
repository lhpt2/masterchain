/// What this build of MasterChain includes. The branches share the same code and differ only
/// in `Package.swift`:
/// - `jsfx-graphics` (Graphics): JSFX plugins with their own graphics (`@gfx`), built with LICE/SWELL and
///   the `JSFX_GRAPHICS` flag.
/// - `main` (Basic): JSFX plugins without graphics (ysfx built with `YSFX_NO_GFX`): they are operated
///   with their sliders.
/// - `minimal` (Minimal): only the built-in 10-band EQ, without ysfx (no `CYSFX` module).
enum Features {
    #if canImport(CYSFX)
    static let jsfx = true
    #else
    static let jsfx = false
    #endif

    #if JSFX_GRAPHICS && canImport(CYSFX)
    static let jsfxGraphics = true
    #else
    static let jsfxGraphics = false
    #endif
}
