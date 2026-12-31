import AppKit
import MasterChainAudio
import MasterChainCore
import UniformTypeIdentifiers

/// The app's modal dialogs in one place: the model asks through these and never builds panels
/// or alerts itself.
@MainActor
package enum Dialogs {
    /// A file to open; nil if cancelled. `types`: file extensions (empty: any file).
    package static func openFile(title: String, message: String? = nil, types: [String] = [], folder: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        if let message {
            panel.message = message
        }
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = folder
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Folders to add (several at once); empty if cancelled.
    package static func chooseFolders(title: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Where to save a file; nil if cancelled. `types`: file extensions (empty: any).
    package static func saveFile(title: String, message: String? = nil, name: String, types: [String] = [],
                         folder: URL? = nil) -> URL?
    {
        let panel = NSSavePanel()
        panel.title = title
        if let message {
            panel.message = message
        }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = folder
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// OK or Cancel.
    package static func confirm(_ question: String, message: String = "", ok: String = String(localized: "OK"),
                        cancel: String = String(localized: "Cancel")) -> Bool
    {
        choose(question, message: message, buttons: [ok, cancel]) == 0
    }

    /// Small dialog with a text field; `nil` if cancelled or empty.
    package static func askForName(title: String, message: String, defaultName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// One of `buttons` (its index; the last one is taken as Cancel and gives nil).
    package static func choose(_ title: String, message: String, buttons: [String]) -> Int? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for button in buttons {
            alert.addButton(withTitle: button)
        }
        NSApp.activate()
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return index >= 0 && index < buttons.count - 1 ? index : nil
    }
}

extension Dialogs {
    /// A scene part's name in the dialogs.
    package static func title(of part: ScenePart) -> String {
        switch part {
        case .outputs: String(localized: "Output routing and volumes")
        case .chains: String(localized: "Output effect chains (with bypass and auto gain)")
        case .mixer: String(localized: "Input mixer (mixes, the sources' chains and input gains)")
        case .capture: String(localized: "Where new applications come from")
        case .colors: String(localized: "Colors")
        case .display: String(localized: "Display settings")
        case .windows: String(localized: "Window positions (plugin and rack windows)")
        case .overview: String(localized: "Overview (columns, rows and mixer)")
        case .channelNames: String(localized: "Channel names")
        case .settings: String(localized: "All other settings (rules, audio, remote control …)")
        case .launch: String(localized: "What MasterChain starts with (the scene and chains loaded at launch)")
        }
    }

    /// Asks for a scene's parts (a checkbox each) and – with `name` – its name. Nil if cancelled
    /// or nothing chosen.
    package static func askForSceneParts(title: String, message: String, name: String?, parts: [ScenePart],
                                 selected: Set<ScenePart>, button: String,
                                 noRestart: Bool? = nil) -> (name: String?, parts: Set<ScenePart>, noRestart: Bool)?
    {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        var field: NSTextField?
        if let name {
            let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            nameField.stringValue = name
            nameField.translatesAutoresizingMaskIntoConstraints = false
            nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(nameField)
            field = nameField
        }
        let boxes = parts.map { part -> (ScenePart, NSButton) in
            let box = NSButton(checkboxWithTitle: Self.title(of: part), target: nil, action: nil)
            box.state = selected.contains(part) ? .on : .off
            stack.addArrangedSubview(box)
            return (part, box)
        }
        // Loading: leave out what would set audio up anew (a box of its own, below the parts).
        var restartBox: NSButton?
        if let noRestart {
            let box = NSButton(checkboxWithTitle: String(localized: "Only what needs no audio restart"), target: nil, action: nil)
            box.state = noRestart ? .on : .off
            box.toolTip = String(localized: "Leaves out another capture, outputs put on other interfaces and the other settings")
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            line.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(line)
            stack.addArrangedSubview(box)
            restartBox = box
        }
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: NSSize(width: max(300, stack.fittingSize.width), height: stack.fittingSize.height))
        alert.accessoryView = stack
        if let field {
            alert.window.initialFirstResponder = field
        }
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let chosen = Set(boxes.filter { $0.1.state == .on }.map(\.0))
        guard !chosen.isEmpty else { return nil }
        if let field {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, chosen, false)
        }
        return (nil, chosen, restartBox?.state == .on)
    }
}
