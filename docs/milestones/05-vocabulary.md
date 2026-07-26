# Milestone 05: Vocabulary

## Purpose

Allow users to maintain a compact local vocabulary of preferred words and short phrases that helps whisper.cpp transcribe them correctly.

Examples:

- `Kylian`
- `chungus`
- `pgvector`
- `vector database`
- `OpenAI API`

Vocabulary is a transcription hint only.

It must:

- Be passed to whisper.cpp in a compact initial prompt.
- Apply to spoken audio in Standard Dictation, AI Compose, and AI Edit Selection.
- Preserve the user's exact preferred spelling and capitalization.

It must not:

- Be sent to the local AI.
- Be included in Standard profile cleanup prompts.
- Be included in AI Compose prompts.
- Be included in AI Edit prompts.
- Be copied into every history record.
- Add notes, aliases, categories, or other context-heavy metadata.

## Preconditions

Do not begin this milestone until Milestones 01 through 04 are complete and their automated checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)
- [`02-ai-compose-and-history-regeneration.md`](02-ai-compose-and-history-regeneration.md)
- [`03-ai-edit-selection.md`](03-ai-edit-selection.md)
- [`04-custom-profiles.md`](04-custom-profiles.md)

The product must already provide:

- A shared transcription pipeline used by all three dictation modes.
- Typed backend APIs and migrations.
- Backend-owned local persistence independent of history enablement.
- A main-window Vocabulary destination.
- Testable transcription command construction.

Extend those systems. Do not build a client-only vocabulary store or a second transcription path.

## User-visible contract

### Vocabulary entries

Each vocabulary entry contains exactly one preferred term.

A term:

- May be a single word or short multi-word phrase.
- Preserves exact spelling and capitalization.
- Is trimmed before validation and storage.
- Must not be empty or whitespace-only.
- Is limited to 100 Unicode characters.
- Must not contain newlines or control characters.
- Must be unique regardless of capitalization.

Do not add:

- Spoken variants.
- Pronunciation fields.
- Notes.
- Descriptions.
- Categories.
- Tags.
- Per-term enable/disable switches.
- Per-profile vocabulary.

The backend generates a stable ID for each entry so terms can be edited without delete/recreate races.

### Vocabulary limits

The complete active vocabulary is limited to:

- 200 entries.
- 4,000 Unicode characters across all stored terms.

The total-character limit counts term characters, not internal database IDs or UI separators.

The Vocabulary screen must show:

- Current entry count and 200-entry limit.
- Current character usage and 4,000-character limit.

When an addition or edit would exceed either limit:

- Reject it.
- Preserve the user's draft.
- Show which limit would be exceeded.
- Never silently drop older or lower-priority entries.

These limits are backend-enforced. Client-side validation improves the experience but is not authoritative.

### Immediate application

Vocabulary changes apply to the next transcription without restarting:

- Kylian.
- The Rust backend.
- whisper.cpp.
- Ollama.

Each transcription request uses one consistent vocabulary snapshot loaded before the whisper.cpp command is constructed. A vocabulary change during an in-flight transcription applies only to later requests.

### What vocabulary can and cannot do

Vocabulary biases whisper.cpp toward preferred spellings. It cannot guarantee a probabilistic speech-recognition result.

When AI is enabled:

- The AI sees only the transcript produced by whisper.cpp.
- If whisper.cpp used the preferred term, the existing meaning-preservation rules should keep it.
- No separate vocabulary list is provided to the AI.

When AI is disabled:

- Raw mode still benefits from the whisper.cpp hint.

For AI Edit Selection:

- Vocabulary can help transcribe the spoken editing instruction.
- Vocabulary is not applied to the selected source text because selected text does not pass through whisper.cpp.

## Vocabulary and history

Vocabulary affects future audio transcription only.

Do not:

- Store a full vocabulary snapshot on each history item.
- Add vocabulary entries to regeneration prompts.
- Claim that adding a term can automatically retranscribe old history.

History regeneration uses saved raw text and has no original audio. If an older raw transcript contains the wrong spelling, the user can edit the raw text before regenerating, using the editing behavior already delivered in Milestone 02.

Vocabulary deletion or editing must not rewrite existing history.

## Vocabulary interface

### Main layout

The Vocabulary screen contains:

- A text field.
- An Add button.
- Return-to-add keyboard behavior.
- Search.
- An alphabetical list of terms.
- Edit and Delete actions.
- Add Multiple action.
- Clear All action.
- Entry and character usage.

Keep the interface compact. Do not use cards, categories, or a large detail editor for one short term.

### Adding one term

The user:

1. Types a word or short phrase.
2. Presses Return or Add.
3. Sees the normalized/trimmed term in the alphabetical list.

On success:

- Clear the input.
- Keep keyboard focus in the input for rapid entry.
- Update count and character usage.

On failure:

- Keep the input.
- Show field-specific validation.

### Adding multiple terms

Add Multiple accepts pasted text with one term per line.

Before saving:

- Trim each line.
- Ignore blank lines.
- Validate every term.
- Detect duplicates within the paste.
- Detect duplicates against existing entries.
- Show a preview or validation summary.

The write is atomic:

- Save all valid submitted terms together only when the complete batch passes.
- If any term fails, save none and explain the problem.

Do not interpret commas as separators. Commas may be meaningful inside a short phrase, and one-term-per-line is unambiguous.

### Editing

Editing:

- Changes the preferred spelling/phrase for future transcriptions.
- Preserves the stable entry ID.
- Revalidates length, uniqueness, entry count, and total-character usage.
- Allows capitalization-only changes to the same entry.
- Does not change history.

Use a lightweight inline editor or small focused sheet.

### Deleting

Deleting one entry:

- Requires an intentional action.
- Removes it from future whisper.cpp hints immediately.
- Does not affect history.

A confirmation is optional for a single term if the UI provides a clear undo during the current session. If there is no undo, require confirmation.

### Clear All

Clear All:

- Requires confirmation.
- States the number of terms that will be removed.
- Deletes vocabulary only.
- Does not delete profiles or history.
- Applies to future transcriptions immediately.

## Persistence and ownership

The backend is the source of truth for:

- Vocabulary entries.
- Validation.
- Uniqueness.
- Limits.
- Ordering.
- The compact whisper.cpp hint.

The macOS client must not maintain a second authoritative vocabulary copy. It may cache the latest response for display and refresh after mutations.

Vocabulary must persist when:

- Kylian restarts.
- The backend restarts.
- Dictation history is disabled.
- Dictation history is cleared.
- A custom profile is deleted.

Use the backend's local application storage introduced or refined in Milestone 04. Add a forward migration from the Milestone 04 schema.

Do not store vocabulary in TOML as the primary mutable user database.

## Backend domain and repository

Add a typed vocabulary domain model with:

- Stable ID.
- Preferred term.
- Normalized uniqueness key.
- Created timestamp.
- Updated timestamp.

Do not expose the normalized key publicly.

Introduce a focused repository/service boundary for:

- Listing terms.
- Getting one term.
- Adding one term.
- Adding a batch.
- Editing one term.
- Deleting one term.
- Clearing all terms.
- Loading the current ordered transcription snapshot.
- Calculating count and character usage.

Enforce limits and uniqueness transactionally.

For normalization:

- Preserve the original user-visible term.
- Use a deliberate Unicode-aware representation for duplicate detection.
- Treat case-equivalent terms as duplicates.
- Do not use the normalized form as the whisper.cpp hint.

List responses are alphabetically ordered for display. The transcription snapshot must use a deterministic order so identical vocabulary produces identical command arguments.

## Backend API

Add versioned typed operations for:

- List vocabulary with usage totals and limits.
- Get one vocabulary entry.
- Create one entry.
- Create a batch from an array of terms.
- Update one entry.
- Delete one entry.
- Clear all entries.

The API must use structured errors for:

- Empty term.
- Oversized term.
- Invalid control characters.
- Duplicate term.
- Entry-count limit.
- Total-character limit.
- Unknown vocabulary ID.
- Invalid batch.

List responses include:

- Entries.
- Entry count.
- Entry limit.
- Character count.
- Character limit.

Mutation responses return enough updated usage information for the client to refresh without guessing.

Treat all submitted terms as untrusted input. Bound request bodies and batch sizes before allocation grows without limit.

## Transcription integration

### Shared request model

Extend the transcription boundary so the whisper.cpp engine receives a typed request or typed hints object containing:

- Audio path.
- Language.
- Vocabulary terms.

Do not make the whisper.cpp engine query SQLite directly.

The dictate pipeline:

1. Loads one vocabulary snapshot.
2. Passes it into the shared transcription engine.
3. Uses the same transcript flow for Standard, AI Compose, and AI Edit.

### whisper.cpp command

Construct a compact initial prompt from preferred terms only.

Requirements:

- Preserve exact user-visible spelling and capitalization.
- Use a deterministic compact delimiter.
- Add no notes, IDs, timestamps, categories, or descriptions.
- Omit the initial-prompt argument entirely when vocabulary is empty.
- Pass the prompt as one direct `Command` argument.
- Never invoke a shell.
- Never interpolate vocabulary into a shell command string.
- Keep command construction unit testable.

Use the initial-prompt flag supported by the project's pinned/bootstrap whisper.cpp CLI. If the CLI contract differs across supported versions, detect or document the supported version rather than silently invoking an invalid flag.

The vocabulary snapshot already obeys stored limits. Still defensively verify the constructed prompt remains within the engine adapter's configured bound.

### No AI access

Vocabulary must never be included in:

- Standard profile prompt construction.
- Custom profile prompt construction.
- Profile Preview.
- AI Compose prompt construction.
- AI Edit prompt construction.
- Regeneration prompt construction.
- Ollama request metadata.

Do not pass vocabulary through a generic processing-context object that is later serialized wholesale into an AI prompt.

Test this boundary directly using mocks that capture composition/rewrite inputs.

## Failure behavior

Vocabulary is an optional transcription enhancement, not a reason to lose recorded speech.

If vocabulary is empty:

- Transcribe normally without an initial prompt.

If a stale client sends a mutation that fails validation:

- Preserve the existing vocabulary.
- Return a structured error.

If vocabulary persistence cannot be read during dictation:

- Prefer continuing transcription without vocabulary when doing so is safe.
- Return or record a safe capability warning without transcript content.
- Do not send a partial or corrupted vocabulary prompt.

If the installed whisper.cpp binary does not support the required prompt argument:

- Report vocabulary hinting as unavailable in capabilities/health diagnostics.
- Continue transcription without the hint.
- Do not make all dictation unusable.

The UI should distinguish:

- Vocabulary saved and active.
- Vocabulary saved but hinting unavailable because of engine compatibility.

Do not show a blocking alert during dictation for a vocabulary-only degradation.

## macOS architecture

Add a focused vocabulary API client/model and view model.

The macOS client:

- Fetches the backend list and limits.
- Performs early validation for responsive feedback.
- Sends typed mutations.
- Treats backend validation as authoritative.
- Refreshes usage after changes.
- Does not build whisper.cpp prompt strings.
- Does not send vocabulary with dictation or AI requests.

Use protocols/fakes so UI tests do not need:

- A live backend.
- whisper.cpp.
- Ollama.

Search and sorting may be client-side because the list is bounded to 200 entries, but preserve backend deterministic ordering.

## Menu bar and settings

Do not place full vocabulary management in the menu bar.

The menu bar may include:

- Open Vocabulary, if it fits the existing menu structure.
- A nonintrusive warning when vocabulary is saved but engine hinting is unavailable.

Do not add:

- Per-term menu items.
- Vocabulary switching.
- Per-profile vocabulary.

No new settings are required beyond diagnostics for hint capability. The entry and character limits are product limits in this milestone, not user-configurable preferences.

## Ordered implementation plan

Keep the repository buildable and tests passing at each checkpoint.

### 1. Baseline and contract

- Confirm Milestones 01 through 04 are complete.
- Run all Rust and Swift checks.
- Inspect current storage, migrations, API, transcription engine, whisper command construction, capabilities, and Vocabulary placeholder UI.
- Define vocabulary normalization and API shapes before editing migrations.
- Preserve unrelated user changes.

### 2. Persistence and domain

- Add the forward vocabulary migration.
- Add typed vocabulary models.
- Add repository/service operations.
- Enforce uniqueness, entry count, and character limits transactionally.
- Keep vocabulary available when history is disabled.

### 3. API

- Add list/get/create/batch/update/delete/clear operations.
- Add usage totals and limits.
- Add structured validation errors.
- Add body and batch bounds.
- Add API and repository tests.

### 4. Transcription integration

- Extend the typed transcription request/hints boundary.
- Load one vocabulary snapshot per audio transcription.
- Add the compact whisper.cpp initial-prompt argument.
- Omit it when the list is empty.
- Add engine capability/degradation behavior.
- Prove vocabulary is not provided to AI operations.

### 5. macOS Vocabulary screen

- Replace the placeholder with the compact management interface.
- Add rapid single-term entry.
- Add search and alphabetical display.
- Add edit/delete behavior.
- Add atomic one-term-per-line batch entry.
- Add Clear All confirmation.
- Show count and character usage.
- Preserve drafts after validation errors.

### 6. Diagnostics and integration

- Show saved-but-unavailable hint status without blocking dictation.
- Confirm all three spoken-audio modes use the shared transcription hints.
- Confirm selected AI Edit content remains unaffected by vocabulary.
- Confirm history and regeneration behavior remain unchanged.

### 7. Documentation and verification

- Document vocabulary behavior and limits.
- Document whisper.cpp compatibility expectations.
- State clearly that vocabulary is never sent to the local AI.
- Run automated checks.
- Complete manual acceptance.

## Required automated tests

### Rust

Add tests for:

- Valid single-word entry.
- Valid short multi-word phrase.
- Exact spelling and capitalization preservation.
- Trimming.
- Empty and whitespace-only rejection.
- Newline and control-character rejection.
- 100-character term limit.
- Case-insensitive duplicate rejection.
- Capitalization-only edit of the same entry.
- 200-entry limit.
- 4,000-character total limit.
- Stable IDs across edits.
- Alphabetical list ordering.
- Deterministic transcription snapshot ordering.
- Atomic batch creation.
- Duplicate detection inside a batch.
- Duplicate detection against existing entries.
- Failed batch preserving the previous list.
- Delete and Clear All.
- History-disabled persistence.
- Clearing history preserving vocabulary.
- Migration from the Milestone 04 schema.
- Empty vocabulary omitting the whisper prompt argument.
- Non-empty vocabulary constructing the exact compact prompt argument.
- Terms passed as one fixed process argument without a shell.
- Standard Dictation receiving vocabulary transcription hints.
- AI Compose receiving vocabulary transcription hints.
- AI Edit spoken instruction receiving vocabulary transcription hints.
- Standard rewrite input containing no vocabulary list.
- Custom profile input containing no vocabulary list.
- Profile Preview containing no vocabulary list.
- AI Compose prompt containing no vocabulary list.
- AI Edit prompt containing no vocabulary list.
- Regeneration prompt containing no vocabulary list.
- Vocabulary read failure degrading safely.
- Unsupported whisper prompt capability degrading safely.
- Structured API error shapes.

Run:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add tests for:

- Vocabulary list decoding.
- Usage totals and limits.
- Rapid single-term addition.
- Return-to-add behavior.
- Client-side empty and length validation.
- Backend validation error mapping.
- Search.
- Alphabetical display.
- Edit preserving stable ID.
- Duplicate error preserving draft.
- Delete behavior.
- Clear All confirmation.
- One-term-per-line parsing.
- Blank-line removal.
- Atomic batch validation summary.
- Batch failure preserving all submitted terms.
- Entry-count usage display.
- Character-usage display.
- Limit-reached behavior.
- History-disabled vocabulary availability.
- Saved-but-hinting-unavailable diagnostics.
- Dictation requests not carrying vocabulary fields from the client.

Use fakes for vocabulary API calls and capabilities. UI tests must not invoke real whisper.cpp or Ollama.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

## Manual acceptance

Complete these scenarios with local whisper.cpp configured:

1. Open Vocabulary and confirm the placeholder is replaced by the compact list interface.
2. Add `chungus` by pressing Return.
3. Add `Kylian` and confirm capitalization is preserved.
4. Add `vector database` and confirm short phrases are accepted.
5. Try adding `kylian` and confirm the case-insensitive duplicate is rejected.
6. Edit only the capitalization of an existing entry and confirm the stable entry is updated.
7. Paste several terms one per line and confirm the batch preview/validation.
8. Include a duplicate in a batch and confirm none of the batch is saved.
9. Search for a term.
10. Confirm count and character usage update after add, edit, and delete.
11. Reach a configured test limit and confirm additions are rejected without dropping existing terms.
12. Record Standard Dictation containing a vocabulary term and inspect the whisper.cpp command in a safe test harness to confirm the compact hint is present.
13. Record AI Compose containing a vocabulary term and confirm the shared transcription hint is used.
14. Record an AI Edit spoken instruction containing a vocabulary term and confirm the shared transcription hint is used.
15. Confirm selected AI Edit source text is not modified by a separate vocabulary pass.
16. Inspect mocked Ollama inputs and confirm no vocabulary list is present for Standard cleanup.
17. Confirm no vocabulary list is present for custom profiles, Preview, AI Compose, AI Edit, or regeneration.
18. Add a term after an old dictation and confirm old history is not silently changed.
19. Edit old raw text manually and regenerate successfully.
20. Disable AI and confirm Raw mode still uses whisper vocabulary hints.
21. Disable history and confirm vocabulary remains available after restart.
22. Clear history and confirm vocabulary remains.
23. Use Clear All and confirm only vocabulary is removed.
24. Confirm an empty list omits the whisper prompt argument.
25. Simulate unsupported whisper hinting and confirm dictation continues with a nonblocking diagnostic.
26. Confirm normal logs do not contain the vocabulary list or transcripts.

## Completion criteria

This milestone is complete only when:

- Users can add, edit, search, delete, batch-add, and clear preferred terms.
- Terms support words and short phrases with exact spelling/capitalization.
- Backend-enforced entry and context limits match the agreed values.
- Vocabulary persists independently of history.
- The next transcription receives the current deterministic vocabulary snapshot.
- All three spoken-audio modes use the shared whisper.cpp hint path.
- Vocabulary is never sent to the local AI.
- Empty or unavailable vocabulary hinting never prevents dictation.
- History is not rewritten and regeneration does not claim to rerun audio.
- Required Rust and Swift checks pass.
- Deferred features remain out of scope.

## Explicit non-goals

Do not implement:

- Spoken aliases.
- Pronunciation guides.
- Notes or descriptions.
- Categories or tags.
- Per-term enable/disable.
- Per-profile vocabulary.
- Vocabulary sharing.
- Import/export formats beyond one-term-per-line paste.
- Vocabulary snapshots in history.
- Vocabulary in any local AI prompt.
- Automatic retranscription of old history.
- Model fine-tuning.
- Custom whisper tokenization.
- Streaming or partial transcription.
- Production backend packaging or lifecycle management.
- Model download UI.
- Full onboarding.
- Other platform clients.
- Cloud sync, accounts, billing, or telemetry.
- Audio persistence.
