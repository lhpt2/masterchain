import AppKit
import Carbon.HIToolbox
import MasterChainFoundation
import SwiftUI

/// A keyboard shortcut that works in every application (Carbon's hot keys: no accessibility
/// permission needed). Calls `action` on the main thread while it is registered.
@MainActor
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var next: UInt32 = 1
    private static var actions: [UInt32: () -> Void] = [:]
    private let id: UInt32

    /// `keyCode`: a virtual key code (e.g. `kVK_Space`); `modifiers`: Carbon modifiers
    /// (`controlKey | optionKey` …).
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        id = Self.next
        Self.next += 1
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let id = hotKey.id
            onMainSoon { GlobalHotKey.actions[id]?() }
            return noErr
        }, 1, &type, nil, &handler)
        guard status == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D43_484B), id: id) // "MCHK"
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr else {
            if let handler {
                RemoveEventHandler(handler)
            }
            return nil
        }
        Self.actions[id] = action
    }

    func unregister() {
        Self.actions[id] = nil
        if let ref {
            UnregisterEventHotKey(ref)
        }
        if let handler {
            RemoveEventHandler(handler)
        }
        ref = nil
        handler = nil
    }
}

/// A key with modifiers, as recorded in Settings (kept as its key code, modifiers and the text
/// shown for it).
struct KeyShortcut: Codable, Equatable {
    var keyCode: Int
    /// `NSEvent.ModifierFlags` raw value (command, shift, option, control only).
    var modifiers: UInt
    /// The key as shown ("M", "Space", "F5" …).
    var key: String

    static let overviewDefault = KeyShortcut(keyCode: kVK_ANSI_M, modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue, key: "M")

    var flags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers)
    }

    var carbonModifiers: Int {
        var result = 0
        if flags.contains(.command) {
            result |= cmdKey
        }
        if flags.contains(.shift) {
            result |= shiftKey
        }
        if flags.contains(.option) {
            result |= optionKey
        }
        if flags.contains(.control) {
            result |= controlKey
        }
        return result
    }

    /// As macOS shows it: ⌃⌥⇧⌘ then the key.
    var display: String {
        var text = ""
        if flags.contains(.control) {
            text += "⌃"
        }
        if flags.contains(.option) {
            text += "⌥"
        }
        if flags.contains(.shift) {
            text += "⇧"
        }
        if flags.contains(.command) {
            text += "⌘"
        }
        return text + key
    }

    /// From a key press: nil without ⌘, ⌥ or ⌃ (a shortcut for every application needs one).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        self.init(keyCode: Int(event.keyCode), modifiers: flags.rawValue, key: Self.name(of: event))
    }

    init(keyCode: Int, modifiers: UInt, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    private static func name(of event: NSEvent) -> String {
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let name = named[Int(event.keyCode)] {
            return name
        }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }

    static func load(key: String) -> KeyShortcut? {
        Stored.defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) }
    }

    func save(key: String) {
        if let data = try? JSONEncoder().encode(self) {
            Stored.defaults.set(data, forKey: key)
        }
    }
}

/// Shows a shortcut; a click records the next key press with ⌘, ⌥ or ⌃ (Esc: keep the old one).
struct ShortcutRecorder: View {
    @Binding var shortcut: KeyShortcut
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? String(localized: "Press keys…") : shortcut.display)
                .frame(minWidth: 70)
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                if event.keyCode == UInt16(kVK_Escape) {
                    stop()
                } else if let recorded = KeyShortcut(event: event) {
                    shortcut = recorded
                    stop()
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
