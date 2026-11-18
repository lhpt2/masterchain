import AppKit
import SwiftUI

/// "About MasterChain": version, variant, license and the licenses of bundled third-party code.
@MainActor
enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: AboutView())
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "About MasterChain")
            window.styleMask = [.titled, .closable, .resizable]
            window.setContentSize(NSSize(width: 520, height: 560))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct AboutView: View {
    private struct License: Identifiable {
        let name: String
        let text: String
        var id: String { name }
    }

    private let info = Bundle.main.infoDictionary ?? [:]
    @State private var shown: String?

    private var version: String {
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var commit: String? {
        guard let commit = info["MasterChainCommit"] as? String, !commit.isEmpty else { return nil }
        if let branch = info["MasterChainBranch"] as? String, !branch.isEmpty { return "\(branch) · \(commit)" }
        return commit
    }

    private var variant: LocalizedStringKey {
        if Features.audioUnits { return "Full – 10-band EQ, JSFX plugins with their graphics and Audio Units" }
        if Features.jsfxGraphics { return "Graphics – 10-band EQ and JSFX plugins with their graphics" }
        if Features.jsfx { return "Basic – 10-band EQ and JSFX plugins (without their graphics)" }
        return "Minimal – 10-band EQ only"
    }

    /// MasterChain's own license and those of the bundled third-party code (in the app bundle).
    private var licenses: [License] {
        var result: [License] = []
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            result.append(License(name: "MasterChain (GNU GPL v3)", text: text))
        }
        if let folder = Bundle.main.resourceURL?.appendingPathComponent("ThirdPartyLicenses"),
           let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let name = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-LICENSE", with: "")
                result.append(License(name: name, text: text))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("MasterChain").font(.title2.weight(.semibold))
                    Text("Version \(version)").foregroundStyle(.secondary)
                    if let commit {
                        Text(commit).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }

            Text("Plays your Mac's stereo mix on several outputs of an audio interface at the same time, with an effect chain and volume per output pair.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Label(variant, systemImage: "shippingbox")
                Label("Free software under the GNU General Public License v3", systemImage: "doc.text")
                Link(destination: URL(string: "https://github.com/lhpt2/masterchain")!) {
                    Label("github.com/lhpt2/masterchain", systemImage: "link")
                }
            }
            .font(.callout)

            Divider()

            Text("Licenses").font(.headline)
            let licenses = self.licenses
            if licenses.isEmpty {
                Text("No license files found in the app.").foregroundStyle(.secondary)
            } else {
                Picker("License", selection: Binding(get: { shown ?? licenses.first?.name }, set: { shown = $0 })) {
                    ForEach(licenses) { license in Text(license.name).tag(Optional(license.name)) }
                }
                .labelsHidden()
                ScrollView {
                    Text(licenses.first { $0.name == (shown ?? licenses.first?.name) }?.text ?? "")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            }
        }
        .padding(20)
        .frame(minWidth: 440, minHeight: 460)
    }
}
