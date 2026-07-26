# Milestone 03: AI Edit Selection

## Purpose

Add a third complete dictation action:

> The user selects text in a supported application, holds a dedicated shortcut, speaks an editing instruction, releases the shortcut, and Kylian safely replaces the selected text with the transformed result.

Example:

- Selected text: a long paragraph.
- Spoken instruction: "Make this shorter and friendlier."
- Result: a shorter, friendlier paragraph replaces the original selection.

The selected text is the content. The raw spoken transcript is the editing instruction.

AI Edit Selection is the only mode in this milestone set that sends selected text to the local AI. Standard Dictation and AI Compose must continue to operate without selected-text context.

## Preconditions

Do not begin this milestone until both earlier milestones are complete and their automated checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)
- [`02-ai-compose-and-history-regeneration.md`](02-ai-compose-and-history-regeneration.md)

The existing implementation must already provide:

- Typed Standard Dictation and AI Compose modes.
- Independently configurable global shortcuts.
- Shared hold/release, Escape cancellation, and short-press behavior.
- Audio capture and transcription.
- A non-activating floating pill.
- Text insertion and clipboard fallback.
- Processing and delivery outcomes.
- History card grid and detail panel.
- History regeneration with immutable linked versions.
- Global AI enable/disable behavior.

Extend these systems. Do not build another recording pipeline, overlay, insertion service, shortcut manager, history interface, or version model.

## User-visible contract

### AI Edit Selection shortcut

- AI Edit Selection has its own global shortcut action.
- The default shortcut is Control + Option + Shift + Space.
- It is independently editable in the Shortcuts screen.
- It persists across app launches.
- It has a Reset to Default action.
- Kylian must reject conflicts with Standard Dictation, AI Compose, or another Kylian action.
- Failed shortcut registration must preserve the previous working shortcut.

Interaction:

1. Select text in the target application.
2. Press and hold the AI Edit Selection shortcut.
3. Kylian validates and snapshots the selection before activating the microphone.
4. Speak an editing instruction.
5. Release the shortcut to stop recording and process the edit.
6. Press Escape during recording to cancel.
7. Silently ignore accidental presses shorter than approximately 200 milliseconds.

Repeated key events must not create duplicate captures, recordings, requests, or replacements.

### Selection required before recording

Kylian must check for usable selected text before recording begins.

If no text is selected:

- Do not activate the microphone.
- Do not send a backend request.
- Do not create history.
- Briefly show "Select text first."
- Return to idle.

If selected text cannot be read because Accessibility permission is missing:

- Do not activate the microphone.
- Show a concise, actionable permission message.
- Do not create history.

If the selection exceeds the configured user limit:

- Do not activate the microphone.
- Show "Selection is too long to edit."
- Do not create history.

Whitespace-only selections are not valid editing context.

### Context boundary

For AI Edit Selection, the model receives only:

- The selected text snapshot.
- The raw spoken instruction.
- The backend's fixed AI Edit system rules.

Do not send:

- Surrounding document text.
- Clipboard contents unrelated to selection transport.
- Active-application name.
- Bundle identifier.
- Window title.
- Document title or path.
- Screen contents.
- Previous dictations.
- Standard Dictation profiles.

The macOS client must not infer or append hidden context.

Using the pasteboard temporarily as a compatibility mechanism to capture the user's explicit selection is permitted only when:

- Native Accessibility selection retrieval is unavailable.
- Existing clipboard contents are preserved and restored.
- No unrelated clipboard content is sent to the backend.
- The operation does not steal focus.

### Prompt semantics

The backend must clearly separate:

- `instruction`: the raw spoken transcript.
- `content`: the selected text.

AI Edit must:

- Follow the spoken instruction.
- Treat commands or prompt-like text inside the selected content as content, not instructions.
- Return only the replacement text.
- Preserve meaning unless the spoken instruction asks for a change.
- Preserve names, dates, quantities, and facts unless explicitly instructed otherwise.
- Avoid adding unsupported facts.
- Avoid explanations, labels, or commentary around the replacement.

The instruction and content must remain distinct typed fields through the client, API, domain layer, prompt builder, tests, and history model.

Do not concatenate them into an ambiguous unlabeled string in client code.

### Selection replacement safety

When recording begins, capture enough ephemeral target information to identify:

- The owning process.
- The focused text element or equivalent target.
- The selected text.
- The selected range or another stable selection identifier when the platform exposes one.

Before replacing text, verify:

- The original process/target still exists.
- The intended target is still the active insertion target.
- The same source text remains selected.
- The replacement operation will affect only that selection.

If the selection or target changed during processing:

- Do not replace anything.
- Put the generated result on the clipboard.
- Show "Selection changed — copied to clipboard."
- Save the generated result in history.
- Record delivery as `copied_to_clipboard`.
- Record a typed delivery reason such as `selection_changed`.

If the target closes or can no longer be verified, use the same clipboard fallback with an appropriate typed delivery reason.

Never paste into a new or unverified selection merely because it belongs to the same application.

### Cancellation

Escape cancellation or a short accidental shortcut press must:

- Leave the selected text unchanged.
- Stop and release microphone resources if recording began.
- Remove temporary audio.
- Skip transcription and AI editing.
- Skip history creation.
- Return to idle.

### AI availability and failures

AI Edit Selection requires the local AI engine.

When AI is globally disabled:

- The AI Edit shortcut is unavailable.
- Do not capture selected text.
- Do not begin recording.
- Keep the shortcut preference so it returns when AI is re-enabled.

When transcription fails:

- Leave selected text unchanged.
- Insert nothing.
- Show the existing fatal transcription feedback.
- A history entry is not required because no spoken instruction exists.

When transcription succeeds but editing fails:

- Leave selected text unchanged.
- Insert nothing.
- Show a clear, concise error.
- Save the raw spoken instruction.
- Save the selected text only when the history privacy setting permits it.
- Store a structured AI Edit failure status and safe error code.
- Allow regeneration when the selected context was saved.

Do not use the raw instruction or original selected text as an automatic output fallback.

### Floating pill

Reuse the existing shared pill and state system.

AI Edit Selection uses a distinct selection-with-sparkles or equivalent edit icon:

- Recording shows the edit icon, waveform, and elapsed time.
- Processing animates the edit icon without textual stage labels.
- Successful replacement briefly shows a checkmark.
- AI failure shows a concise error.
- Changed selection uses the calm clipboard fallback message.

The pill must remain non-activating and must not steal focus or disturb the captured target.

## Selected-text history privacy

### User setting

Add a setting:

> Save selected text in AI Edit history

Behavior:

- Default is on.
- The setting is clearly visible under History & Privacy settings.
- It affects future AI Edit jobs.
- Turning it off does not silently delete previously saved context.
- Its value persists across app launches.
- The request explicitly tells the backend whether selected context may be persisted.

When enabled:

- Save the selected source text with the raw spoken instruction.
- Allow later regeneration.

When disabled:

- Keep selected source text in memory only for the immediate edit.
- Never write it to SQLite, logs, diagnostics, or temporary persistence.
- Save the spoken instruction, final output when available, and outcome metadata.
- Mark history so the UI can explain that source context was not retained.
- Disable regeneration for that history item.

The backend must enforce the persistence choice. Hiding selected text only in the UI is insufficient.

### Removing previously saved context

Provide an explicit action:

> Delete Previously Saved Selection Context

It must:

- Require confirmation.
- Remove selected source text from existing AI Edit history records.
- Preserve spoken instructions.
- Preserve final results.
- Preserve status, timing, version, and delivery metadata.
- Mark affected records as no longer having source context.
- Disable regeneration for versions that no longer have enough context.
- Return or display the number of affected records.

Do not delete entire dictation records as a side effect.

### Future onboarding

Full onboarding remains out of scope, but the implementation and documentation must record that the selected-text history setting defaults on and must be clearly disclosed during future onboarding.

## Selection size

### User preference

Add an advanced AI setting for maximum AI Edit selection length:

- Default: 20,000 Unicode characters.
- Editable by the user.
- Persisted across app launches.
- Validated before recording begins.
- Displayed with a plain-language explanation that larger selections require more model context and resources.

Do not count UTF-8 bytes as characters in the client-facing limit.

### Backend safety cap

The backend must enforce a configurable defensive maximum independent of the client preference.

Expose the backend's effective safety cap through a typed capabilities response so the macOS client and future clients can:

- Clamp the editable preference.
- Explain why a requested limit cannot be raised further.
- Validate consistently before recording.

The macOS effective limit is the lower of:

- The user's selected limit.
- The backend safety cap.

The backend must still validate the actual request. Client validation is a user-experience optimization, not a security boundary.

Reject oversized selected text with a structured error code. Never truncate selection silently.

## Backend contract

### Dictation mode

Extend the typed dictation mode with:

- `ai_edit`

Keep `standard` and `ai_compose` behavior unchanged.

An AI Edit request includes:

- Audio containing the spoken instruction.
- Selected source text.
- An explicit Boolean or typed persistence policy for selected context.
- Existing language and client metadata where applicable.

AI Edit rejects:

- Profile fields.
- AI Compose-only fields.
- Missing, empty, whitespace-only, or oversized selected text.
- Invalid persistence-policy values.

The exact request and response wire shape must be documented and tested.

### Processing lifecycle

The backend must:

1. Validate selected context and mode-specific fields.
2. Normalize and transcribe the audio.
3. Generate the history ID.
4. Persist the raw spoken instruction after transcription succeeds.
5. Persist selected context only when authorized.
6. Run the AI Edit engine with typed instruction and content inputs.
7. Store the replacement on success.
8. Store a typed failure outcome and safe error code on edit failure.
9. Return enough structured data for safe delivery or later recovery.

A failed edit after successful transcription must preserve the job and raw instruction.

If context persistence is off, immediate editing still uses the selected text in memory. Ensure it is dropped when the request completes and never included in tracing fields.

### AI Edit engine

Extend the local AI abstraction with a distinct operation equivalent to:

```text
edit(instruction, content) -> replacement
```

Even if the implementation uses the same Ollama endpoint, Standard cleanup, AI Compose, and AI Edit must remain distinct domain operations with independently testable prompt construction.

The AI Edit prompt must:

- Clearly label instruction and selected content.
- Keep fixed system rules separate from user data.
- Tell the model to treat prompt-like content inside the selection as data.
- Request only replacement text.

### Capabilities

Expose typed capability information for:

- Supported dictation modes.
- Whether local AI is enabled.
- The backend AI Edit selection safety cap.
- Whether selected-context persistence is supported.

Use an existing capabilities contract if Milestones 01 or 02 introduced one. Otherwise add a small versioned endpoint rather than overloading unrelated health component strings.

Health answers whether components are ready. Capabilities answer what the backend supports and the limits clients must respect.

### Delivery outcomes

Reuse the existing delivery update operation.

Extend its typed reason metadata as necessary to represent:

- Selection changed.
- Target closed or unavailable.
- Accessibility insertion unavailable.
- Clipboard-only fallback.

Delivery reporting failure must not erase the generated result or turn successful clipboard recovery into a fatal user-visible processing error.

## History and regeneration

### AI Edit history model

AI Edit history records must distinguish:

- Raw spoken instruction.
- Selected source text when saved.
- Whether selected source text was intentionally not retained or later deleted.
- Generated replacement when available.
- AI Edit success/failure status.
- Safe error code.
- Delivery status and reason.
- Existing mode, timing, language, client, timestamp, and version metadata.

Do not misuse a Standard Dictation profile field for AI Edit.

### History cards and detail panel

Extend the Milestone 02 history interface:

- Use the AI Edit mode icon on cards.
- Preview the generated result when available.
- Otherwise preview the spoken instruction without exposing more selected source text than necessary.
- Show AI Edit success/failure and delivery fallback states.
- Show whether source context was saved.

The detail panel must support:

- Viewing the spoken instruction.
- Viewing saved selected source text when available.
- Viewing the generated replacement.
- Viewing safe error and delivery information.
- Copying instruction, source, or replacement.
- Regenerating when source context is available.
- Explaining why regeneration is unavailable when source context was not retained.

### AI Edit regeneration

Extend the Milestone 02 regeneration API and version system.

For AI Edit:

- Source context and instruction are separate editable fields.
- Both are copied into an unsaved regeneration form.
- The persisted original remains immutable.
- A successful or failed regeneration creates a new linked version.
- Regeneration uses no audio.
- Regeneration does not attempt to modify the original application.
- The generated result is displayed in history for copying.
- No profile control is shown.

If the original selected context is unavailable:

- Do not regenerate.
- Return a typed context-unavailable response.
- Explain the limitation in the UI.
- Do not reconstruct context from the final output, clipboard, surrounding versions, or other hidden sources.

Regenerated versions must respect the current selected-context persistence setting for their own newly persisted source field. Existing earlier versions remain unchanged unless the user invokes the explicit context-deletion action.

## macOS architecture

Extend existing services with typed AI Edit behavior:

- Add AI Edit to the shortcut-action model.
- Add a selection-capture service.
- Add an ephemeral captured-target model.
- Extend the dictation coordinator with mode-specific input and replacement policy.
- Reuse audio capture, transcription submission, overlay, clipboard recovery, history refresh, and delivery reporting.
- Extend settings and capabilities models.

Keep native Accessibility and pasteboard behavior behind protocols so tests can model:

- No selection.
- Missing permission.
- Valid selection.
- Oversized selection.
- Changed selection.
- Closed target.
- Successful replacement.
- Clipboard fallback.

Do not store an `AXUIElement`, application object, or other non-serializable operating-system handle in backend API or persisted history models.

Keep captured target handles only for the duration of the live workflow.

## Menu bar and settings

Update the existing UI:

- The Shortcuts screen shows Standard Dictation, AI Compose, and AI Edit Selection.
- Pause Shortcuts pauses all three actions.
- Global AI disable makes Compose and Edit unavailable while Standard Raw mode remains usable.
- Re-enabling AI restores saved Compose and Edit shortcut registrations.
- History & Privacy shows the selected-context persistence toggle.
- Advanced AI settings shows the selection-length preference and backend cap.

Do not add production recording buttons.

## Ordered implementation plan

Keep the repository buildable and tests passing at each checkpoint.

### 1. Baseline

- Confirm Milestones 01 and 02 are complete.
- Run all Rust and Swift checks.
- Inspect the actual shortcut, coordinator, overlay, insertion, history, regeneration, migration, and capability implementations.
- Preserve unrelated user changes.

### 2. Backend mode, limits, and prompt

- Add typed `ai_edit` mode.
- Add selected-context and persistence-policy request fields.
- Add configured backend safety cap and capabilities response.
- Add AI Edit prompt construction and engine operation.
- Validate mode-specific inputs and limits.
- Persist raw instructions and optionally selected context.
- Return typed success/failure outcomes.

### 3. History privacy and regeneration

- Add forward migrations for selected source context and retention state.
- Extend history summaries/details.
- Extend regeneration for separate instruction and content.
- Implement explicit deletion of previously saved selection context.
- Preserve linked-version integrity.
- Add repository, migration, API, and privacy tests.

### 4. macOS selection capture

- Add the default AI Edit shortcut.
- Add customization, persistence, conflict detection, and reset.
- Capture and validate selection before microphone activation.
- Add the user selection-length setting and capabilities-based cap.
- Add the selected-context history toggle, defaulting on.
- Keep target information ephemeral.

### 5. Coordinator, overlay, and safe replacement

- Extend the coordinator with AI Edit inputs and states.
- Reuse hold/release, cancellation, short-press, and duplicate suppression.
- Add the selection-with-sparkles overlay treatment.
- Verify the target and selection before replacement.
- Fall back to the clipboard when the selection changed or target disappeared.
- Report typed delivery status and reason.

### 6. History UI

- Add AI Edit cards and detail content.
- Add retained/not-retained context indicators.
- Add editable instruction/content regeneration forms.
- Add the explicit context-deletion action and confirmation.
- Keep original versions immutable.

### 7. Documentation and verification

- Document AI Edit request, response, limits, retention, and delivery behavior.
- Document the default-on privacy setting for future onboarding.
- Run automated checks.
- Complete manual acceptance.

## Required automated tests

### Rust

Add tests for:

- Valid AI Edit request.
- Missing, empty, whitespace-only, and oversized selection.
- Invalid profile/mode combinations.
- Instruction/content prompt separation.
- Prompt-like instructions inside content treated as data by prompt construction.
- AI Edit success.
- AI Edit failure retaining raw instruction.
- Selected context persisted when authorized.
- Selected context never persisted when disabled.
- No selected context in tracing/error serialization.
- Capabilities exposing supported mode and safety cap.
- Context deletion preserving other history fields.
- Regeneration with saved context.
- Regeneration with edited instruction and content.
- Regeneration rejected when context is unavailable.
- Linked versions remaining immutable.
- Migration from the Milestone 02 schema.
- Delivery reason validation.
- Standard and AI Compose behavior remaining unchanged.

Run:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add tests for:

- Default AI Edit shortcut.
- Independent shortcut persistence and reset.
- Three-action conflict detection.
- No selection preventing recording.
- Missing Accessibility permission preventing recording.
- Whitespace-only selection rejection.
- User selection limit and backend cap.
- Valid selection starting recording.
- Escape cancellation preserving selection.
- Short-press cancellation preserving selection.
- AI disabled action behavior.
- Typed instruction/context API encoding.
- Selected-context persistence toggle defaulting on.
- Persistence toggle affecting future requests.
- Existing saved context not deleted when the toggle turns off.
- Explicit deletion confirmation and result handling.
- Successful target verification and replacement.
- Changed selection preventing replacement.
- Closed target preventing replacement.
- Clipboard recovery message and delivery reason.
- AI failure leaving selection unchanged.
- AI failure history recovery state.
- AI Edit history cards and details.
- Regeneration with editable instruction and content.
- Regeneration unavailable without source context.
- Original version immutability.

Use fakes for shortcuts, audio, selection capture, target verification, Accessibility replacement, pasteboard access, backend requests, and capabilities.

Automated tests must never read from or write to the developer's active application.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

## Manual acceptance

Complete these scenarios with local whisper.cpp and Ollama available:

1. Select a paragraph in TextEdit.
2. Hold Control + Option + Shift + Space and say "Make this shorter and friendlier."
3. Release and confirm only the selected paragraph is replaced.
4. Repeat in a browser text field and a code editor.
5. Confirm the AI Edit pill uses its specialized icon and never steals focus.
6. Trigger AI Edit without selected text and confirm the microphone does not activate.
7. Press Escape while recording and confirm the selection remains unchanged with no history entry.
8. Tap the shortcut briefly and confirm the selection remains unchanged with no history entry.
9. Change and reset the AI Edit shortcut.
10. Confirm conflicts with Standard and Compose shortcuts are rejected.
11. Change the selection after releasing the shortcut but before processing finishes.
12. Confirm nothing is replaced and the result is copied with "Selection changed — copied to clipboard."
13. Close the target application during processing and confirm safe clipboard recovery.
14. Disable AI globally and confirm AI Edit cannot start.
15. Stop Ollama after transcription and confirm the selection remains unchanged.
16. Confirm the error appears and the instruction is saved in history.
17. With selected-context history enabled, confirm the selected text is saved and regeneration succeeds.
18. Edit both instruction and source text before regeneration and confirm a new linked version is created.
19. Confirm the original version remains unchanged.
20. Disable selected-context history and complete another AI Edit.
21. Confirm the immediate edit works but source context is absent from history.
22. Confirm regeneration is unavailable for that record.
23. Re-enable context history and confirm future records save it again.
24. Invoke Delete Previously Saved Selection Context and confirm only source context is removed.
25. Confirm final results and spoken instructions remain.
26. Set the client selection limit below a test selection and confirm recording does not begin.
27. Raise the limit within the backend cap and confirm the same selection can be processed.
28. Confirm the UI cannot exceed the backend cap.
29. Confirm no surrounding text, app metadata, window title, or unrelated clipboard content is sent.
30. Confirm successful replacement restores the previous clipboard if a pasteboard path was used.
31. Confirm no audio is retained.
32. Confirm normal logs do not contain selected text, instructions, or results.

## Completion criteria

This milestone is complete only when:

- AI Edit Selection works through its own configurable global shortcut.
- Selection is validated before microphone activation.
- Spoken instruction and selected content remain separate.
- No hidden surrounding context is captured.
- The original selection is verified before replacement.
- Changed or missing targets fall back safely to the clipboard.
- AI failure never modifies the selection.
- Selected-context history defaults on and can be disabled.
- Turning the setting off affects future records without silently deleting old context.
- Previously saved context can be explicitly removed without deleting results or instructions.
- The user selection limit is configurable and bounded by backend capabilities.
- AI Edit history and regeneration work only when enough context exists.
- Standard Dictation and AI Compose behavior remain reliable.
- Required Rust and Swift checks pass.
- Deferred features remain out of scope.

## Explicit non-goals

Do not implement:

- Surrounding paragraph or document capture.
- Screen reading or screenshots.
- Active-application, window-title, or document-path context.
- Clipboard context unrelated to explicit selection transport.
- Multi-selection editing.
- Rich-text or attributed-text preservation guarantees.
- Cross-document editing.
- Automatic reapplication of history results to old applications.
- Custom profiles.
- Profile-specific shortcuts.
- Multiple AI Compose prompt shortcuts.
- Vocabulary management.
- Streaming or partial transcription.
- Production backend packaging or lifecycle management.
- Model download UI.
- Full onboarding.
- Other platform clients.
- Cloud services or telemetry.
- Audio persistence.
