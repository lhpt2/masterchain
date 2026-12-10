//! `masterchain://` URLs, as on the Mac (from a browser, a launcher, a hotkey tool …): turned
//! into the command line's words. Outputs are given as a pair ("3/4") or one of its channels.
//!
//!     masterchain://scene?name=Live
//!     masterchain://chain?output=3/4&name=Vocal
//!     masterchain://bypass?output=1/2[&on=1|0]        (no `on`: toggle)
//!     masterchain://effects[?output=3/4]              (the FX window; no output: 1/2)
//!     masterchain://rack[?output=3/4]
//!     masterchain://menu   masterchain://overview     (the main window)
//!     masterchain://start   masterchain://stop   masterchain://toggle   masterchain://quit

fn decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'+' => out.push(b' '),
            b'%' if i + 2 < bytes.len() => {
                match u8::from_str_radix(std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or(""), 16) {
                    Ok(b) => {
                        out.push(b);
                        i += 2;
                    }
                    Err(_) => out.push(b'%'),
                }
            }
            b => out.push(b),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The command line words for a URL; `Err` for one MasterChain doesn't know.
pub fn words(url: &str) -> Result<Vec<String>, String> {
    let rest = url.strip_prefix("masterchain://").or_else(|| url.strip_prefix("masterchain:")).ok_or_else(|| format!("Not a MasterChain URL: {url}"))?;
    let (path, query) = rest.split_once('?').unwrap_or((rest, ""));
    let action = path.trim_matches('/');
    let params: Vec<(String, String)> = query
        .split('&')
        .filter(|p| !p.is_empty())
        .map(|p| {
            let (k, v) = p.split_once('=').unwrap_or((p, ""));
            (decode(k), decode(v))
        })
        .collect();
    let get = |key: &str| params.iter().find(|(k, _)| k == key).map(|(_, v)| v.clone());
    let need = |key: &str| get(key).filter(|v| !v.is_empty()).ok_or_else(|| format!("{url}: “{key}” is missing."));
    let output = || get("output").filter(|v| !v.is_empty()).unwrap_or_else(|| "1/2".into());
    let words: Vec<String> = match action {
        "scene" => vec!["scene".into(), need("name")?],
        "chain" => vec!["chain".into(), output(), need("name")?],
        "bypass" => {
            let mut w = vec!["bypass".into(), output()];
            match get("on").as_deref() {
                Some("1" | "true" | "on") => w.push("on".into()),
                Some("0" | "false" | "off") => w.push("off".into()),
                _ => {}
            }
            w
        }
        "effects" => vec!["fx".into(), output()],
        "rack" => vec!["rack".into(), output()],
        "menu" | "overview" | "" => vec!["show".into()],
        "start" | "stop" | "toggle" | "quit" => vec![action.into()],
        _ => return Err(format!("MasterChain doesn't know {url}")),
    };
    Ok(words)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn urls() {
        assert_eq!(words("masterchain://scene?name=Live%20Set").unwrap(), ["scene", "Live Set"]);
        assert_eq!(words("masterchain://chain?output=3/4&name=Vocal+Chain").unwrap(), ["chain", "3/4", "Vocal Chain"]);
        assert_eq!(words("masterchain://bypass?output=1/2&on=0").unwrap(), ["bypass", "1/2", "off"]);
        assert_eq!(words("masterchain://bypass").unwrap(), ["bypass", "1/2"]);
        assert_eq!(words("masterchain://effects?output=5").unwrap(), ["fx", "5"]);
        assert_eq!(words("masterchain://quit").unwrap(), ["quit"]);
        assert!(words("masterchain://scene").is_err());
        assert!(words("http://x").is_err());
    }
}
