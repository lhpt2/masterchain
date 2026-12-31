/// What this build of MasterChain includes. The editions share the same code and branch;
/// `make EDITION=…` (or the environment variable `MASTERCHAIN_EDITION`) chooses one, read by
/// `Package.swift`:
/// - `full` (default): everything – JSFX with graphics, Audio Units, CLAP, own streams and
///   multichannel (`JSFX`, `AUDIO_UNITS`, `CLAP`, `OWN_STREAMS`, `MULTICHANNEL`).
/// - `basic`: JSFX with graphics and Audio Units; no CLAP, no own streams (separate clock
///   interface) and no multichannel.
/// - `minimal` (`MINIMAL`): only the menu bar, one fixed stereo sum of everything that plays,
///   the built-in EQ as the only effect.
/// Single parts on top (`make JSFX=0 AUDIO_UNITS=0 CLAP=0 OWN_STREAMS=0 MULTICHANNEL=0`, see
/// `Package.swift`): `OWN_STREAMS` and `MULTICHANNEL` mark their code with `#if` too.
package enum Features {
    #if JSFX && !MINIMAL
        package static let jsfx = true
    #else
        package static let jsfx = false
    #endif

    #if AUDIO_UNITS
        package static let audioUnits = true
    #else
        package static let audioUnits = false
    #endif

    #if CLAP
        package static let clap = true
    #else
        package static let clap = false
    #endif
}
