import AppKit
import UniformTypeIdentifiers

/// The app's modal dialogs in one place: the model asks through these and never builds panels
/// or alerts itself.
@MainActor
enum Dialogs {
    /// A file to open; nil if cancelled. `types`: file extensions (empty: any file).
    static func openFile(title: String, message: String? = nil, types: [String] = [], folder: URL? = nil) -> URL? {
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

    /// Where to save a file; nil if cancelled. `types`: file extensions (empty: any).
    static func saveFile(title: String, message: String? = nil, name: String, types: [String] = [],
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

    /// One of `buttons` (its index; the last one is taken as Cancel and gives nil).
    static func choose(_ title: String, message: String, buttons: [String]) -> Int? {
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
