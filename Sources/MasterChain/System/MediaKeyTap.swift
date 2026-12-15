import AppKit
import ApplicationServices
import MasterChainCore

/// Intercepts the keyboard volume keys (F10–F12 / media keys) with a CGEvent tap.
///
/// The keys arrive as `NSEvent.EventType.systemDefined` events with subtype 8
/// ("aux control buttons"). If the handler returns `true`, the event is swallowed,
/// so macOS does not change the system volume as well.
///
/// Swallowing events requires the Accessibility permission.
final class MediaKeyTap {
    /// Called on the main thread with the key, whether it is a key-down, and whether
    /// fine steps are requested (Option+Shift). Returns whether the event was handled.
    typealias Handler = @MainActor (_ key: VolumeKey, _ isDown: Bool, _ fine: Bool) -> Bool

    private let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    // NX_SYSDEFINED and the NX_KEYTYPE_* codes from IOKit's ev_keymap.h.
    private static let systemDefinedType: UInt32 = 14
    private static let auxControlButtonsSubtype: Int16 = 8
    private static let keySoundUp = 0
    private static let keySoundDown = 1
    private static let keyMute = 7

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    deinit { stop() }

    var isRunning: Bool {
        port != nil
    }

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the system prompt that leads to the Accessibility settings.
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Installs the event tap. Fails (returns `false`) without the Accessibility permission.
    @discardableResult
    func start() -> Bool {
        guard port == nil else { return true }
        let mask = CGEventMask(1) << CGEventMask(Self.systemDefinedType)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                           place: .headInsertEventTap,
                                           options: .defaultTap,
                                           eventsOfInterest: mask,
                                           callback: mediaKeyTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        return true
    }

    func stop() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let port {
            CFMachPortInvalidate(port)
        }
        port = nil
        source = nil
    }

    /// Whether a volume key came from a keyboard or mouse (the HID system, no process behind it)
    /// rather than from a process passing a device's buttons on (Bluetooth audio).
    static func isFromInputDevice(pid: Int64, state: Int64) -> Bool {
        pid == 0 && state == Int64(CGEventSourceStateID.hidSystemState.rawValue)
    }

    /// What the volume keys' events were (~/Library/Logs/MasterChain/volume-keys.log), to tell
    /// a keyboard's from a speaker's.
    static func log(_ line: String) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MasterChain", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("volume-keys.log")
        let text = "\(Date()) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables taps that are too slow or when the user interacts with secure input.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == Self.systemDefinedType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype
        else {
            return Unmanaged.passUnretained(event)
        }

        let data = nsEvent.data1
        let keyCode = (data & 0xFFFF_0000) >> 16
        let keyState = (data & 0xFF00) >> 8
        let isDown = keyState == 0xA

        let key: VolumeKey
        switch keyCode {
        case Self.keySoundUp: key = .up
        case Self.keySoundDown: key = .down
        case Self.keyMute: key = .mute
        default: return Unmanaged.passUnretained(event)
        }

        // Only keys of keyboards (and mice): not the volume buttons of a speaker or headphones,
        // which macOS passes on as the same keys – those set the speaker's own level, which
        // the faders on it follow (see `watchHardwareVolumes`).
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        let sourceState = event.getIntegerValueField(.eventSourceStateID)
        if isDown {
            Self.log("key \(key) pid=\(sourcePID) state=\(sourceState) keyboardType=\(event.getIntegerValueField(.keyboardEventKeyboardType))")
        }
        guard Self.isFromInputDevice(pid: sourcePID, state: sourceState) else {
            return Unmanaged.passUnretained(event)
        }

        let fine = nsEvent.modifierFlags.contains([.option, .shift])
        let handled = MainActor.assumeIsolated { handler(key, isDown, fine) }
        return handled ? nil : Unmanaged.passUnretained(event)
    }
}

/// C callback for the event tap. The tap's run loop source is on the main run loop,
/// so this runs on the main thread.
private func mediaKeyTapCallback(proxy _: CGEventTapProxy,
                                 type: CGEventType,
                                 event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
    return tap.handle(type: type, event: event)
}
