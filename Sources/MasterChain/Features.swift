/// What this build of MasterChain includes. The branches share the same code; `Package.swift`
/// decides what is built:
/// - `jsfx-graphics` (Graphics): everything, with the JSFX plugins' graphics (`JSFX_GRAPHICS`).
/// - `main` (Basic): JSFX plugins without graphics – `JSFXGraphicsView.swift` isn't built, and
///   code marked `#if JSFX_GRAPHICS` neither.
/// - `minimal` (Minimal): only the 10-band EQ – no ysfx, the JSFX files and the rack aren't built
///   (`#if JSFX`, `#if !MINIMAL`). ysfx comes with the Rust foundation (`MasterChainRust`).
/// - `au_support` (Full): Graphics plus Audio Units (`AUDIO_UNITS`; the AU files are left out
///   of the other versions).
enum Features {
    #if JSFX
    static let jsfx = true
    #else
    static let jsfx = false
    #endif

    #if AUDIO_UNITS
    static let audioUnits = true
    #else
    static let audioUnits = false
    #endif

    #if JSFX_GRAPHICS && JSFX
    static let jsfxGraphics = true
    #else
    static let jsfxGraphics = false
    #endif
}
