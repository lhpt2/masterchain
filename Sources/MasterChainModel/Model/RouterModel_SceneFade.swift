import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Scenes recalled softly (Settings → Scenes → Crossfade): the levels move to the scene's,
/// chains and routing switch under a short dip of the outputs.
extension RouterModel {
    /// The crossfade's length in seconds (0: none).
    package var sceneCrossfadeSeconds: Double {
        Stored.double(Keys.sceneCrossfade, 0)
    }

    /// Applies a saved scene (see `applyScene`) – crossfaded, if set and audio runs.
    package func loadScene(_ url: URL, parts chosen: Set<ScenePart>? = nil, withoutRestart: Bool = false) {
        stopSceneFade()
        let seconds = sceneCrossfadeSeconds
        guard seconds > 0, audioState.isRunning, let scene = try? MasterChainScene.readable(Data(contentsOf: url)),
              scene.settingsOnly != true
        else {
            return applyScene(url, parts: chosen, withoutRestart: withoutRestart)
        }
        let parts = scene.partsToLoad(chosen: chosen, includesDisplay: viewState.sceneIncludesDisplay,
                                      includesWindows: viewState.sceneIncludesWindows,
                                      withoutRestart: withoutRestart,
                                      runningCapture: captureUID)
        let now = sceneSnapshot(name: "", deviceName: "", withWindows: false)
        let switches = scene.structure(of: parts) != now.structure(of: parts)
        let fromVolumes = pairVolumes
        let fromMixes = inputMixes
        let apply = { [weak self] in
            guard let self else { return }
            applyScene(url, parts: chosen, withoutRestart: withoutRestart)
            let toVolumes = pairVolumes
            let toMixes = inputMixes
            // After a dip the outputs come up from silence.
            let startVolumes = switches ? SceneFade.silenced(toVolumes) : fromVolumes
            runSceneFade(seconds: seconds,
                         volumes: { SceneFade.volumes(from: startVolumes, to: toVolumes, t: $0) },
                         mixes: { SceneFade.mixes(from: fromMixes, to: toMixes, t: $0) })
        }
        guard switches else { return apply() }
        // Down first: the switch happens in silence.
        let silent = SceneFade.silenced(fromVolumes)
        runSceneFade(seconds: SceneFade.dipSeconds,
                     volumes: { SceneFade.volumes(from: fromVolumes, to: silent, t: $0) },
                     mixes: nil, done: apply)
    }

    /// Steps the levels from `t` = 0 to 1 over `seconds` (eased). Stops – without `done` – when
    /// the levels are changed meanwhile by something else (a fader moved, another scene).
    private func runSceneFade(seconds: Double, volumes: @escaping (Double) -> [PairVolume],
                              mixes: ((Double) -> [InputMix])?, done: (() -> Void)? = nil)
    {
        stopSceneFade()
        let began = Date()
        var setVolumes: [PairVolume] = []
        var setMixes: [InputMix] = []
        let step = { [weak self] (t: Double) -> Bool in
            guard let self else { return false }
            // Changed by something else since the last step: that wins.
            if !setVolumes.isEmpty, pairVolumes != setVolumes || (mixes != nil && inputMixes != setMixes) {
                Log.model.note("scene crossfade stopped: levels changed meanwhile")
                return false
            }
            pairVolumes = volumes(SceneFade.eased(t))
            setVolumes = pairVolumes
            if let mixes {
                inputMixes = mixes(SceneFade.eased(t))
                setMixes = inputMixes
            }
            return true
        }
        guard step(0) else { return }
        sceneFadeTimer = Timer.scheduledTimer(withTimeInterval: 1 / SceneFade.rate, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                let t = min(Date().timeIntervalSince(began) / seconds, 1)
                guard step(t) else {
                    timer.invalidate()
                    return
                }
                if t >= 1 {
                    timer.invalidate()
                    self?.sceneFadeTimer = nil
                    done?()
                }
            }
        }
    }

    package func stopSceneFade() {
        sceneFadeTimer?.invalidate()
        sceneFadeTimer = nil
    }
}
