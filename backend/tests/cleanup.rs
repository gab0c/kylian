//! The cases the node and the iPhone must clean up identically. The iPhone checks
//! the same file in `frontend/ios/Tests/TranscriptCleanupTests.swift`.

use local_dictation_backend::cleanup::{clean, CleanupOptions, DictionaryEntry, Style};
use serde::Deserialize;

#[derive(Deserialize)]
struct Case {
    name: String,
    raw: String,
    style: String,
    dictionary: Vec<DictionaryEntry>,
    context: Option<String>,
    smart_spacing: bool,
    expected: String,
}

#[test]
fn matches_the_shared_fixture() {
    let cases: Vec<Case> = serde_json::from_str(include_str!("fixtures/cleanup.json")).unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        let options = CleanupOptions {
            style: Style::parse(&case.style),
            dictionary: case.dictionary,
            context_before: case.context,
            smart_spacing: case.smart_spacing,
        };
        assert_eq!(clean(&case.raw, &options), case.expected, "{}", case.name);
    }
}
