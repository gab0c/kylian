//! Restore preferred spellings in Parakeet output. Byte ranges always refer to
//! the original transcript, so replacements cannot trigger more replacements.

use std::ops::Range;

use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

struct Word {
    span: Range<usize>,
    key: Vec<char>,
}

fn key(text: &str) -> Vec<char> {
    text.nfd()
        .filter(|c| !is_combining_mark(*c) && c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn words(text: &str) -> Vec<Word> {
    let mut words = Vec::new();
    let mut start = None;
    for (i, c) in text.char_indices().chain([(text.len(), ' ')]) {
        if c.is_alphanumeric() {
            start.get_or_insert(i);
        } else if !is_combining_mark(c) {
            if let Some(begin) = start.take() {
                words.push(Word {
                    span: begin..i,
                    key: key(&text[begin..i]),
                });
            }
        }
    }
    words
}

fn phonetic(key: &[char], out: &mut Vec<char>) {
    out.clear();
    let mut letters = key.iter().copied().peekable();
    while let Some(c) = letters.next() {
        let sound = match (c, letters.peek()) {
            ('p', Some('h')) => {
                letters.next();
                'f'
            }
            ('c' | 'q', Some('a' | 'o' | 'u')) => 'k',
            ('c', Some('e' | 'i')) | ('z', _) => 's',
            ('x', _) if out.is_empty() => 's',
            ('y', _) => 'i',
            ('v', _) => 'b',
            _ => c,
        };
        if !sound.is_alphabetic() || out.last() != Some(&sound) {
            out.push(sound);
        }
    }
}

fn digits(key: &[char]) -> impl Iterator<Item = &char> {
    key.iter().filter(|c| c.is_numeric())
}

// Skip the common prefix, then one insertion, deletion or substitution.
fn one_edit(a: &[char], b: &[char]) -> bool {
    if a.len().abs_diff(b.len()) > 1 {
        return false;
    }
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    let Some(i) = short.iter().zip(long).position(|(x, y)| x != y) else {
        return true;
    };
    let skip = usize::from(short.len() == long.len());
    short[i + skip..] == long[i + 1..]
}

struct Term<'a> {
    spelling: &'a str,
    key: Vec<char>,
    sound: Vec<char>,
    word_count: usize,
    prefix: &'a str,
    suffix: &'a str,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Quality {
    Edit,
    Sound,
    Key,
    Verbatim,
}

struct Candidate<'a> {
    span: Range<usize>,
    spelling: &'a str,
    quality: Quality,
    length: usize,
}

impl<'a> Term<'a> {
    fn candidate(
        &self,
        text: &str,
        mut span: Range<usize>,
        key: &[char],
        sound: &[char],
        word_count: usize,
    ) -> Option<Candidate<'a>> {
        let mut quality = if key == self.key {
            Quality::Key
        } else if self.key.len() >= 5 && sound == self.sound {
            Quality::Sound
        } else if self.key.len() >= 9
            // Do not spend an edit *and* guess a new word boundary. This
            // prevents ordinary phrases like "care for" becoming "Carrefour".
            && word_count == self.word_count
            && one_edit(sound, &self.sound)
            // "Windows 11" is not a misspelling of "Windows 10".
            && digits(key).eq(digits(&self.key))
            // A plural is a different word, not a misspelling.
            && sound.strip_suffix(&['s']) != Some(&self.sound)
            && self.sound.strip_suffix(&['s']) != Some(sound)
        {
            Quality::Edit
        } else {
            return None;
        };
        // Include punctuation belonging to the term itself (e.g. .NET or C++). In a short term it is
        // all that sets the term apart from an ordinary "net" or "C".
        let has_prefix = text[..span.start].ends_with(self.prefix);
        let has_suffix = text[span.end..].starts_with(self.suffix);
        if self.key.len() < 5 && !(has_prefix && has_suffix) {
            return None;
        }
        if has_prefix {
            span.start -= self.prefix.len();
        }
        if has_suffix {
            span.end += self.suffix.len();
        }
        if &text[span.clone()] == self.spelling {
            quality = Quality::Verbatim;
        }
        Some(Candidate {
            span,
            spelling: self.spelling,
            quality,
            length: key.len(),
        })
    }
}

pub fn apply_vocabulary(text: &str, terms: &[String]) -> String {
    if terms.is_empty() || text.is_empty() {
        return text.to_owned();
    }
    // Index by sound length. Only three buckets can contain a match even
    // with the one-edit allowance. Build once per snapshot, never per word.
    let mut buckets: Vec<Vec<Term>> = Vec::new();
    let mut max_words = 0;
    for spelling in terms {
        let key = key(spelling);
        if key.is_empty() {
            continue;
        }
        let mut sound = Vec::new();
        phonetic(&key, &mut sound);
        let parts = words(spelling);
        let (Some(first), Some(last)) = (parts.first(), parts.last()) else {
            continue;
        };
        max_words = max_words.max(parts.len() + 2);
        if sound.len() >= buckets.len() {
            buckets.resize_with(sound.len() + 1, Vec::new);
        }
        buckets[sound.len()].push(Term {
            spelling,
            key,
            sound,
            word_count: parts.len(),
            prefix: &spelling[..first.span.start],
            suffix: &spelling[last.span.end..],
        });
    }

    let words = words(text);
    let has_apostrophe = |text: &str| text.contains(['\'', '’']);
    let mut candidates = Vec::new();
    let mut window = Vec::new();
    let mut sound = Vec::new();
    for (i, first) in words.iter().enumerate() {
        if first.key == ['s'] && text[..first.span.start].ends_with(['\'', '’']) {
            continue;
        }
        window.clear();
        let mut end = first.span.start;
        let mut contraction = false;
        for (offset, word) in words[i..].iter().take(max_words).enumerate() {
            let gap = &text[end..word.span.start];
            if offset > 0 {
                let connector = matches!(gap, "-" | "." | "/")
                    || (matches!(gap, "'" | "’") && word.key != ['s']);
                if !connector && !gap.chars().all(|c| matches!(c, ' ' | '\t')) {
                    break;
                }
                contraction |= has_apostrophe(gap);
            }
            end = word.span.end;
            window.extend_from_slice(&word.key);
            phonetic(&window, &mut sound);
            if sound.len() > buckets.len() {
                break;
            }
            let mut best: Option<Candidate> = None;
            for bucket in buckets.iter().skip(sound.len().saturating_sub(1)).take(3) {
                for term in bucket {
                    // "I'd" is not "ID", but "o'reilly" is "O'Reilly".
                    if offset >= term.word_count + 2
                        || contraction && !has_apostrophe(term.spelling)
                    {
                        continue;
                    }
                    if let Some(found) =
                        term.candidate(text, first.span.start..end, &window, &sound, offset + 1)
                    {
                        if best.as_ref().is_none_or(|m| found.quality > m.quality) {
                            best = Some(found);
                        }
                    }
                }
            }
            candidates.extend(best);
        }
    }

    // Prefer exact keys to guesses, longer matches within each tier, and
    // already-correct spelling when multiple terms share an accentless key.
    candidates
        .sort_by_key(|m| std::cmp::Reverse((m.quality.min(Quality::Key), m.length, m.quality)));
    let mut occupied = vec![false; text.len()];
    candidates.retain(|m| {
        let span = &mut occupied[m.span.clone()];
        if span.contains(&true) {
            return false;
        }
        span.fill(true);
        true
    });
    candidates.sort_unstable_by_key(|m| m.span.start);
    let mut result = String::with_capacity(text.len());
    let mut cursor = 0;
    for m in candidates {
        result.push_str(&text[cursor..m.span.start]);
        result.push_str(m.spelling);
        cursor = m.span.end;
    }
    result.push_str(&text[cursor..]);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    fn correct(text: &str, terms: &[&str]) -> String {
        apply_vocabulary(
            text,
            &terms.iter().map(|s| s.to_string()).collect::<Vec<_>>(),
        )
    }

    #[test]
    fn restores_split_words_accents_and_phonetic_spellings() {
        assert_eq!(
            correct(
                " PG vector,  open ai api!\nSofia: Killian’s and Killian's. ",
                &["Sofía", "Kylian", "OpenAI", "OpenAI API", "pgvector", "S"]
            ),
            " pgvector,  OpenAI API!\nSofía: Kylian’s and Kylian's. "
        );
        assert_eq!(
            correct(
                "Filipe, Kasandra, Simena, Saragosa",
                &["Philippe", "Casandra", "Ximena", "Zaragoza"]
            ),
            "Philippe, Casandra, Ximena, Zaragoza"
        );
        assert_eq!(correct("SOFI\u{301}A y Sofia", &["Sofía"]), "Sofía y Sofía");
    }

    #[test]
    fn edits_are_for_long_terms_and_do_not_merge_ordinary_words() {
        for input in ["Kubernates", "Kubernets", "Kuberrnetxes"] {
            assert_eq!(correct(input, &["Kubernetes"]), "Kubernetes");
        }
        let text = "care for a cat, catapult, fyre, kylan, kubernoxis, open\nai, open, ai";
        assert_eq!(
            correct(
                text,
                &["Carrefour", "CAT", "Fire", "Kylian", "Kubernetes", "OpenAI"]
            ),
            "care for a CAT, catapult, fyre, kylan, kubernoxis, open\nai, open, ai"
        );
        assert_eq!(
            correct(
                "Option C beats a net loss. We use c++ and vector databases, not Web Socket.",
                &["C++", ".NET", "A+", "vector database", "WebSockets"]
            ),
            "Option C beats a net loss. We use C++ and vector databases, not Web Socket."
        );
        assert_eq!(correct("I use yahoo", &["Yahoo!"]), "I use Yahoo!");
        let text = "I’d like Windows 11, and we're done.";
        assert_eq!(correct(text, &["ID", "Windows 10", "WERE"]), text);
        assert_eq!(correct("a b c d", &["abcd"]), "a b c d");
        assert_eq!(correct("a b c", &["abc"]), "abc");
    }

    #[test]
    fn exact_terms_win_ties_and_replacements_do_not_cascade() {
        let text = "Sofia, Sofía. Kylian's .NET, C++ and Node.js!";
        assert_eq!(
            correct(
                text,
                &["Sofía", "Sofia", "Killian", "Kylian", ".NET", "C++", "Node.js"]
            ),
            text
        );
        assert_eq!(
            correct(
                "open ai api today",
                &["OpenAI", "AI API Today", "OpenAI API"]
            ),
            "open AI API Today"
        );
        assert_eq!(correct("open ai", &["OpenAI", "Open AI"]), "OpenAI");
        assert_eq!(
            correct("o'reilly’s ci/cd", &["O'Reilly", "CI/CD"]),
            "O'Reilly’s CI/CD"
        );
        assert_eq!(correct("nothing here", &[]), "nothing here");
        assert_eq!(correct("Hi!", &["...", "☃"]), "Hi!");
    }
}
