/// What this build of MasterChain includes. The editions share the same code (on the Rust
/// foundation, like `rust-foundation`); `Package.swift` decides what is built:
/// - `au_support` (Full): JSFX with graphics, Audio Units and CLAP effects (`JSFX`,
///   `JSFX_GRAPHICS`, `AUDIO_UNITS`, `CLAP`) – the same as `rust-foundation`.
/// - `jsfx-graphics` (Graphics): JSFX with graphics, no Audio Units (the AU files aren't built).
/// - `main` (Basic): JSFX without their graphics – `JSFXGraphicsView.swift` isn't built, and
///   code marked `#if JSFX_GRAPHICS` neither.
/// - `minimal` (Minimal): only the 10-band EQ, without the Rust foundation (the Swift version).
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

    #if CLAP
    static let clap = true
    #else
    static let clap = false
    #endif

    #if JSFX_GRAPHICS && JSFX
    static let jsfxGraphics = true
    #else
    static let jsfxGraphics = false
    #endif
}
