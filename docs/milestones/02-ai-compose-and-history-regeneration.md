# Milestone 02: AI Compose and History Regeneration

## Purpose

Add a second complete dictation action:

> The user holds a dedicated AI Compose shortcut, speaks a natural-language instruction and its content in one recording, releases the shortcut, and Kylian creates and inserts the requested result.

Example spoken request:

> Turn this into a grocery list for me. I have to buy onions, pickles, ketchup, chips, and burgers for the barbecue today.

Expected result:

```text
BBQ Grocery List

- Onions
- Pickles
- Ketchup
- Chips
- Burgers
```

The user does not configure a separate prompt before speaking. The entire raw transcript is the request: it contains both the instruction and the content.

This milestone also adds the shared history regeneration and versioning system needed to recover failed AI Compose requests and regenerate Standard Dictation results with another profile.

## Preconditions

Do not begin this milestone until Milestone 01 is complete and its automated checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)

Milestone 01 must already provide:

- The Standard Dictation shortcut workflow.
- Shared audio capture and cancellation.
- A non-activating floating pill.
- Text insertion and clipboard fallback.
- Active-profile preferences.
- Global AI cleanup enable/disable behavior.
- Structured processing and delivery outcomes.
- Raw transcript persistence after successful transcription.
- A testable macOS dictation coordinator/state machine.

Extend those systems. Do not build a second parallel recording, overlay, insertion, history, or shortcut architecture.

## User-visible contract

### AI Compose shortcut

- AI Compose has its own global shortcut action.
- The default shortcut is Control + Option + Command + Space.
- It is independently editable in the Shortcuts screen.
- It persists across app launches.
- It has a Reset to Default action.
- Kylian must reject conflicts with Standard Dictation or any other registered Kylian action.
- If registration fails, retain the previous working shortcut and show an actionable explanation.

Interaction matches Standard Dictation:

1. Press and hold the AI Compose shortcut to begin recording.
2. Continue recording while the shortcut remains held.
3. Release the shortcut to stop recording and process the request.
4. Press Escape while recording to cancel.
5. Silently ignore accidental presses shorter than approximately 200 milliseconds.

Cancellation and short presses must:

- Remove temporary audio.
- Skip transcription and AI generation.
- Skip history creation.
- Return to idle without inserting text.

Repeated key events must not create overlapping recordings or duplicate requests.

### Spoken request semantics

The user speaks the instruction and content together in natural language.

Examples:

- "Turn this into a grocery list: onions, pickles, ketchup, chips, and burgers."
- "Write a short apology message to Sam saying I missed the meeting because my train was delayed."
- "Make a three-step checklist for deploying the API: run the tests, build the image, and verify health."
- "Turn these thoughts into meeting notes: the beta moves to Friday, Pedro owns testing, and Sarah will update support."

Do not require:

- A wake phrase.
- A delimiter between instruction and content.
- A separately configured prompt.
- A profile selection.
- Selected text.
- Clipboard contents.
- Current-document contents.
- Active-application metadata.

The complete raw transcript is sent to the local composition engine as the user's request.

### Composition rules

AI Compose must:

- Interpret the full transcript as a natural-language request.
- Follow the requested structure, tone, and format.
- Remove the meta-instruction from the output.
- Return only the requested result.
- Preserve names, dates, quantities, constraints, and facts from the speech.
- Reorganize or condense content when the user requests it.
- Avoid adding unsupported facts.
- Avoid commentary about how the result was produced.

AI Compose does not use the active Standard Dictation profile. Changing the active profile must not affect AI Compose output.

Keep shared non-invention and output-only rules in the backend. Do not duplicate the composition prompt in the macOS client.

### AI availability and failure behavior

AI Compose requires the local AI engine.

When AI is globally disabled:

- The AI Compose shortcut is unavailable.
- Do not begin recording.
- The Shortcuts screen and menu-bar state must make the action's unavailability understandable.
- Do not silently redirect the action to Standard Dictation.

When transcription fails:

- Show the existing fatal transcription feedback.
- Insert nothing.
- No history entry is required because no raw transcript exists.

When transcription succeeds but composition fails:

- Insert nothing.
- Show a clear, concise error in the floating pill.
- Save the raw spoken request to history.
- Save a structured Compose failure status and safe error code.
- Offer regeneration from history.
- Never insert the raw request because it may contain instructions such as "turn this into."

Do not present "Saved to history" as if composition succeeded. The user must understand that no result was generated.

### Floating pill

Reuse the Milestone 01 pill and state system.

AI Compose uses a distinct pen-with-sparkles or equivalent compose icon:

- Recording shows the compose icon, waveform, and elapsed time.
- Processing animates the compose icon without labels such as "Transcribing" or "Writing."
- Successful insertion briefly shows a checkmark.
- Clipboard fallback shows the existing clipboard-check treatment and "Copied to clipboard."
- Composition failure shows a concise error treatment and then dismisses according to the existing interaction pattern.

The pill must remain non-activating and must not steal focus.

### Result delivery

When composition succeeds:

- Insert the generated result at the active target.
- Replace selected text, matching normal insertion behavior.
- Preserve and restore the previous clipboard after successful insertion.
- If insertion is unavailable, leave the generated result on the clipboard and show "Copied to clipboard."
- Record the delivery outcome through the existing delivery-status mechanism.

Do not change the Milestone 01 insertion architecture.

## Backend processing contract

### Dictation modes

Extend the typed processing mode with:

- `standard`
- `ai_compose`

Keep Standard Dictation behavior backward compatible.

Prefer extending the existing `/v1/dictate` pipeline with a typed mode field instead of duplicating audio upload, normalization, transcription, timing, and history behavior in an unrelated endpoint.

For backward compatibility:

- An omitted mode continues to mean `standard`.
- `ai_compose` rejects fields that only make sense for Standard Dictation, such as a rewrite profile override.
- Invalid mode/field combinations return structured validation errors.

The exact wire shape must be documented before implementation and covered by API response-shape tests.

### Compose result

After successful transcription:

1. Persist the raw request before calling the composition engine.
2. Mark the job as AI Compose processing.
3. Call the local composition engine with the shared system rules and full raw request.
4. On success, store the generated result and a successful Compose status.
5. On failure, retain the raw request, leave final output absent, and store a failed Compose status with a safe error code.

A composition failure after successful transcription is a completed HTTP exchange with a typed processing outcome, not a loss of the job. Return enough structured information for the client to:

- Show the correct error.
- Avoid insertion.
- Identify the history record.
- Offer later regeneration.

Do not force clients to scrape a human-readable error string.

Fatal request, audio, and transcription failures continue to use the structured API error envelope.

### Engine abstraction

Keep Standard cleanup and AI Compose as distinct domain operations even if both initially call Ollama.

The rewrite/composition boundary must support:

- Standard profile cleanup.
- AI Compose from a spoken request.
- History regeneration without audio.

Use a trait or clearly typed methods so tests can mock each operation independently. Do not make the macOS client construct model prompts.

## History regeneration

### General rules

Regeneration is available for:

- Standard Dictation.
- AI Compose.
- Failed AI Compose jobs with a successful raw transcript.

Regeneration:

- Uses saved text; it does not require or reuse audio.
- Never mutates or overwrites the original history record.
- Creates a new linked version.
- Allows the user to edit a copy of the saved raw transcript/request before submitting.
- Saves the edited text only on the new version.
- Keeps the original text recoverable.
- Runs entirely through the local backend.

Do not automatically insert a regenerated result into another application. The history window is active during regeneration, so automatic insertion would be surprising. Show the regenerated result in the detail panel with Copy and any existing explicit delivery actions.

### Standard Dictation regeneration

For a Standard Dictation history entry:

- Show a profile dropdown.
- Preselect the profile used by the selected version.
- Allow another built-in profile to be selected.
- Allow editing a copy of the raw transcript.
- Regenerate using the selected profile.
- If AI is disabled, allow raw regeneration only if it provides a meaningful explicit user action; otherwise disable regeneration with a clear explanation.

Custom profiles remain out of scope.

### AI Compose regeneration

For an AI Compose history entry:

- Show the saved spoken request.
- Allow editing a copy of that request.
- Do not show a profile dropdown.
- Regenerate using AI Compose semantics.
- If AI is disabled or unavailable, keep the request intact and show a clear retryable failure.

### Version model

Persist explicit version linkage using typed fields such as:

- A stable revision-group ID.
- An optional parent job ID.
- A monotonically increasing version number within the group.

Exact names may vary, but the model must support:

- Finding all versions of one original dictation.
- Preserving the original when a later version is deleted.
- Showing the latest version without losing earlier versions.
- Avoiding fragile grouping based on timestamps or matching text.

Add a forward SQLite migration. Test both new databases and upgrades from the Milestone 01 schema.

### Regeneration API

Add a typed backend operation that regenerates an existing history item without audio.

It must accept:

- The source history ID.
- An optional edited raw transcript/request.
- A profile only when the source mode is Standard Dictation.

It must:

- Validate source existence and mode.
- Validate edited text size and reject empty input.
- Validate profile/mode combinations.
- Create a new linked history job.
- Return the complete new history detail.
- Preserve a failed regeneration attempt with usable raw text and a structured status when appropriate.

Do not overload `POST /v1/dictate` with fake audio or placeholder multipart fields for regeneration.

## History interface redesign

Replace the history row list with the agreed responsive card interface.

### Card grid

- Use two to four columns depending on available window width.
- Keep cards visually consistent and easily scannable.
- Show the most useful available preview: final result when present, otherwise raw text.
- Show the mode icon.
- Show timestamp and status.
- Show the profile for Standard Dictation.
- Do not show a profile for AI Compose.
- Clearly distinguish completed, Compose failed, raw fallback, and clipboard fallback states without relying only on color.
- Show a version-count badge or stack treatment when more than one version exists.

Do not place full editing controls directly on every card.

### Detail panel

Selecting a card opens a larger right-side detail panel while keeping the grid visible.

The panel must support:

- Viewing raw text.
- Viewing final output when present.
- Viewing mode, profile where applicable, timestamps, timings, processing outcome, delivery outcome, and safe error information.
- Switching between linked versions.
- Copying raw or final text.
- Editing a copy of raw text for regeneration.
- Selecting a Standard Dictation profile before regeneration.
- Regenerating AI Compose without a profile.
- Existing delete behavior, with version relationships kept valid.

The detail panel must never edit the persisted original text in place.

On window sizes where a usable grid and detail panel cannot coexist, present the detail view as a full-width navigation destination rather than compressing both into an unusable layout.

### Data loading

Avoid one detail request per visible card.

History list responses should include enough summary and version metadata to render the grid. Fetch full text and version details only when a card is selected.

Preserve pagination. Do not load an unbounded history database into memory.

## macOS architecture

Extend the Milestone 01 services:

- Add AI Compose as another typed shortcut action.
- Reuse the dictation coordinator with mode-specific processing behavior.
- Reuse audio capture, cancellation, overlay, focus capture, insertion, clipboard fallback, and delivery reporting.
- Add typed API models for Compose outcomes and regeneration.
- Add a history view model or equivalent presentation layer separate from the global dictation coordinator.

Avoid mode checks scattered through SwiftUI. Prefer typed mode-specific policy or strategy at the coordinator/backend boundary.

The macOS client must not:

- Parse the spoken request into instruction and content.
- Build the LLM system prompt.
- Send selected text, clipboard contents, current document text, or active-application metadata.

## Menu bar and settings

Update existing interfaces to expose AI Compose state:

- The menu bar may show whether AI Compose is available.
- Pause Shortcuts pauses both Standard Dictation and AI Compose.
- The Shortcuts screen shows both independently configurable shortcuts.
- Global AI disable makes AI Compose unavailable without erasing its shortcut preference.
- Re-enabling AI restores the previous AI Compose shortcut registration.

Do not add production recording buttons.

## Ordered implementation plan

Keep the repository buildable and tests passing after each checkpoint.

### 1. Baseline

- Confirm Milestone 01 is complete.
- Run all Rust and Swift checks.
- Inspect the actual Milestone 01 API, migration, state-machine, shortcut, insertion, and history implementations.
- Preserve unrelated user changes.

### 2. Backend mode and composition engine

- Add the typed `ai_compose` mode.
- Add the AI Compose engine operation and shared prompt rules.
- Extend dictate request validation.
- Persist raw requests before composition.
- Return typed success and failure outcomes.
- Keep Standard Dictation backward compatible.

### 3. Regeneration and version persistence

- Add forward database migrations for revision linkage.
- Add repository operations for linked versions.
- Add the typed regeneration API.
- Support Standard profile selection and AI Compose mode rules.
- Preserve original records and failed requests.
- Add migration and repository tests.

### 4. macOS shortcut and coordinator

- Add the default AI Compose shortcut.
- Add customization, persistence, conflict detection, and reset.
- Extend the coordinator with typed AI Compose behavior.
- Reuse cancellation and short-press rules.
- Disable the action when AI is globally disabled.

### 5. Overlay and delivery

- Add the compose icon and processing treatment.
- Insert only successful generated output.
- Show a clear error when composition fails.
- Preserve raw requests in history.
- Reuse clipboard fallback and delivery reporting.

### 6. History grid and detail panel

- Implement responsive cards.
- Add mode/status/version summaries.
- Add the right-side detail panel and narrow-width navigation fallback.
- Add version switching, copying, editable regeneration inputs, and profile selection for Standard Dictation.
- Refresh only affected cards and details after regeneration.

### 7. Documentation and verification

- Document AI Compose request/response behavior.
- Document regeneration and version fields.
- Update macOS shortcut documentation.
- Run automated checks.
- Complete manual acceptance.

## Required automated tests

### Rust

Add tests for:

- Omitted mode remaining Standard Dictation.
- Valid AI Compose requests.
- Invalid mode/profile combinations.
- Compose prompt construction.
- Compose output-only rules.
- Compose success persistence.
- Compose failure retaining raw text and job ID.
- Compose failure returning a typed outcome instead of losing the job.
- AI disabled behavior.
- Standard behavior remaining unchanged.
- Regenerating Standard with the original profile.
- Regenerating Standard with another profile.
- Regenerating AI Compose.
- Editing raw text for a new version.
- Original history immutability.
- Revision-group and version ordering.
- Invalid, missing, empty, and oversized regeneration inputs.
- Mode-specific profile validation.
- Migration from the Milestone 01 schema.
- Pagination and version summary behavior.

Run:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add tests for:

- Default AI Compose shortcut.
- Independent shortcut persistence and reset.
- Standard/Compose shortcut conflict rejection.
- AI Compose hold, release, Escape, repeat, and short-press behavior.
- AI disabled shortcut behavior.
- AI Compose coordinator state transitions.
- Successful Compose insertion.
- Compose failure inserting nothing.
- Compose failure history recovery state.
- Clipboard fallback after successful generation.
- Profile independence.
- History grid summary mapping.
- Selecting and loading a detail panel.
- Standard regeneration profile selection.
- AI Compose regeneration without a profile.
- Edited regeneration input creating a new version.
- Original history detail remaining unchanged.
- Version switching.
- Regeneration failure preserving editable input.

Automated tests must use fakes for audio, shortcuts, backend calls, insertion, pasteboard, and window targeting.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

## Manual acceptance

Complete these scenarios with local whisper.cpp and Ollama available:

1. Hold Control + Option + Command + Space and speak a grocery-list request.
2. Confirm only the formatted list is inserted.
3. Compose a message, checklist, and meeting-note request.
4. Confirm changing the active Standard profile does not change AI Compose behavior.
5. Confirm selected text is replaced by a successful result through normal insertion behavior.
6. Confirm the Compose pill uses its specialized icon and never steals focus.
7. Change and reset the AI Compose shortcut.
8. Confirm conflicting shortcut assignments are rejected safely.
9. Disable AI globally and confirm AI Compose cannot start recording.
10. Re-enable AI and confirm the saved shortcut works again.
11. Stop Ollama after recording and confirm nothing is inserted.
12. Confirm the pill shows a clear Compose error.
13. Confirm the raw spoken request appears in history with the failure state.
14. Restore Ollama and regenerate the failed request successfully.
15. Edit the request before regeneration and confirm the original remains unchanged.
16. Confirm the regenerated result appears as a linked version.
17. Regenerate a Standard Dictation with another built-in profile.
18. Confirm Standard and Compose versions display the correct controls.
19. Confirm the history grid uses mode and status icons without relying only on color.
20. Confirm the right-side detail panel remains usable and the narrow-width fallback works.
21. Confirm successful insertion restores the previous clipboard.
22. Confirm insertion fallback leaves the result on the clipboard and reports the delivery outcome.
23. Confirm no audio is retained.
24. Confirm normal logs do not contain raw requests or generated results.

## Completion criteria

This milestone is complete only when:

- AI Compose works through its own configurable global shortcut.
- Instruction and content are spoken together in one recording.
- Only the requested result is inserted.
- AI Compose does not use profiles or hidden application context.
- Disabling AI makes the action unavailable.
- Composition failures insert nothing, show an error, and preserve the raw request.
- Failed and successful Compose requests can be regenerated from history.
- Standard Dictation can also be regenerated with a selected built-in profile.
- Regeneration creates linked versions and never overwrites originals.
- History uses the card grid and responsive detail interface.
- Existing Standard Dictation behavior remains reliable.
- Required Rust and Swift checks pass.
- Deferred features remain out of scope.

## Explicit non-goals

Do not implement:

- AI Edit Selection.
- Automatic selected-text capture.
- Clipboard or current-document context for AI Compose.
- Active-application context for AI Compose.
- Separately configured AI Compose prompts.
- Multiple prompt-specific AI Compose shortcuts.
- Profile-specific Standard Dictation shortcuts.
- Custom profile creation.
- Vocabulary management.
- Streaming or partial transcription.
- Production backend packaging or lifecycle management.
- Model download UI.
- Full onboarding.
- Cloud services or telemetry.
- Audio persistence.
