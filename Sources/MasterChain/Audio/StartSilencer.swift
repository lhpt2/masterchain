import CoreAudio
import Foundation

/// While audio is (re)started, the applications would play straight to the interface for a
/// moment – unprocessed, at whatever level. A tap that mutes every process but MasterChain's own
/// keeps them silent meanwhile (Settings → Audio → Operating safety; off: as before).
@MainActor
enum StartSilencer {
    private static var tap = AudioObjectID(kAudioObjectUnknown)

    /// Silent while starting (on by default).
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: Keys.silenceWhileStarting) as? Bool ?? true
    }

    /// Mutes all other processes until `release` (once; nothing if off).
    static func hold() {
        guard enabled, tap == kAudioObjectUnknown else { return }
        let own = CA.processObject(for: ProcessInfo.processInfo.processIdentifier).map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: own)
        description.name = "MasterChain Start Silence"
        description.isPrivate = true
        // Muted as long as the tap exists, read or not.
        description.muteBehavior = .muted
        var id = AudioObjectID(kAudioObjectUnknown)
        if AudioHardwareCreateProcessTap(description, &id) == noErr {
            tap = id
            Log.audio.note("applications muted while audio starts")
            // Never for long: a start that doesn't report back doesn't keep the Mac silent.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                MainActor.assumeIsolated {
                    if tap == id { release() }
                }
            }
        }
    }

    /// Lets them play again (MasterChain's own tap has them by now, or it gave up).
    static func release() {
        guard tap != kAudioObjectUnknown else { return }
        AudioHardwareDestroyProcessTap(tap)
        tap = AudioObjectID(kAudioObjectUnknown)
    }
}
