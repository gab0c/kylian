// The iPhone does the same in `frontend/ios/Shared/TranscriptCleanup.swift`; `backend/tests/fixtures/cleanup.json` keeps the two equal.

//! Deterministic transcript cleanup: fillers, stutters, spoken punctuation,
//! bullets, the personal dictionary, and fitting text to what precedes it.
//!
//! Ported from LocalWhisper's `postprocess.py` (MIT, Copyright (c) 2026 Barron
//! Roth). See THIRD_PARTY_NOTICES.md.

use std::{collections::HashSet, sync::LazyLock};

use regex::{Captures, NoExpand, Regex, RegexBuilder};
use serde::Deserialize;

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum Style {
    #[default]
    Formal,
    Casual,
    VeryCasual,
    Raw,
}

impl Style {
    /// Unknown names mean formal, so a newer client still gets usable text.
    pub fn parse(value: &str) -> Self {
        match value
            .trim()
            .to_ascii_lowercase()
            .replace([' ', '-'], "_")
            .as_str()
        {
            "casual" => Self::Casual,
            "very_casual" => Self::VeryCasual,
            "raw" => Self::Raw,
            _ => Self::Formal,
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::Formal => "formal",
            Self::Casual => "casual",
            Self::VeryCasual => "very_casual",
            Self::Raw => "raw",
        }
    }
}

#[derive(Clone, Debug, Deserialize)]
pub struct DictionaryEntry {
    pub spoken: String,
    pub replacement: String,
    #[serde(default)]
    pub case_sensitive: bool,
}

#[derive(Clone, Debug, Default)]
pub struct CleanupOptions {
    pub style: Style,
    pub dictionary: Vec<DictionaryEntry>,
    /// Text already in the field, immediately before the cursor.
    pub context_before: Option<String>,
    pub smart_spacing: bool,
}

/// Words people repeat on purpose, including digits read aloud.
const ALLOWED_DOUBLES: &[&str] = &[
    "had", "that", "is", "was", "do", "can", "will", "very", "really", "so", "no", "bye", "ha",
    "plus", "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
];
/// "Bullet" starting a sentence is a cue unless it begins one of these.
const BULLET_PHRASES: &[&str] = &[
    "train", "proof", "hole", "points", "journal", "belt", "wound", "time",
];
const KEEP_CAPS_FIRST: &[&str] = &["I", "I'm", "I've", "I'll", "I'd"];

macro_rules! pattern {
    ($name:ident, $pattern:expr) => {
        static $name: LazyLock<Regex> =
            LazyLock::new(|| Regex::new($pattern).expect("static pattern is valid"));
    };
}

pattern!(NEW_PARAGRAPH, r"(?i)\s*[,.]?\s*\bnew paragraph\b[.,]?\s*");
pattern!(NEW_LINE, r"(?i)\s*[,.]?\s*\bnew line\b[.,]?\s*");
pattern!(
    EXCLAMATION,
    r"(?i)[ \t]*[.,;:]?[ \t]*\bexclamation\s+(?:point|mark)\b[.,;:]?"
);
pattern!(
    QUESTION,
    r"(?i)[ \t]*[.,;:]?[ \t]*\bquestion\s+mark\b[.,;:]?"
);
pattern!(DOUBLE_EXCLAMATION, r"!\s*!");
pattern!(DOUBLE_QUESTION, r"\?\s*\?");
pattern!(MARK_BEFORE_WORD, r"([!?])([A-Za-z0-9])");
pattern!(
    LEADING_FILLER,
    r"(?i)(^|[.!?]\s+|\n)(?:um+|uh+|uhm+|erm+|hmm+|mm-?hmm)(?:[,\s]+|$)"
);
pattern!(
    MID_FILLER,
    r"(?i)(?:,\s*)?\b(?:um+|uh+|uhm+|erm+|hmm+|mm-?hmm)\b(?:,\s*|\s+)"
);
pattern!(DOUBLE_COMMA, r",\s*,+");
pattern!(SPACE_BEFORE_MARK, r"[ \t]+([,.;:!?])");
pattern!(MULTI_SPACE, r"[ \t]{2,}");
pattern!(LEADING_MARKS, r"^[,;:\s]+");
pattern!(WORD, r"[A-Za-z']+");
pattern!(
    EXPLICIT_BULLET,
    r"(?i)[ \t]*[.,;:]?[ \t]*\b(?:(?:next|new)\s+bullet(?:\s+point)?|bullet\s+point)\b[ \t]*[:,.-]?[ \t]*"
);
pattern!(
    START_BULLET,
    r"(?i)(^|\n|[.!?][ \t]+)bullet\b(\s*[:,.-]?[ \t]*)"
);
pattern!(SENTENCE_START, r"(^|[.!?]\s+|\n|-\s+)([a-z])");

pub fn clean(raw_text: &str, options: &CleanupOptions) -> String {
    let mut text = raw_text.trim().to_string();
    if text.is_empty() {
        return text;
    }

    if options.style != Style::Raw {
        text = NEW_PARAGRAPH.replace_all(&text, "\n\n").into_owned();
        text = NEW_LINE.replace_all(&text, "\n").into_owned();
        text = apply_spoken_punctuation(&text);
        text = remove_fillers(&text);
        text = collapse_stutters(&text);
        text = format_bullets(&text);
        text = SENTENCE_START
            .replace_all(&text, |c: &Captures| {
                format!("{}{}", &c[1], c[2].to_ascii_uppercase())
            })
            .into_owned();
    }

    let mut protected = HashSet::new();
    if options.style == Style::VeryCasual {
        let (exact, loose): (Vec<_>, Vec<_>) = options
            .dictionary
            .iter()
            .partition(|entry| entry.case_sensitive);
        text = apply_dictionary(&text, loose, &mut HashSet::new()).to_lowercase();
        text = apply_dictionary(&text, exact, &mut protected);
    } else {
        text = apply_dictionary(&text, options.dictionary.iter().collect(), &mut protected);
    }
    if matches!(options.style, Style::Casual | Style::VeryCasual) {
        strip_trailing_period(&mut text);
    }

    text = SPACE_BEFORE_MARK.replace_all(&text, "$1").into_owned();
    text = MULTI_SPACE.replace_all(&text, " ").into_owned();
    text = text
        .lines()
        .map(str::trim)
        .collect::<Vec<_>>()
        .join("\n")
        .trim()
        .to_string();

    if options.style != Style::Raw || options.smart_spacing {
        text = fit_to_context(text, options, &protected);
    }
    text
}

fn apply_spoken_punctuation(text: &str) -> String {
    let text = EXCLAMATION.replace_all(text, "!");
    let text = QUESTION.replace_all(&text, "?");
    let text = DOUBLE_EXCLAMATION.replace_all(&text, "!");
    let text = DOUBLE_QUESTION.replace_all(&text, "?");
    MARK_BEFORE_WORD.replace_all(&text, "$1 $2").into_owned()
}

fn remove_fillers(text: &str) -> String {
    let mut text = text.to_string();
    for _ in 0..4 {
        let next = LEADING_FILLER.replace_all(&text, "$1").into_owned();
        if next == text {
            break;
        }
        text = next;
    }
    let text = MID_FILLER.replace_all(&text, " ");
    let text = DOUBLE_COMMA.replace_all(&text, ",");
    let text = SPACE_BEFORE_MARK.replace_all(&text, "$1");
    let text = MULTI_SPACE.replace_all(&text, " ");
    LEADING_MARKS.replace(text.trim(), "").into_owned()
}

/// "I I think" becomes "I think", and "I I'm" becomes "I'm".
fn collapse_stutters(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut previous: Option<regex::Match> = None;
    for word in WORD.find_iter(text) {
        let whole = !text[..word.start()].ends_with(char::is_alphanumeric)
            && !text[word.end()..].starts_with(char::is_alphanumeric);
        if !whole {
            previous = None;
            continue;
        }
        if let Some(before) = previous {
            let gap = &text[before.end()..word.start()];
            // A line break between them was asked for, so those are not a stutter.
            if gap.chars().all(|ch| ch.is_whitespace() && ch != '\n')
                && repeats(before.as_str(), word.as_str())
                && !ALLOWED_DOUBLES
                    .iter()
                    .any(|allowed| allowed.eq_ignore_ascii_case(before.as_str()))
            {
                out.push_str(&text[copied..before.end()]);
                copied = word.start() + before.len();
            }
        }
        previous = Some(word);
    }
    out.push_str(&text[copied..]);
    out
}

/// Both words are ASCII, so byte positions are character positions.
fn repeats(first: &str, second: &str) -> bool {
    second.len() >= first.len()
        && second[..first.len()].eq_ignore_ascii_case(first)
        && (second.len() == first.len() || second[first.len()..].starts_with('\''))
}

fn format_bullets(text: &str) -> String {
    let text = EXPLICIT_BULLET.replace_all(text, "\n- ").into_owned();
    let out = START_BULLET
        .replace_all(&text, |c: &Captures| {
            let whole = c.get(0).map_or("", |m| m.as_str());
            let after = c.get(2).map_or(text.len(), |m| m.start());
            let end = c.get(0).map_or(text.len(), |m| m.end());
            let phrase = text[after..].trim_start().to_ascii_lowercase();
            let separated = text[after..].starts_with(char::is_whitespace);
            if (separated && BULLET_PHRASES.iter().any(|p| phrase.starts_with(p)))
                || !text[end..].starts_with(|ch: char| !ch.is_whitespace())
            {
                whole.to_string()
            } else if c[1].trim().is_empty() {
                format!("{}- ", &c[1])
            } else {
                // Keep the previous sentence's mark, which starts the match.
                format!("{}\n- ", c[1].trim_end())
            }
        })
        .into_owned();
    if out.starts_with("- ") || out.contains("\n- ") {
        return out
            .lines()
            .map(str::trim)
            .filter(|line| !line.is_empty())
            .collect::<Vec<_>>()
            .join("\n");
    }
    out
}

/// Longest phrases first, so "whisper flow" wins over "whisper". Records words
/// whose capitals came from the dictionary, so they aren't lowercased later.
fn apply_dictionary(
    text: &str,
    mut entries: Vec<&DictionaryEntry>,
    protected: &mut HashSet<String>,
) -> String {
    entries.retain(|entry| !entry.spoken.trim().is_empty());
    entries.sort_by_key(|entry| std::cmp::Reverse(entry.spoken.trim().chars().count()));
    let mut text = text.to_string();
    for entry in entries {
        let spoken = entry.spoken.trim();
        let is_word = |ch: char| ch.is_alphanumeric() || ch == '_';
        let start = if spoken.starts_with(is_word) {
            r"\b"
        } else {
            ""
        };
        let end = if spoken.ends_with(is_word) { r"\b" } else { "" };
        let Ok(pattern) = RegexBuilder::new(&format!("{start}{}{end}", regex::escape(spoken)))
            .case_insensitive(!entry.case_sensitive)
            .build()
        else {
            continue;
        };
        if !pattern.is_match(&text) {
            continue;
        }
        text = pattern
            .replace_all(&text, NoExpand(&entry.replacement))
            .into_owned();
        if let Some(first) = entry.replacement.split_whitespace().next() {
            if first.chars().any(char::is_uppercase) {
                protected.insert(first.to_string());
            }
        }
    }
    text
}

fn strip_trailing_period(text: &mut String) {
    if text.ends_with('.') && !text.ends_with("..") {
        text.pop();
    }
}

fn fit_to_context(text: String, options: &CleanupOptions, protected: &HashSet<String>) -> String {
    let Some(context) = options.context_before.as_deref().filter(|c| !c.is_empty()) else {
        return text;
    };
    let mut text = text;
    let mid_sentence = context
        .trim_end_matches([' ', '\t'])
        .chars()
        .next_back()
        .is_some_and(|last| !".!?\n\r([{—–".contains(last));

    if mid_sentence && options.style != Style::VeryCasual && !text.starts_with("- ") {
        let end = text
            .find(|ch: char| !ch.is_ascii_alphabetic() && ch != '\'')
            .unwrap_or(text.len());
        let first = &text[..end];
        let mut chars = first.chars();
        let capitalized = chars.next().is_some_and(|ch| ch.is_ascii_uppercase());
        // Capitals after the first letter mean an acronym or a brand.
        let plain = !chars.any(|ch| ch.is_ascii_uppercase());
        if capitalized && plain && !KEEP_CAPS_FIRST.contains(&first) && !protected.contains(first) {
            text[..1].make_ascii_lowercase();
        }
    }

    let needs_space = options.smart_spacing
        && context
            .chars()
            .next_back()
            .is_some_and(|last| !last.is_whitespace() && !"([{\"'\u{201c}\u{2018}/".contains(last))
        && text
            .chars()
            .next()
            .is_some_and(|next| !next.is_whitespace() && !".,!?;:)]}\"'".contains(next));
    if needs_space {
        text.insert(0, ' ');
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(text: &str, style: &str) -> String {
        run_with(text, style, &[], None)
    }

    fn run_with(
        text: &str,
        style: &str,
        dictionary: &[(&str, &str, bool)],
        context: Option<&str>,
    ) -> String {
        clean(
            text,
            &CleanupOptions {
                style: Style::parse(style),
                dictionary: dictionary
                    .iter()
                    .map(|(spoken, replacement, case_sensitive)| DictionaryEntry {
                        spoken: (*spoken).to_string(),
                        replacement: (*replacement).to_string(),
                        case_sensitive: *case_sensitive,
                    })
                    .collect(),
                context_before: context.map(str::to_string),
                smart_spacing: true,
            },
        )
    }

    #[test]
    fn removes_fillers_and_stutters() {
        assert_eq!(
            run(
                "Um, so I I was, uh, thinking we should ship it today.",
                "clean"
            ),
            "So I was thinking we should ship it today."
        );
        assert_eq!(run("I I I think", "formal"), "I think");
        assert_eq!(run("I I'm in in Rome.", "formal"), "I'm in Rome.");
        assert_eq!(run("Um, I was thinking.", "raw"), "Um, I was thinking.");
    }

    #[test]
    fn keeps_deliberate_repeats() {
        assert_eq!(
            run("Call five five five one two.", "formal"),
            "Call five five five one two."
        );
        assert_eq!(run("No no, it's fine.", "formal"), "No no, it's fine.");
    }

    #[test]
    fn dictionary_and_context_work_together() {
        let entries = [
            ("whisper flow", "Wispr Flow", false),
            ("tail scale", "Tailscale", false),
        ];
        assert_eq!(
            run_with(
                "Built like whisper flow over tail scale.",
                "clean",
                &entries,
                Some("This app is")
            ),
            " built like Wispr Flow over Tailscale."
        );
        assert_eq!(
            run_with(
                "Tailscale handles it.",
                "clean",
                &[("tailscale", "Tailscale", false)],
                Some("Because")
            ),
            " Tailscale handles it."
        );
        assert_eq!(
            run_with("Ready to test.", "clean", &[], Some("First sentence.")),
            " Ready to test."
        );
    }

    #[test]
    fn dictionary_replacements_are_literal() {
        assert_eq!(
            run_with(
                "Costs c plus plus.",
                "formal",
                &[("c plus plus", "$1", false)],
                None
            ),
            "Costs $1."
        );
    }

    #[test]
    fn spoken_bullets_avoid_everyday_phrases() {
        assert_eq!(
            run("bullet buy milk next bullet call mom", "formal"),
            "- Buy milk\n- Call mom"
        );
        assert_eq!(
            run(
                "Bullet point finish slides. Bullet point email Alex.",
                "very_casual"
            ),
            "- finish slides\n- email alex"
        );
        assert_eq!(run("Shopping. Bullet milk", "formal"), "Shopping.\n- Milk");
        for text in ["I dodged a bullet on that deal.", "Bullet trains are fast."] {
            assert_eq!(run(text, "formal"), text);
        }
        assert_eq!(
            run("We took the bullet train to Kyoto.", "casual"),
            "We took the bullet train to Kyoto"
        );
    }

    #[test]
    fn spoken_punctuation_works_in_every_style() {
        assert_eq!(
            run("That's awesome exclamation point.", "formal"),
            "That's awesome!"
        );
        assert_eq!(
            run("Are you coming. Question mark.", "casual"),
            "Are you coming?"
        );
        assert_eq!(
            run(
                "Wait, really question mark. Let's go exclamation mark.",
                "very_casual"
            ),
            "wait, really? let's go!"
        );
    }

    #[test]
    fn casual_styles_drop_only_a_single_trailing_period() {
        assert_eq!(
            run("Um, yeah, I'm on my way right now.", "casual"),
            "Yeah, I'm on my way right now"
        );
        assert_eq!(run("Hmm, maybe...", "very_casual"), "maybe...");
        assert_eq!(
            run("Wait, are you coming?", "very_casual"),
            "wait, are you coming?"
        );
        assert_eq!(
            run_with(
                "Testing whisper flow in nyc.",
                "very_casual",
                &[("whisper flow", "Wispr Flow", false), ("nyc", "NYC", true)],
                None
            ),
            "testing wispr flow in NYC"
        );
    }

    #[test]
    fn survives_unicode_and_empty_input() {
        assert_eq!(run("  ", "formal"), "");
        assert_eq!(
            run_with("Élan vital.", "formal", &[], Some("un")),
            " Élan vital."
        );
    }
}
