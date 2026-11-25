//! Rules that send applications to particular outputs: a property of the application's
//! stream (its name, binary, role, …) matched by a regular expression. The first enabled rule
//! that matches decides; applications no rule matches play in the main mix.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Properties offered in the rules window (any other can be typed).
pub const PROPERTIES: &[&str] = &["application.name", "application.process.binary", "media.name", "media.role", "node.name", "application.id"];

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Rule {
    pub enabled: bool,
    /// The stream property to look at; empty: any of them.
    pub property: String,
    /// A regular expression (case-insensitive).
    pub pattern: String,
    /// The output (pair index).
    pub output: usize,
}

impl Default for Rule {
    fn default() -> Self {
        Self { enabled: true, property: "application.name".into(), pattern: String::new(), output: 0 }
    }
}

impl Rule {
    pub fn regex(&self) -> Result<regex::Regex, String> {
        regex::RegexBuilder::new(&self.pattern).case_insensitive(true).build().map_err(|e| e.to_string())
    }

    pub fn matches(&self, properties: &BTreeMap<String, String>) -> bool {
        if !self.enabled || self.pattern.is_empty() {
            return false;
        }
        let Ok(regex) = self.regex() else { return false };
        if self.property.is_empty() {
            properties.values().any(|v| regex.is_match(v))
        } else {
            properties.get(&self.property).is_some_and(|v| regex.is_match(v))
        }
    }
}

/// The output an application goes to: the first enabled rule that matches (of the outputs
/// there are); none: the main mix.
pub fn target(rules: &[Rule], properties: &BTreeMap<String, String>, outputs: usize) -> Option<usize> {
    rules.iter().find(|r| r.output < outputs && r.matches(properties)).map(|r| r.output)
}

/// After an output was removed: rules to it are switched off, later ones move up.
pub fn output_removed(rules: &mut [Rule], pair: usize) {
    for rule in rules {
        if rule.output == pair {
            rule.enabled = false;
        } else if rule.output > pair {
            rule.output -= 1;
        }
    }
}

/// A rule for exactly this application (its name, as a literal).
pub fn rule_for(properties: &BTreeMap<String, String>, output: usize) -> Rule {
    let (property, value) = ["application.name", "application.process.binary", "media.name"]
        .iter()
        .find_map(|k| properties.get(*k).map(|v| (k.to_string(), v.clone())))
        .unwrap_or_default();
    Rule { enabled: true, property, pattern: format!("^{}$", regex::escape(&value)), output }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn props(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    #[test]
    fn first_matching_rule_decides() {
        let rules = vec![
            Rule { pattern: "spotify".into(), output: 1, ..Default::default() },
            Rule { property: "application.process.binary".into(), pattern: "^fire".into(), output: 2, ..Default::default() },
            Rule { property: String::new(), pattern: "game".into(), output: 3, ..Default::default() },
            Rule { enabled: false, pattern: ".*".into(), output: 1, ..Default::default() },
        ];
        assert_eq!(target(&rules, &props(&[("application.name", "Spotify")]), 4), Some(1)); // case-insensitive
        assert_eq!(target(&rules, &props(&[("application.name", "Firefox"), ("application.process.binary", "firefox")]), 4), Some(2));
        assert_eq!(target(&rules, &props(&[("media.name", "My Game")]), 4), Some(3)); // any property
        assert_eq!(target(&rules, &props(&[("application.name", "VLC")]), 4), None); // disabled catch-all
        assert_eq!(target(&rules, &props(&[("media.name", "My Game")]), 3), None); // output 4 not there
    }

    #[test]
    fn removing_an_output_and_making_rules() {
        let mut rules = vec![Rule { pattern: "a".into(), output: 1, ..Default::default() }, Rule { pattern: "b".into(), output: 2, ..Default::default() }];
        output_removed(&mut rules, 1);
        assert!(!rules[0].enabled);
        assert_eq!(rules[1].output, 1);
        let rule = rule_for(&props(&[("application.name", "Foo (1.0)")]), 2);
        assert_eq!(rule.pattern, "^Foo \\(1\\.0\\)$");
        assert!(rule.matches(&props(&[("application.name", "Foo (1.0)")])));
        assert!(Rule { pattern: "(".into(), ..Default::default() }.regex().is_err());
    }
}
