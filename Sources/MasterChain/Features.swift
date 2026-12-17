/// What this build of MasterChain includes. The editions share the same code and branch;
/// `make EDITION=…` (or the environment variable `MASTERCHAIN_EDITION`) chooses one, read by
/// `Package.swift`:
/// - `full` (default): JSFX with graphics, Audio Units and CLAP effects (`JSFX`, `JSFX_GRAPHICS`,
///   `AUDIO_UNITS`, `CLAP`).
/// - `graphics`: JSFX with graphics, no Audio Units (the AU files aren't built).
/// - `basic`: JSFX without their graphics – `JSFXGraphicsView.swift` isn't built, and code
///   marked `#if JSFX_GRAPHICS` neither.
/// - `minimal` (`MINIMAL`): only the menu bar, one fixed stereo sum of everything that plays,
///   the built-in EQ as the only effect.
/// Single parts on top (`make JSFX=0 AUDIO_UNITS=0 CLAP=0 OWN_STREAMS=0 MULTICHANNEL=0`, see
/// `Package.swift`): `OWN_STREAMS` and `MULTICHANNEL` mark their code with `#if` too.
enum Features {
    #if JSFX && !MINIMAL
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
