//! Finding JSFX plugins in folders, the way REAPER lists its Effects folder – and what can be
//! told about one without compiling it (name, tags, sliders, graphics, MIDI only, instrument).
//! Used by the macOS app (through the C interface) and the Linux app.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

/// A JSFX plugin found in one of the search folders.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    pub path: String,
    /// From the plugin's `desc:` line.
    pub name: String,
    /// Folder relative to the search folder it was found in ("" = top level), e.g. "Saike".
    pub folder: String,
    /// From the plugin's `tags:` line.
    pub tags: Vec<String>,
    /// Sliders that can be shown (not hidden with "-", not file sliders).
    pub visible_sliders: usize,
    /// Has its own graphics (`@gfx`).
    pub has_graphics: bool,
    /// Processes MIDI only and never touches audio.
    pub midi_only: bool,
    /// Makes sound without processing incoming audio (synth, sampler, generator).
    pub instrument: bool,
}

/// What can be told about a JSFX file without compiling it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileInfo {
    pub name: String,
    pub tags: Vec<String>,
    pub visible_sliders: usize,
    pub has_graphics: bool,
    pub midi_only: bool,
    pub instrument: bool,
}

/// Files with these extensions are never plugins (includes, images, data, docs, …).
pub const IGNORED_EXTENSIONS: &[&str] = &[
    "jsfx-inc", "txt", "md", "rtf", "pdf", "html", "htm", "png", "jpg", "jpeg", "gif", "bmp", "svg", "ini", "rpl",
    "rpp", "wav", "flac", "mp3", "ogg", "aif", "aiff", "zip", "gz", "dll", "dylib", "so", "json", "xml", "lua", "py",
    "eel", "c", "h", "cpp", "license", "ds_store",
];

/// Only the start of a file is checked for binary content.
const HEADER_BYTES: usize = 8192;
/// Files larger than this are not JSFX source files.
const MAX_FILE_SIZE: u64 = 2_000_000;

fn has_prefix_ignoring_case(line: &str, prefix: &str) -> bool {
    line.len() >= prefix.len() && line.as_bytes()[..prefix.len()].eq_ignore_ascii_case(prefix.as_bytes())
}

/// Name and tags from a JSFX header, or `None` if the text has no `desc:` line (before the
/// first code section).
pub fn parse_header(text: &str) -> Option<(String, Vec<String>)> {
    let mut name: Option<String> = None;
    let mut tags = Vec::new();
    for line in text.lines().map(str::trim) {
        // Header lines come before the first code section (@init, @slider, …).
        if line.starts_with('@') {
            break;
        }
        if name.is_none() && has_prefix_ignoring_case(line, "desc:") {
            let value = line[5..].trim();
            if !value.is_empty() {
                name = Some(value.to_string());
            }
        } else if has_prefix_ignoring_case(line, "tags:") {
            tags = line[5..].split([' ', ',', '\t']).filter(|t| !t.is_empty()).map(String::from).collect();
        }
    }
    name.map(|name| (name, tags))
}

/// Header information plus a quick look at the code: graphics, sliders, MIDI. `None` if the
/// text is no JSFX plugin.
pub fn analyze(text: &str) -> Option<FileInfo> {
    let (name, tags) = parse_header(text)?;
    let mut visible_sliders = 0;
    let mut has_graphics = false;
    let mut in_header = true;
    let mut touches_audio = false;
    let mut reads_audio = false;
    let mut uses_midi = false;
    let mut no_audio_inputs = false;
    for line in text.lines().map(str::trim) {
        if line.starts_with('@') {
            in_header = false;
            if has_prefix_ignoring_case(line, "@gfx") {
                has_graphics = true;
            }
            continue;
        }
        if in_header {
            if is_visible_slider_declaration(line) {
                visible_sliders += 1;
            }
            // "in_pin:none" declares that the plugin has no audio inputs.
            if line.to_lowercase().replace(' ', "") == "in_pin:none" {
                no_audio_inputs = true;
            }
            continue;
        }
        // Line comments ("//") don't count; a single "/" is division.
        let code = line.find("//").map_or(line, |i| &line[..i]).to_lowercase();
        if !touches_audio && contains_audio_access(&code) {
            touches_audio = true;
        }
        if !reads_audio && contains_audio_read(&code) {
            reads_audio = true;
        }
        if !uses_midi && (code.contains("midirecv") || code.contains("midisend") || code.contains("midisyx")) {
            uses_midi = true;
        }
    }
    let midi_only = uses_midi && !touches_audio;
    const INSTRUMENT_TAGS: &[&str] = &["synth", "synthesis", "synthesizer", "instrument", "generator", "sampler"];
    let tagged_instrument = tags.iter().any(|t| INSTRUMENT_TAGS.contains(&t.to_lowercase().as_str()));
    // Writes audio but never reads the input (e.g. "spl0 = osc"), or has no inputs at all.
    let instrument = !midi_only && (tagged_instrument || no_audio_inputs || (touches_audio && !reads_audio));
    Some(FileInfo { name, tags, visible_sliders, has_graphics, midi_only, instrument })
}

fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '.'
}

/// Whether code reads or writes audio samples (`spl0`, `spl12`, `spl(i)`).
pub fn contains_audio_access(code: &str) -> bool {
    let chars: Vec<char> = code.chars().collect();
    (0..chars.len().saturating_sub(2)).any(|i| {
        chars[i..i + 3] == ['s', 'p', 'l']
            && (i == 0 || !is_word_char(chars[i - 1]))
            && chars.get(i + 3).is_some_and(|&c| c.is_ascii_digit() || c == '(')
    })
}

/// Whether code *reads* an audio sample: `spl0` used in an expression or with a compound
/// assignment (`spl0 *= g`), not just assigned (`spl0 = osc`).
pub fn contains_audio_read(code: &str) -> bool {
    let chars: Vec<char> = code.chars().collect();
    let mut i = 0;
    while i + 3 <= chars.len() {
        let at = i;
        i += 1;
        if chars[at..at + 3] != ['s', 'p', 'l'] || (at > 0 && is_word_char(chars[at - 1])) {
            continue;
        }
        let mut end = at + 3;
        if chars.get(end).is_some_and(|c| c.is_ascii_digit()) {
            while chars.get(end).is_some_and(|c| c.is_ascii_digit()) {
                end += 1;
            }
        } else if chars.get(end) == Some(&'(') {
            let mut depth = 0;
            while end < chars.len() {
                if chars[end] == '(' {
                    depth += 1;
                }
                if chars[end] == ')' {
                    depth -= 1;
                    if depth == 0 {
                        end += 1;
                        break;
                    }
                }
                end += 1;
            }
        } else {
            continue; // e.g. "splitter"
        }
        let mut j = end;
        while chars.get(j).is_some_and(|&c| c == ' ' || c == '\t') {
            j += 1;
        }
        // A plain assignment ("=" but not "==") only writes; anything else reads.
        let plain_assignment = chars.get(j) == Some(&'=') && chars.get(j + 1) != Some(&'=');
        if !plain_assignment {
            return true;
        }
    }
    false
}

/// `sliderN:…` with a name not starting with "-" and not a file slider (`sliderN:/path:…`).
pub fn is_visible_slider_declaration(line: &str) -> bool {
    if !has_prefix_ignoring_case(line, "slider") {
        return false;
    }
    let Some(colon) = line.find(':') else { return false };
    let number = &line[6..colon.max(6)];
    if number.is_empty() || !number.chars().all(|c| c.is_ascii_digit()) {
        return false;
    }
    let rest = line[colon + 1..].trim();
    // Range syntax: "default<min,max,step>Name" (optionally "var=default<…>Name").
    if let Some(close) = rest.rfind('>') {
        if rest.contains('<') {
            return !rest[close + 1..].trim().starts_with('-');
        }
    }
    // Without a range it is a file slider ("/path:default:Name").
    false
}

/// The file's text if it can be a JSFX source (not empty, no NUL bytes at its start).
fn read_text(path: &Path) -> Option<String> {
    let data = std::fs::read(path).ok()?;
    if data.is_empty() || data[..data.len().min(HEADER_BYTES)].contains(&0) {
        return None;
    }
    Some(String::from_utf8_lossy(&data).into_owned())
}

/// A search folder's name next to a plugin another folder has too: "REAPER" for REAPER's
/// Effects folder, else the folder's own name.
fn folder_title(root: &Path) -> String {
    let name = root.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let parent = root.parent().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    if name == "Effects" && parent == "REAPER" {
        "REAPER".into()
    } else {
        name
    }
}

/// Scans the folders recursively (hidden files and folders skipped; at most `max_files` files
/// looked at). Missing folders are skipped; each file is listed once. The same plugin (same
/// path under its search folder) in several folders: once if the files are the same (the first
/// folder's), else each, with its search folder's name after the name from the second on.
/// Sorted by folder, then name (ignoring case).
pub fn scan(folders: &[PathBuf], max_files: usize) -> Vec<Entry> {
    let mut seen = HashSet::new();
    // relative path → the contents listed under it
    let mut relative: std::collections::HashMap<String, Vec<Vec<u8>>> = std::collections::HashMap::new();
    let mut result = Vec::new();
    let mut visited = 0;
    for folder in folders {
        let Ok(root) = std::fs::canonicalize(folder) else { continue };
        let mut stack = vec![root.clone()];
        'walk: while let Some(dir) = stack.pop() {
            let Ok(read) = std::fs::read_dir(&dir) else { continue };
            let mut paths: Vec<PathBuf> = read.flatten().map(|e| e.path()).collect();
            paths.sort();
            for path in paths {
                let hidden = path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'));
                if hidden {
                    continue;
                }
                let Ok(meta) = std::fs::metadata(&path) else { continue };
                if meta.is_dir() {
                    stack.push(path);
                    continue;
                }
                visited += 1;
                if visited > max_files {
                    break 'walk;
                }
                let extension = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
                if !meta.is_file() || meta.len() > MAX_FILE_SIZE || IGNORED_EXTENSIONS.contains(&extension.as_str()) {
                    continue;
                }
                let resolved = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
                let text_path = resolved.to_string_lossy().into_owned();
                if seen.contains(&text_path) {
                    continue;
                }
                let Some(text) = read_text(&resolved) else { continue };
                let Some(mut info) = analyze(&text) else { continue };
                seen.insert(text_path.clone());
                let key = path.strip_prefix(&root).map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| text_path.clone());
                let listed = relative.entry(key).or_default();
                if listed.iter().any(|c| c == text.as_bytes()) {
                    continue;
                }
                if !listed.is_empty() {
                    info.name = format!("{} — {}", info.name, folder_title(&root));
                }
                listed.push(text.into_bytes());
                let folder = resolved
                    .parent()
                    .and_then(|p| p.strip_prefix(&root).ok())
                    .map(|p| p.to_string_lossy().trim_matches('/').to_string())
                    .unwrap_or_default();
                result.push(Entry {
                    path: text_path,
                    name: info.name,
                    folder,
                    tags: info.tags,
                    visible_sliders: info.visible_sliders,
                    has_graphics: info.has_graphics,
                    midi_only: info.midi_only,
                    instrument: info.instrument,
                });
            }
        }
    }
    result.sort_by_key(|e| (e.folder.to_lowercase(), e.name.to_lowercase()));
    result
}

/// The entries as text for the C interface: one line each, its fields separated by tabs – path,
/// name, folder, tags (separated by spaces), visible sliders, then 0/1 for graphics, MIDI only,
/// instrument.
pub fn encode(entries: &[Entry]) -> String {
    let clean = |s: &str| s.replace(['\t', '\n', '\r'], " ");
    entries
        .iter()
        .map(|e| {
            format!(
                "{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}",
                clean(&e.path),
                clean(&e.name),
                clean(&e.folder),
                e.tags.iter().map(|t| clean(t)).collect::<Vec<_>>().join(" "),
                e.visible_sliders,
                e.has_graphics as u8,
                e.midi_only as u8,
                e.instrument as u8
            )
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_the_header() {
        let text = "// (C) someone\ndesc: Simple Gain\ntags: utility gain\nslider1:0<-24,24,0.1>Gain (dB)\n@init\ndesc:not a header";
        assert_eq!(parse_header(text), Some(("Simple Gain".into(), vec!["utility".into(), "gain".into()])));
        assert_eq!(parse_header("// just a library\nfunction f() ( 1; );"), None);
        assert_eq!(parse_header("desc:\n@init"), None);
        assert_eq!(parse_header("@init\ndesc:Late"), None);
    }

    #[test]
    fn analyzes_sliders_and_audio() {
        let info = analyze(
            "desc:Gain\nslider1:0<-24,24,0.1>Gain (dB)\nslider2:0<0,1,1>-Hidden\nslider3:/presets:none:File\nslider4:mode=0<0,2,1{A,B,C}>Mode\n@sample\nx = a/b; spl0 *= x; // spl comment",
        )
        .unwrap();
        assert_eq!(info.visible_sliders, 2);
        assert!(!info.has_graphics);
        assert!(!info.midi_only);
    }

    #[test]
    fn graphics_midi_and_instruments() {
        let scope = analyze("desc:Scope\n@gfx 400 300\ngfx_line(0,0,1,1);\n@sample\nspl0;").unwrap();
        assert!(scope.has_graphics);
        assert_eq!(scope.visible_sliders, 0);
        let midi = analyze("desc:MIDI Transpose\nslider1:0<-12,12,1>Semitones\n@block\nwhile (midirecv(offs, m1, m2, m3)) ( midisend(offs, m1, m2 + slider1, m3); );").unwrap();
        assert!(midi.midi_only);
        let synth = analyze("desc:Synth\n@block\nmidirecv(a,b,c,d);\n@sample\nspl0 = osc;").unwrap();
        assert!(!synth.midi_only);
        let tiny = analyze("desc:Tiny Synth\n@block\nwhile (midirecv(o, m1, m2, m3)) ( note = m2; );\n@sample\nosc += 0.01;\nspl0 = spl1 = sin(osc) * 0.3;").unwrap();
        assert!(tiny.instrument && !tiny.midi_only);
        assert!(analyze("desc:Noise\nin_pin:none\nout_pin:L\n@sample\nspl0 *= 0.5;").unwrap().instrument);
        assert!(analyze("desc:Gen\ntags:generator\n@sample\nspl0 += 0.1;").unwrap().instrument);
        let gain = analyze("desc:Gain\ntags:utility\n@sample\nspl0 *= 2; spl1 *= 2;").unwrap();
        assert!(!gain.instrument && !gain.midi_only);
    }

    #[test]
    fn detects_audio_access_and_reads() {
        assert!(contains_audio_access("spl0 = 1"));
        assert!(contains_audio_access("x = spl(ch)"));
        assert!(contains_audio_access("a+spl12"));
        assert!(!contains_audio_access("splitter = 1"));
        assert!(!contains_audio_access("myspl0 = 1"));
        assert!(!contains_audio_access("obj.spl0 = 1"));
        assert!(contains_audio_read("spl0 *= g"));
        assert!(contains_audio_read("x = spl0 + spl1"));
        assert!(contains_audio_read("y = spl(ch)"));
        assert!(contains_audio_read("spl0 == 0 ? x = 1"));
        assert!(!contains_audio_read("spl0 = osc"));
        assert!(!contains_audio_read("spl0 = spl1 = osc * 0.5"));
        assert!(!contains_audio_read("spl(i) = 0"));
        assert!(!contains_audio_read("splitter = 1"));
    }

    #[test]
    fn same_plugin_in_several_folders() {
        let base = std::env::temp_dir().join(format!("mc-jsfx-dup-{}", std::process::id()));
        let (a, b, c) = (base.join("REAPER/Effects"), base.join("Mine"), base.join("Other"));
        for dir in [&a, &b, &c] {
            std::fs::create_dir_all(dir.join("x")).unwrap();
        }
        let plugin = "desc:Comp\nslider1:0<0,1>A\n@sample\nspl0=spl0;\n";
        std::fs::write(a.join("x/comp"), plugin).unwrap();
        std::fs::write(b.join("x/comp"), plugin).unwrap(); // the same: once
        std::fs::write(c.join("x/comp"), plugin.replace("spl0;", "spl0*2;")).unwrap(); // different
        let entries = scan(&[a, b, c], 1000);
        let names: Vec<&str> = entries.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, ["Comp", "Comp — Other"]);
        assert!(entries[0].path.contains("REAPER/Effects"));
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn scans_folders() {
        let root = std::env::temp_dir().join(format!("jsfx-scan-{}", std::process::id()));
        let sub = root.join("Utility");
        std::fs::create_dir_all(&sub).unwrap();
        std::fs::write(sub.join("gain"), "desc:Gain\n@sample\nspl0*=2;").unwrap();
        std::fs::write(root.join("Comp.jsfx"), "desc:Compressor\ntags:dynamics\n@init").unwrap();
        std::fs::write(root.join("lib.jsfx-inc"), "desc:Should be skipped\n@init").unwrap();
        std::fs::write(root.join("readme"), "Just some text").unwrap();
        std::fs::write(root.join(".hidden"), "desc:Hidden\n@init").unwrap();
        std::fs::write(root.join("binary"), [0u8, 1, 2, 0x64, 0x65]).unwrap();
        // The same folder twice: no duplicates; missing folders are skipped.
        let entries = scan(&[root.clone(), root.clone(), root.join("missing")], 20_000);
        std::fs::remove_dir_all(&root).ok();
        assert_eq!(entries.iter().map(|e| e.name.as_str()).collect::<Vec<_>>(), ["Compressor", "Gain"]);
        assert_eq!(entries.iter().map(|e| e.folder.as_str()).collect::<Vec<_>>(), ["", "Utility"]);
        assert_eq!(entries[0].tags, ["dynamics"]);
        let text = encode(&entries);
        assert_eq!(text.lines().count(), 2);
        assert!(text.lines().next().unwrap().ends_with("\tCompressor\t\tdynamics\t0\t0\t0\t0"));
    }
}
