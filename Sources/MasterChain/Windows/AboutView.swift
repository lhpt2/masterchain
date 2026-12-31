import AppKit
import MasterChainModel
import SwiftUI

/// "About MasterChain": version, variant, license and the licenses of bundled third-party code;
/// the changelog in a tab of its own.
@MainActor
enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: AboutView())
            // Only the smallest size from the content: by default the window takes the content's
            // ideal size, which for text is one line per paragraph – the window grew wider than
            // the screen and the changelog ran out of it instead of wrapping.
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "About MasterChain")
            window.styleMask = [.titled, .closable, .resizable]
            window.setContentSize(NSSize(width: 560, height: 600))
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
        var id: String {
            name
        }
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
        if let branch = info["MasterChainBranch"] as? String, !branch.isEmpty {
            return "\(branch) · \(commit)"
        }
        return commit
    }

    private var variant: LocalizedStringKey {
        #if MINIMAL
            return "Minimal – menu bar and 10-band EQ only"
        #else
            if Features.clap {
                return "Full – everything: plugins incl. CLAP, multichannel, separate clock interface"
            }
            return "Basic – EQ, JSFX and Audio Units; no CLAP, multichannel or separate clock interface"
        #endif
    }

    /// MasterChain's own license and those of the bundled third-party code (in the app bundle).
    private var licenses: [License] {
        var result: [License] = []
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8)
        {
            result.append(License(name: "MasterChain (GNU GPL v3)", text: text))
        }
        if let folder = Bundle.main.resourceURL?.appendingPathComponent("ThirdPartyLicenses"),
           let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let name = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-LICENSE", with: "")
                result.append(License(name: name, text: text))
            }
        }
        return result
    }

    var body: some View {
        TabView {
            about.tabItem { Text("About") }
            ChangelogView().tabItem { Text("Changelog") }
        }
        .padding(12)
        .frame(minWidth: 460, minHeight: 480)
    }

    private var about: some View {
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

            Text("Plays your Mac's sound on several outputs of an audio interface at the same time – in mixes, with an effect chain and volume per output pair.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Label(variant, systemImage: "shippingbox")
                Label("Free software under the GNU General Public License v3", systemImage: "doc.text")
                Link(destination: URL(string: "https://github.com/lhpt2/masterchain")!) {
                    Label("github.com/lhpt2/masterchain", systemImage: "link")
                }
                // as in .github/FUNDING.yml
                Link(destination: URL(string: "https://ko-fi.com/lhpt")!) {
                    Label("Support MasterChain on Ko-fi", systemImage: "cup.and.saucer")
                }
            }
            .font(.callout)

            Divider()

            Text("Licenses").font(.headline)
            let licenses = licenses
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
        .padding(8)
    }
}

/// The changelog (CHANGELOG.md in the app bundle), newest version first.
struct ChangelogView: View {
    enum Line: Hashable {
        case version(String), section(String), item(String, level: Int), text(String)
    }

    private let lines: [Line] = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return ChangelogView.parse(text)
    }()

    /// Headings (`##`, `###`), list items (`- `, nested by indentation, continued on indented
    /// lines) and paragraphs; the title (`#`) is left out.
    static func parse(_ text: String) -> [Line] {
        var result: [Line] = []
        var open = false // the last item or paragraph goes on in the next line
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("# ") {
                open = false
            } else if line.hasPrefix("### ") {
                result.append(.section(String(line.dropFirst(4)))); open = false
            } else if line.hasPrefix("## ") {
                result.append(.version(String(line.dropFirst(3)))); open = false
            } else if line.hasPrefix("- ") {
                result.append(.item(String(line.dropFirst(2)), level: raw.prefix { $0 == " " }.count / 2)); open = true
            } else if open, let last = result.popLast() {
                switch last {
                case let .item(text, level): result.append(.item(text + " " + line, level: level))
                case let .text(text): result.append(.text(text + " " + line))
                default: result.append(last)
                }
            } else {
                result.append(.text(line)); open = true
            }
        }
        return result
    }

    /// The text as Markdown, long words breakable (SwiftUI breaks lines only at spaces: a long key
    /// name or path would run out of the window).
    private func markdown(_ text: String) -> AttributedString {
        let parsed = (try? AttributedString(markdown: text)) ?? AttributedString(text)
        var result = AttributedString()
        for run in parsed.runs {
            if run.link != nil {
                result += AttributedString(parsed[run.range])
            } else {
                var piece = AttributedString(Self.breakable(String(parsed[run.range].characters)))
                piece.mergeAttributes(run.attributes)
                result += piece
            }
        }
        return result
    }

    /// Words longer than `limit` get invisible break points after their separators (. / _ - : ,).
    static func breakable(_ text: String, limit: Int = 24) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            guard word.count > limit else { return String(word) }
            return word.reduce(into: "") { out, character in
                out.append(character)
                if "./_-:,)".contains(character) {
                    out.append("\u{200B}")
                }
            }
        }.joined(separator: " ")
    }

    var body: some View {
        if lines.isEmpty {
            Text("No changelog found in the app.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // The lines wrap at the window's width (given exactly: a scroll view would otherwise
            // let them be as wide as they like).
            GeometryReader { geometry in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            switch line {
                            case let .version(title):
                                if index > 0 {
                                    Divider().padding(.vertical, 6)
                                }
                                Text(markdown(title)).font(.title3.weight(.semibold))
                            case let .section(title):
                                Text(markdown(title)).font(.headline).padding(.top, 4)
                            case let .item(text, level):
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(level == 0 ? "•" : "◦").foregroundStyle(.secondary)
                                    Text(markdown(text)).fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.leading, CGFloat(level) * 16)
                            case let .text(text):
                                Text(markdown(text)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(width: max(geometry.size.width, 1), alignment: .leading)
                }
            }
        }
    }
}
