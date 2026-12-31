import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

extension StereoRouter {
    /// Real-time mode (Settings → Audio): the small buffer chosen there – low latency, more work
    /// per second for the Mac. Otherwise the device's own.
    /// Returns the buffer size it runs with (frames). Setup queue: doesn't touch `bufferFrames`.
    package func applyBufferSize() -> UInt32 {
        let defaults = Stored.defaults
        if defaults.bool(forKey: Keys.realtimeMode) {
            let wanted = UInt32(clamping: max(defaults.integer(forKey: Keys.realtimeBufferFrames), 0))
            let frames = wanted > 0 ? wanted : 128
            let range = CA.bufferFrameRange(aggregateID) ?? frames ... frames
            CA.setUInt32(aggregateID, kAudioDevicePropertyBufferFrameSize, min(max(frames, range.lowerBound), range.upperBound))
        }
        return CA.uint32(aggregateID, kAudioDevicePropertyBufferFrameSize)
    }

    // MARK: - Sample rate

    package func readSampleRate() {
        if let rate = CA.double(aggregateID, kAudioDevicePropertyNominalSampleRate), rate > 0 {
            sampleRate = rate
        }
    }

    package func observeSampleRate() {
        var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
        let device = aggregateID
        // The listener goes away with the aggregate device when it is destroyed in `stop()`.
        AudioObjectAddPropertyListenerBlock(device, &addr, .main) { [weak self] _, _ in
            guard let self, aggregateID == device else { return }
            readSampleRate()
            effects.setSampleRate(sampleRate)
            onSampleRateChange?(sampleRate)
        }
    }

    /// The interface plays at another sample rate: the aggregate device follows it (it usually
    /// does on its own; else it is set), then the engine and plugins (`observeSampleRate`). If
    /// the aggregate isn't at the new rate a moment later, audio is set up anew.
    package func followInterfaceRate(_ rate: Double, of uid: String, aggregate: AudioObjectID,
                             restart: @escaping (String) -> Void)
    {
        guard aggregateID == aggregate else { return }
        Log.audio.note("%@ now plays at %.0f Hz; following live", uid, rate)
        if CA.double(aggregate, kAudioDevicePropertyNominalSampleRate) != rate {
            CA.setDouble(aggregate, kAudioDevicePropertyNominalSampleRate, rate)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, isRunning, aggregateID == aggregate else { return }
            guard CA.double(aggregate, kAudioDevicePropertyNominalSampleRate) == rate else {
                Log.audio.note("the aggregate device didn't take %.0f Hz", rate)
                restart("sample rate of \(uid)")
                return
            }
            // Missed by the aggregate's own listener (it was at the rate already): now.
            if sampleRate != rate {
                readSampleRate()
                effects.setSampleRate(sampleRate)
                onSampleRateChange?(sampleRate)
            }
            // The taps' channels may have moved meanwhile.
            layoutTaps()
            verifyTapLayout()
            Log.audio.note("now at %.0f Hz (live)", rate)
        }
    }

    package func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                _ handler: @escaping () -> Void)
    {
        var address = CA.address(selector, scope: scope)
        guard object != kAudioObjectUnknown, AudioObjectHasProperty(object, &address) else { return }
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
            listeners.append((object, address, block))
        }
    }

    /// Watches what the tap and aggregate device were built for: the interfaces' sample rate
    /// and channels, and the tap's format. Also watches for overloads right after starting.
    package func observeFormatChanges(outputDeviceUID: String) {
        startedAt = Date()
        overloads.removeAll()
        let aggregate = aggregateID
        let restart: (String) -> Void = { [weak self] reason in
            guard let self, aggregateID == aggregate else { return }
            onRestartNeeded?(reason)
        }
        // (Own streams: each watches its interface itself – `InterfaceStream.watch`.)
        let interfaces = output.ownStreams ? [] : Self.subDevices(of: outputDeviceUID)?.uids ?? [outputDeviceUID]
        var watched = Set(interfaces)
        if let captured = capturedUID {
            watched.insert(captured)
        } // the tapped one
        for uid in watched {
            guard let device = CA.deviceID(forUID: uid) else { continue }
            var rate = CA.double(device, kAudioDevicePropertyNominalSampleRate)
            let isInterface = interfaces.contains(uid)
            listen(device, kAudioDevicePropertyNominalSampleRate) { [weak self] in
                let now = CA.double(device, kAudioDevicePropertyNominalSampleRate)
                guard now != rate else { return }
                rate = now
                // The interface's rate: followed live (the aggregate takes it, the engine and
                // plugins follow). Only a device that is only tapped, or a rate the aggregate
                // doesn't take, sets audio up anew.
                guard isInterface, let now, now > 0, let self else {
                    restart("sample rate of \(uid)")
                    return
                }
                // Set to set audio up anew on a rate change (the safer way): so be it.
                if Stored.defaults.object(forKey: Keys.sampleRateRestarts) as? Bool ?? true {
                    restart("sample rate of \(uid)")
                    return
                }
                followInterfaceRate(now, of: uid, aggregate: aggregate, restart: restart)
            }
            let channels = CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput)
            listen(device, kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput) {
                if CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput) != channels {
                    restart("channels of \(uid)")
                }
            }
        }
        let tap = tapID
        let tapChannels = tapChannelsPtr.pointee
        listen(tap, kAudioTapPropertyFormat) { [weak self] in
            guard let self, (CA.tapChannelCount(tap) ?? tapChannels) != tapChannels else { return }
            // Own streams: the taps follow the system output, its width with them.
            if output.ownStreams {
                adoptTapWidths()
            } else {
                restart("tap format")
            }
        }
        // Applications starting or quitting: the input mixes' taps follow, and an application
        // that starts gets its dormant tap.
        listen(CA.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
            guard let self, aggregateID == aggregate else { return }
            if !appTaps.isEmpty {
                followAppProcesses()
            }
            // A left-out application that started (or opened a helper): out of the stereo mix too.
            if !excludedApps.isEmpty {
                refreshExclusions()
            }
            scheduleDormantTapsForNewApps()
        }
        // Repeated overloads in the first minute: the device wasn't settled yet when it was set
        // up (typically at login). Later ones are left alone (a busy Mac, not a setup problem).
        listen(aggregate, kAudioDeviceProcessorOverload) { [weak self] in
            guard let self else { return }
            perfPtr[4] &+= 1 // shown as a dropout (Settings, the mixer's status line)
            guard Date().timeIntervalSince(startedAt) < 60 else { return }
            let now = Date()
            overloads = overloads.filter { now.timeIntervalSince($0) < 10 } + [now]
            if overloads.count >= 3 {
                overloads.removeAll()
                restart("overloads")
            }
        }
    }
}
