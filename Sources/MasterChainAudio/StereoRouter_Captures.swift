import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

/// The applications and devices the input mixes capture on their own: their taps in the aggregate
/// device, kept or changed live.
extension StereoRouter {
    /// What the input mixes capture on their own (`MixSource.Kind.key`s of applications and
    /// devices). Returns whether audio must be started anew for them to be captured (it is
    /// running and they changed).
    package func setCapturedApps(_ apps: [String]) -> Bool {
        let apps = Array(apps.prefix(Self.maxApps))
        // While setting up, the setup queue owns the captures: afterwards.
        if isSettingUp {
            capturesAfterSetup = apps
            return false
        }
        // The same ones in another order (a source moved to another mix): the taps stay as
        // they are (the engine finds each by its key).
        guard Set(apps) != Set(capturedApps.filter { !$0.isEmpty }) else { return false }
        if isRunning, updateCapturesLive(apps) {
            pushMixes()
            return false
        }
        capturedApps = apps
        pushMixes()
        return isRunning
    }

    /// Changes the captures while audio runs, without setting it up anew (which browsers
    /// playing to a MasterChain device often don't survive).
    ///
    /// The aggregate's tap list changes as rarely as possible – every change reconfigures the
    /// aggregate, and what plays through it can drop out for a moment:
    /// - A capture that is no longer wanted keeps its tap, dormant (not muted, nothing taken from
    ///   the stereo mix, ignored by the engine), so it can be used again without a new tap.
    /// - A new capture of the same application or device (e.g. an application taken out of its
    ///   mixes and put into one again) takes over that tap:
    ///   only its description changes (muted or not, its processes).
    /// - Only a capture with nothing to take over gets a new tap (the tap list changes).
    /// A removed capture keeps its place, so the others keep their engine index.
    /// Returns false if Core Audio didn't take it (then audio is set up anew).
    package func updateCapturesLive(_ wanted: [String]) -> Bool {
        guard aggregateID != kAudioObjectUnknown, tapID != kAudioObjectUnknown else { return false }
        let processes = CA.audioProcesses()
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        var keys = capturedApps
        var taps = appTaps
        var targets = dormantTargets
        // No longer wanted: dormant (their tap stays).
        var newlyDormant: Set<Int> = []
        for (index, key) in keys.enumerated() where !key.isEmpty && !wanted.contains(key) {
            keys[index] = ""
            if taps[index].id != kAudioObjectUnknown {
                targets[index] = Self.target(key)
                newlyDormant.insert(index)
            }
        }
        var retargeted: [Int] = []
        var added: [AudioObjectID] = []
        var removed: [AudioObjectID] = []
        for key in wanted where !keys.contains(key) {
            // A dormant tap of the same application or device: taken over.
            if let index = targets.first(where: { $0.value == Self.target(key) && keys[$0.key].isEmpty })?.key {
                keys[index] = key
                targets[index] = nil
                retargeted.append(index)
                continue
            }
            // An application that plays now: a spare tap takes it (the tap list stays).
            if let bundleID = Self.captureApp(key), !CA.processObjects(ofApp: bundleID, in: processes).isEmpty,
               let index = targets.first(where: { $0.value == Self.spareTarget && keys[$0.key].isEmpty })?.key
            {
                keys[index] = key
                targets[index] = nil
                retargeted.append(index)
                continue
            }
            let tap = makeTap(for: key, processes: processes, own: own)
            if tap.id != kAudioObjectUnknown {
                added.append(tap.id)
            }
            // A free place (no tap), else a new one at the end, else one of a dormant tap
            // (that tap goes).
            if let free = keys.indices.first(where: { keys[$0].isEmpty && taps[$0].id == kAudioObjectUnknown }) {
                keys[free] = key
                taps[free] = tap
            } else if keys.count < Self.maxApps {
                keys.append(key)
                taps.append(tap)
            } else if let dormant = keys.indices.first(where: { keys[$0].isEmpty }) {
                removed.append(taps[dormant].id)
                targets[dormant] = nil
                keys[dormant] = key
                taps[dormant] = tap
            } else {
                if tap.id != kAudioObjectUnknown {
                    AudioHardwareDestroyProcessTap(tap.id)
                }
                added.removeAll { $0 == tap.id }
                break
            }
        }
        // Taps taken over or gone dormant: their description follows (muted or not, processes).
        for index in keys.indices where taps[index].id != kAudioObjectUnknown
            && (retargeted.contains(index) || (newlyDormant.contains(index) && targets[index] != nil))
        {
            let key = keys[index].isEmpty ? (targets[index] ?? "") : keys[index]
            // Checked: a dormant tap that still muted its application would leave it silent
            // (in no mix, and taken from the stereo mix's sound). If Core Audio didn't take the
            // change as asked, audio is set up anew (without dormant taps).
            guard let description = description(for: key, tap: taps[index], dormant: keys[index].isEmpty, processes: processes, own: own),
                  Self.update(tap: taps[index].id, description.description),
                  CA.tapDescription(taps[index].id)?.muteBehavior == description.description.muteBehavior
            else {
                Log.audio.note("the tap of %@ could not be taken over or set dormant", key)
                for id in added {
                    AudioHardwareDestroyProcessTap(id)
                }
                return false
            }
            taps[index].processes = description.processes
            taps[index].channels = CA.tapChannelCount(taps[index].id) ?? taps[index].channels
        }
        if !added.isEmpty || !removed.isEmpty {
            guard setTapList(taps) else {
                for id in added {
                    AudioHardwareDestroyProcessTap(id)
                }
                Log.audio.note("the aggregate didn't take the new tap list; audio is set up anew")
                return false
            }
        }
        capturedApps = keys
        appTaps = taps
        dormantTargets = targets
        layoutTaps()
        for id in removed {
            AudioHardwareDestroyProcessTap(id)
        }
        let excluded = excludedProcesses(mutedCaptureProcesses)
        if excluded != mainTapExcluded, Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
            mainTapExcluded = excluded
        }
        Log.audio.note("captures changed live (%ld new taps, %ld taken over, %ld dormant, %ld removed; tap list %@)",
                       added.count, retargeted.count, targets.count, removed.count,
                       added.isEmpty && removed.isEmpty ? "unchanged" : "changed")
        if !added.isEmpty || !removed.isEmpty {
            relayoutTapsSoon()
        }
        return true
    }

    /// What a capture taps: the application or device.
    package static func target(_ key: String) -> String {
        if let bundleID = captureApp(key) {
            return "app:" + bundleID
        }
        return key
    }

    /// The description of a capture's tap (kept: its UUID): muted elsewhere when captured, not
    /// muted when dormant. Nil if there is nothing to tap now.
    package func description(for key: String, tap: (id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int),
                     dormant: Bool, processes: [(object: AudioObjectID, bundleID: String)],
                     own: [AudioObjectID]) -> (description: CATapDescription, processes: [AudioObjectID])?
    {
        // A spare tap: our own process, not muted (the engine ignores it; it takes nothing from
        // the stereo mix).
        if key == Self.spareTarget {
            guard !own.isEmpty else { return nil }
            return (Self.appTapDescription(own, uuid: tap.uuid, bundleID: "spare", deviceUID: appTapDeviceUID, listening: true), [])
        }
        if let deviceUID = Self.captureDevice(key) {
            let description = CATapDescription(excludingProcesses: own, deviceUID: deviceUID, stream: 0)
            description.uuid = tap.uuid
            description.name = "MasterChain Tap (\(deviceUID))"
            description.isPrivate = true
            // Dormant: what plays to the device plays on as without MasterChain.
            description.muteBehavior = dormant ? .unmuted : .mutedWhenTapped
            return (description, [])
        }
        guard let bundleID = Self.captureApp(key) else { return nil }
        let objects = CA.processObjects(ofApp: bundleID, in: processes)
        // An application that doesn't play now: its processes as they were.
        let tapped = objects.isEmpty ? tap.processes : objects
        guard !tapped.isEmpty else { return nil }
        return (Self.appTapDescription(tapped, uuid: tap.uuid, bundleID: bundleID, deviceUID: appTapDevice(for: tapped),
                                       listening: dormant), tapped)
    }

    /// Sets the aggregate's tap list live: the stereo mix tap first, then the captures' (in
    /// their order).
    package func setTapList(_ taps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)]) -> Bool {
        let uids = ([tapUUID] + taps.filter { $0.id != kAudioObjectUnknown && $0.channels > 0 }.map(\.uuid)).map(\.uuidString)
        var list = uids as CFArray
        var address = CA.address(kAudioAggregateDevicePropertyTapList)
        let status = withUnsafeMutablePointer(to: &list) {
            AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0)
        }
        Log.audio.note("tap list set live (%ld taps): %d", uids.count, status)
        return status == noErr
    }
}

extension StereoRouter {
    /// Own streams: the system output changed (unplugged, or chosen anew) – the taps follow it
    /// live; the engine runs on the taps' clock and the interfaces on their streams, so nothing
    /// needs to be set up anew (a tap's channel count may change: `adoptTapWidths`). False:
    /// Core Audio didn't take it – then audio is set up anew.
    package func followSystemOutput(_ uid: String?) -> Bool {
        guard isRunning, !isSettingUp, output.ownStreams, !capturesAll, let uid, uid != tappedDeviceUID,
              tapID != kAudioObjectUnknown else { return false }
        let before = tappedDeviceUID
        tappedDeviceUID = uid
        let processes = CA.audioProcesses()
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        var followed = Self.update(tap: tapID, mainTapDescription(excluding: mainTapExcluded))
        // The captured applications' taps (a device's own stays on its device). Each change
        // makes Core Audio set the aggregate up anew (a dropout each): dormant and spare taps
        // stay – they get the new device when they are taken over (`updateCapturesLive`).
        for (index, tap) in appTaps.enumerated() where followed && tap.id != kAudioObjectUnknown && index < capturedApps.count {
            let key = capturedApps[index]
            guard !key.isEmpty, Self.captureDevice(key) == nil,
                  let description = description(for: key, tap: tap, dormant: false, processes: processes, own: own) else { continue }
            followed = Self.update(tap: tap.id, description.description)
        }
        guard followed else {
            tappedDeviceUID = before
            return false
        }
        capturedUID = uid
        adoptTapWidths()
        Log.audio.note("own streams: the taps follow the system output live")
        return true
    }

    /// Own streams: the taps' channel counts as they are now (their device changed), the
    /// engine's layout of the aggregate's inputs after them – again once the aggregate has
    /// taken the new widths.
    package func adoptTapWidths() {
        tapChannelsPtr.pointee = CA.tapChannelCount(tapID) ?? tapChannelsPtr.pointee
        for index in appTaps.indices where appTaps[index].id != kAudioObjectUnknown {
            appTaps[index].channels = CA.tapChannelCount(appTaps[index].id) ?? appTaps[index].channels
        }
        layoutTaps()
        relayoutTapsSoon()
    }
}
