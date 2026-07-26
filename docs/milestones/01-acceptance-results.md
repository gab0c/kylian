# Milestone 1 acceptance results

Date: 2026-07-25  
Platform: macOS 14+, two active displays  
Launcher: `scripts/dev.sh`

This record intentionally excludes dictated text, selected text, and clipboard
contents. History evidence is limited to structured status and count metadata.

## Automated verification

| Check | Result |
| --- | --- |
| `cargo fmt --check` | Passed |
| `cargo clippy --all-targets --all-features -- -D warnings` | Passed |
| `cargo test` | Passed, 53 tests |
| `swift build --package-path frontend/macos` | Passed |
| `swift test --package-path frontend/macos` | Passed, 74 tests |
| `bash -n` for all development scripts | Passed |
| `git diff --check` | Passed |
| `shellcheck` | Not available in the test environment |

The Rust suite includes fresh and legacy-database migration coverage, structured
fatal errors, cleanup fallback, history-disabled operation, delivery updates,
configuration limits, blank-transcript rejection, and temporary-file cleanup
through success, failure, and cancellation. The Swift suite uses fakes for
shortcuts, audio, Accessibility, pasteboard, and backend requests.

## Development launcher

| Scenario | Result | Evidence |
| --- | --- | --- |
| Healthy startup | Passed | Backend became healthy, the signed development app launched, and required local components reported ready. |
| Startup failure | Passed | A second launcher exited with status 1 on occupied port 8787 and did not launch another client. |
| Normal termination | Passed | Interrupting the launcher stopped its Kylian client and backend child. |
| Menu-bar contract | Passed | Live menu exposed Open Kylian, Active Profile, Engine, Pause Shortcuts, Settings, and Quit; Pause changed to Resume and was restored. |

## Required manual scenarios

| # | Scenario | Status |
| --- | --- | --- |
| 1 | TextEdit dictation | Awaiting final-build user check |
| 2 | Browser field and code editor | Code-editor insertion observed; browser check pending |
| 3 | Selected-text replacement | Awaiting final-build user check |
| 4 | Changed shortcut persists after restart | Pending |
| 5 | Reset restores default shortcut | Pending |
| 6 | Escape cancels without transcription, insertion, or history | Awaiting final-build user check |
| 7 | Press shorter than 200 ms is ignored | Awaiting final-build user check |
| 8 | Floating pill does not steal focus and follows the target display | Awaiting final-build user check |
| 9 | Successful insertion preserves the prior clipboard | Awaiting final-build user check |
| 10 | Missing Accessibility permission leaves output on clipboard with calm fallback | Pending permission-toggle check |
| 11 | Unavailable Ollama uses raw text and the raw-fallback pill | Pending cleanup-enabled run |
| 12 | History shows failed cleanup and a safe error code | Pending cleanup-enabled run |
| 13 | Disabling cleanup makes Raw effective and remembers the profile | Pending |
| 14 | Re-enabling cleanup restores the remembered profile | Pending |
| 15 | No production Record button | Passed by production-source and live control-center inspection |
| 16 | No audio remains after success, cancellation, or failure | Automated coverage passed; final live post-run check pending |
| 17 | Normal logs contain no transcript text | Pre-final live search passed; final post-run check pending |

The milestone is not considered complete while any required manual scenario is
pending.
