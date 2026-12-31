#!/usr/bin/env python3
"""Writes docs/CODE_MAP.md: every source file with what it holds (its first doc comment), by
module – the map for finding the file a change belongs in. Run it after adding or moving files:

    python3 scripts/gen_code_map.py
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# (title, folder, extensions, what it is)
MODULES = [
    ("MasterChain – the macOS app (Swift, UI)", "Sources/MasterChain", (".swift",),
     "Executable target. The SwiftUI/AppKit windows and views; `AppWindows` hands them to the model (`AppUI`)."),
    ("MasterChainModel – the program logic (Swift)", "Sources/MasterChainModel", (".swift",),
     "`RouterModel` and its state, the services (settings file, remote control, shortcuts, dialogs), the plugin hosts' nodes and presets. No window or view of the app."),
    ("MasterChainAudio – Core Audio (Swift)", "Sources/MasterChainAudio", (".swift",),
     "Devices, the router (taps, aggregate, IOProc), the effect chains' engine, hardware volume, delays. No UI."),
    ("MasterChainFoundation – what every part uses (Swift)", "Sources/MasterChainFoundation", (".swift",),
     "Settings keys and storage, the app's folders, the log, following the model, the main thread."),
    ("MasterChainCore – UI-free logic (Swift, tested)", "Sources/MasterChainCore", (".swift",),
     "No Core Audio, no AppKit: data types, file formats through Rust, rules. `swift test`."),
    ("MasterChainRust – the C module of the Rust foundation", "Sources/MasterChainRust", (".h", ".c", ".modulemap"),
     "The header Swift sees (`masterchain.h`)."),
    ("ffi – the C API (Rust → Swift)", "ffi/src", (".rs",),
     "`mc_*` functions over core, engine, clap, ysfx. Built into build/rust/libmasterchain.a."),
    ("engine – real-time processing (Rust, both systems)", "engine/src", (".rs",),
     "Routing, mixes, chains, volume, meters per block. No allocation on the audio thread."),
    ("core – shared logic and file formats (Rust)", "core/src", (".rs",),
     "CSON, scenes, chains, REAPER formats, OSC/MIDI, EQ, loudness. `cargo test`."),
    ("clap – CLAP host (Rust)", "clap/src", (".rs",), "Scanning, loading, processing, windows of CLAP effects."),
    ("ysfx – JSFX host binding (Rust + C++)", "ysfx/src", (".rs",), "ThirdParty/ysfx built and wrapped."),
    ("lv2 – LV2 host (Rust, Linux)", "lv2/src", (".rs",), "LV2 effects and their windows on Linux."),
    ("app – the Linux app (Rust)", "app/src", (".rs",),
     "A JACK service (`masterchain daemon`) and egui windows talking to it."),
    ("Tests (Swift)", "Tests", (".swift",), "MasterChainCoreTests, RustFoundationTests."),
]

DOC = re.compile(r"^\s*(///|//!)\s?(.*)$")


def summary(path):
    """The first sentence of the file's first doc comment (`///` or `//!`)."""
    lines = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                m = DOC.match(line)
                if m:
                    lines.append(m.group(2).strip())
                elif lines:
                    break
                elif line.strip() and not line.startswith(("import", "use ", "@", "#", "//", "mod ", "pub mod", "extern")):
                    # code before any doc comment: none at the top
                    if len(lines) == 0 and not line.strip().startswith(("struct", "enum", "final", "class", "extension", "pub", "fn", "@main", "private")):
                        continue
                    break
    except (OSError, UnicodeDecodeError):
        return ""
    text = " ".join(l for l in lines if l)
    text = re.split(r"(?<=[.:;])\s", text, maxsplit=1)[0] if text else ""
    return text[:180] + ("…" if len(text) > 180 else "")


def types(path):
    """The types a Swift file declares or extends (for the search column)."""
    found = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                m = re.match(r"^(?:@\w+\s+)*(?:public |package |open |private |fileprivate |final |internal )*(struct|enum|class|extension|actor)\s+([A-Za-z_][\w.]*)", line)
                if m and m.group(2) not in found:
                    found.append(m.group(2))
    except (OSError, UnicodeDecodeError):
        pass
    return found[:6]


def members(path):
    """Without a doc comment: the functions and properties it declares (what to search for)."""
    found = []
    pattern = re.compile(r"^\s{0,4}(?:@\w+\s+)*(?:(?:public|private|fileprivate|internal|static|final|override|mutating|nonisolated|pub(?:\(\w+\))?|async|unsafe|extern \"C\")\s+)*(?:func|fn|var|let)\s+([A-Za-z_]\w*)")
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                m = pattern.match(line)
                if m and m.group(1) not in found and not m.group(1).startswith("_"):
                    found.append(m.group(1))
    except (OSError, UnicodeDecodeError):
        pass
    return found


def main():
    out = ["# Code map", "",
           "Generated by `scripts/gen_code_map.py` – do not edit by hand; run it again after adding or",
           "moving files. Every source file with the first sentence of its doc comment, by module.",
           "Start with [ARCHITECTURE.md](ARCHITECTURE.md) for how the parts fit together.", ""]
    toc = []
    body = []
    for title, folder, exts, what in MODULES:
        base = os.path.join(ROOT, folder)
        if not os.path.isdir(base):
            continue
        anchor = re.sub(r"[^a-z0-9 -]", "", title.lower()).replace(" ", "-")
        toc.append(f"- [{title}](#{anchor})")
        body += [f"## {title}", "", what, ""]
        groups = {}
        for dirpath, dirnames, files in os.walk(base):
            dirnames.sort()
            for name in sorted(files):
                if name.endswith(exts):
                    rel = os.path.relpath(os.path.join(dirpath, name), ROOT)
                    groups.setdefault(os.path.relpath(dirpath, ROOT), []).append(rel)
        for group in sorted(groups):
            body += [f"**`{group}/`**", "", "| File | Holds | Types |", "|---|---|---|"]
            for rel in groups[group]:
                path = os.path.join(ROOT, rel)
                kinds = ", ".join(f"`{t}`" for t in types(path)) if rel.endswith(".swift") else ""
                text = summary(path).replace("|", "\\|")
                if not text:
                    names = members(path)
                    text = ("*(no doc comment)* " + ", ".join(f"`{n}`" for n in names[:8]) + (" …" if len(names) > 8 else "")) if names else ""
                body.append(f"| [{os.path.basename(rel)}](../{rel}) | {text} | {kinds} |")
            body.append("")
    out += toc + [""] + body
    target = os.path.join(ROOT, "docs", "CODE_MAP.md")
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "w", encoding="utf-8") as f:
        f.write("\n".join(out).rstrip() + "\n")
    print(f"wrote {os.path.relpath(target, ROOT)}")


if __name__ == "__main__":
    sys.exit(main())
