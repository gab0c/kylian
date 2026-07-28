# Milestone 01: Standard Dictation

## Purpose

This is the first product milestone for Kylian.

Build one complete, reliable workflow:

> The user holds a configurable global shortcut, speaks, releases the shortcut, and Kylian inserts the resulting text at the cursor using the active profile.

This milestone intentionally crosses the Rust backend and macOS client. When an agent is explicitly assigned this milestone, this document supersedes the older "backend only" and "global hotkey is a non-goal" statements in the root `AGENTS.md` for the work described here. All other repository rules still apply.

Do not begin AI Compose or AI Edit Selection in this milestone.

## Existing foundation

Reuse the implementation that is already present:

- The Rust backend lives in `backend/`.
- `POST /v1/dictate` already accepts multipart audio.
- FFmpeg normalization, whisper.cpp transcription, Ollama AI integration, SQLite history, profiles, configuration, health checks, and structured API errors already exist.
- The macOS client lives in `frontend/macos/`.
- `AudioRecorder`, `DictationAPI`, `AppViewModel`, API models, and an initial control-center UI already exist.
- The current macOS rename to `Kylian` is user-owned work in progress. Preserve it. Do not undo, restage, or otherwise rewrite unrelated working-tree changes.
- Existing backend tests pass before this milestone begins.

Inspect the current implementation before editing. Extend it rather than replacing working modules wholesale.

## User-visible contract

### Standard Dictation shortcut

- The default shortcut is Control + Option + Space.
- The shortcut must be editable in the Shortcuts screen.
- The selected shortcut must persist across app launches.
- Provide a Reset to Default action.
- Reject a shortcut that conflicts with another Kylian action.
- If macOS refuses to register the shortcut, keep the previous working shortcut and show an actionable explanation.
- Shortcut registration and persistence must be isolated behind testable types rather than embedded directly in a SwiftUI view.

Interaction:

1. Press and hold the shortcut to begin recording.
2. Continue recording while the shortcut remains held.
3. Release the shortcut to stop recording and begin processing.
4. Press Escape during recording to cancel.
5. Silently ignore accidental presses shorter than approximately 200 milliseconds.

A cancelled or ignored recording must:

- Stop and release microphone resources.
- Delete temporary audio.
- Skip transcription.
- Skip history creation.
- Return the app to its idle state.

Prevent repeated key events, overlapping recordings, and duplicate submissions from creating more than one dictation.

### Recording availability

Production builds must not expose a Record button or general-purpose in-window recorder.

An in-window recording panel may exist behind a clearly named debug/testing build condition. It must not be compiled into or visible in a release build.

### Floating pill

Dictation feedback must appear in a small, non-activating floating pill near the bottom-center of the active screen. It must not steal focus from the application receiving the result.

For Standard Dictation:

- Recording shows a microphone or waveform icon, a live waveform, and elapsed time.
- Processing uses the Standard Dictation icon with a subtle pulse or progress animation.
- Do not display stage labels such as "Transcribing," "Writing," or "Editing."
- Successful insertion briefly shows a checkmark and then dismisses.
- Raw fallback briefly shows a neutral message such as "Used raw transcription."
- Clipboard fallback shows a clipboard-check icon and the calm message "Copied to clipboard."
- Clipboard fallback is not presented as an alarming or traditional error.
- Fatal problems such as missing microphone permission may show a concise, actionable message, but must not use a blocking modal alert during the shortcut workflow.

The pill must follow a state model rather than several unrelated Boolean flags. At minimum, account for:

- Idle
- Recording
- Processing
- Inserted
- Used raw transcription
- Copied to clipboard
- Cancelled
- Fatal failure

State transitions must be deterministic and unit testable.

### Profiles

Standard Dictation uses one globally active profile.

For this milestone, support exactly these built-in profiles:

| Stable ID | Display name | Required behavior |
| --- | --- | --- |
| `default` | Default | Preserve the transcription without AI rewriting. |
| `casual` | Casual | Preserve conversational wording without AI rewriting. |
| `very_casual` | Very Casual | Lowercase the transcription locally without AI rewriting. |
| `formal` | Formal | Preserve the transcription without AI rewriting. |
| `happy` | Happy | Preserve the transcription without AI rewriting. |
| `summary_notes` | Summary/Notes | Preserve the transcription without AI rewriting. |

Remove the old baked-in Email, Notes, Code, and Raw profile choices. Do not implement custom profile creation yet.

Any future AI profile operation must share baseline rules:

- Preserve the speaker's meaning and intent.
- Do not add facts.
- Return only the transformed text.
- Do not mention the prompt or transformation.

Profile behavior:

- Default is the initial active profile.
- The active profile can be changed from the menu-bar menu and Profiles screen.
- The active profile persists across app launches.
- The backend remains the source of truth for built-in profile IDs and descriptions.
- The client must not duplicate prompt text.

### Local profile behavior and AI features

Raw is a processing mode, not a selectable built-in profile.

Standard Dictation does not call an AI engine:

- All six built-in profiles are available.
- Standard Dictation applies the active profile locally.
- Very Casual lowercases the transcription.
- The other five built-in profiles preserve the transcription until a future local transform is defined.

The global local-AI preference only gates AI actions such as AI Compose and
future AI features. Disabling it does not change Standard Dictation or hide
the selected profile.

Raw is available as an explicit processing mode:

- A request with `rewrite=false` skips local profile behavior and returns the
  whisper.cpp transcription unchanged.
- The selected profile remains available and is retained for the next
  dictation.

When an AI feature is enabled but Ollama or its model is temporarily unavailable:

- Standard Dictation remains unaffected.
- The AI feature returns its typed failure outcome and does not insert an
  unusable result.

Transcription remains the essential feature. Optional AI features must never
cause a successful transcript to be lost.

### Text insertion

Kylian must keep track of the application and focused text target that were active when dictation began.

After processing:

- Insert the final output at the target cursor.
- If text is selected, replace it, matching normal typing and paste behavior.
- Do not activate Kylian's main window or floating pill.
- Prefer a native Accessibility insertion path when the target supports it.
- Use a paste-based fallback where direct insertion is unsupported.

Clipboard requirements:

- Preserve the user's existing clipboard when insertion succeeds.
- Preserve as many pasteboard representations as is practical, not only plain text.
- Restore the prior clipboard only after the target has consumed Kylian's text.
- If insertion cannot be completed, leave Kylian's output on the clipboard.
- Show "Copied to clipboard" rather than a traditional error.
- Record the delivery outcome as `copied_to_clipboard`, not as a fatal processing failure.

Keep platform-specific focus, Accessibility, pasteboard, and insertion code outside SwiftUI views and behind testable interfaces.

### History and recovery data

Audio must never be stored.

Once transcription succeeds, persist the raw transcript before applying local
profile behavior. A later processing or insertion problem must not erase it.

Every successful transcription history record must include enough structured state to distinguish:

- Standard Dictation mode.
- Selected profile.
- Raw transcript.
- Final output.
- Whether local profile processing was applied, skipped, or failed.
- A safe rewrite error code when cleanup failed.
- Whether delivery is pending, inserted, or copied to the clipboard.
- Existing timing, language, client, and timestamp metadata.

Do not store full error dumps, prompts containing secrets, or transcript contents in logs.

The backend owns processing history. The macOS client owns delivery, so add a narrow API operation that lets the originating client update a job's delivery outcome after insertion is attempted. Use typed request/response models and validate state values.

The history UI must expose the processing and delivery outcome sufficiently for a user to understand whether raw fallback or clipboard fallback occurred. A complete card-grid redesign, version chains, editing saved prompts, and regeneration controls are deferred, but the data model introduced here must not prevent those features later.

If transcription itself fails before any raw text exists, return a structured error. A history entry is not required for that case in this milestone.

## Menu-bar behavior

Kylian remains available from the macOS menu bar.

The menu must provide:

- Open Kylian
- Active profile
- Engine status
- Pause Shortcuts
- Settings
- Quit

Do not add production recording buttons to the menu.

Pausing shortcuts must unregister or ignore global shortcut actions without shutting down the app. The paused state must be visually apparent in the menu-bar item or menu.

## Backend contract changes

Evolve the existing versioned API additively where practical.

Required behavior:

1. Generate the dictation job ID before local profile processing begins.
2. After successful transcription, persist the raw transcript and an in-progress/pending state.
3. Apply the selected profile locally when requested.
4. On local processing success, store and return the transformed output.
5. On local processing skip, store and return raw output with a skipped status.
6. Preserve typed processing outcomes for future optional AI features.
7. Local profile processing never depends on Ollama or its model.
8. Include typed cleanup status in `POST /v1/dictate` and history responses.
9. Provide a client-authored delivery-status update operation for `inserted` and `copied_to_clipboard`.
10. Existing structured error envelopes remain the contract for fatal request, audio, and transcription failures.

Use enums or validated newtypes for mode and status fields. Do not spread unvalidated status strings across handlers and SQL code.

Add a forward migration for existing SQLite databases. Do not edit migration `0001` in a way that only works for newly created databases. Ensure production startup applies all migrations in order, and test upgrading a database with the existing schema.

History-disabled operation must remain supported. When history is disabled, dictation should still succeed; delivery-status reporting may become a documented no-op or return the existing structured history-disabled response, provided the client handles it without treating the dictation as failed.

## macOS architecture

Keep the UI thin. Introduce focused services/types with clear ownership, such as:

- Shortcut registration and persistence
- Dictation coordinator/state machine
- Audio capture
- Floating pill presentation
- Active target/focus capture
- Text insertion and clipboard fallback
- User preferences
- Backend API access

Names may differ, but responsibilities must not collapse into one large `AppViewModel` or `ContentView`.

Use dependency injection or protocols at the operating-system boundaries so state transitions, fallback decisions, and API handling can be tested without registering real global shortcuts or pasting into another application.

The backend remains platform-neutral. Do not add macOS shortcut, Accessibility, clipboard, or application-focus concepts to the Rust processing layers.

## Development workflow

The backend may still be started as a development process in this milestone. Production packaging, automatic backend lifecycle management, model downloading, and full onboarding are deferred.

Provide a primary repository-root command:

```bash
scripts/dev.sh
```

It must:

1. Validate the minimum development commands needed for the selected workflow.
2. Reuse the existing whisper.cpp bootstrap/config conventions.
3. Start the Rust backend as a child process.
4. Wait until the backend responds to `/health`.
5. Explain degraded components clearly.
6. Launch the macOS Swift package.
7. Forward termination appropriately and stop the child backend when the script exits.
8. Avoid overwriting a developer's existing config without explicit action.

Also provide or retain clear one-time setup and verification commands. Prefer small scripts that call existing scripts rather than duplicating bootstrap logic.

Ollama may be detected and reported, but development scripts must not install, launch, stop, or otherwise manage the user's Ollama service.

## Ordered implementation plan

Complete the work in this order. Keep the tree buildable and tests passing at each checkpoint.

### 1. Baseline and contract

- Inspect the worktree and preserve unrelated changes.
- Run the existing Rust tests.
- Build the current Swift package.
- Record the current API and database behavior relevant to this milestone.
- Define the additive dictate/history response fields and delivery update operation before implementing them.

### 2. Backend profiles and local processing

- Replace the baked-in profile set with the six profiles in this document.
- Update prompt generation and profile tests.
- Implement deterministic local profile behavior, including Very Casual lowercasing.
- Return typed processing outcome metadata.
- Ensure fatal transcription failures keep their structured error responses.

### 3. History lifecycle and migration

- Add forward-only schema migrations for mode, cleanup outcome, error code, and delivery outcome.
- Persist raw text before cleanup.
- Update the same job after cleanup succeeds, skips, or fails.
- Add the delivery outcome API operation.
- Update list/detail response models.
- Test new databases and upgrades from the existing schema.

### 4. Development scripts

- Implement `scripts/dev.sh`.
- Reuse `scripts/bootstrap-whisper-cpp.sh` and `scripts/run-local-backend.sh` where appropriate.
- Add a lightweight verification script if it materially improves the developer experience.
- Test normal termination and startup failure paths.

### 5. macOS preferences and shortcut service

- Add the default shortcut and persistent customization.
- Add Reset to Default.
- Implement hold/release events, repeat suppression, Escape cancellation, and the short-press threshold.
- Add the persisted global local-AI feature preference and active profile.
- Keep production recording controls out of the main window.

### 6. Dictation state machine and overlay

- Connect the shortcut to audio capture and backend submission.
- Implement explicit state transitions.
- Add the non-activating floating pill and icon behavior.
- Ensure cancellation cleans up audio and never calls the backend.
- Ensure one shortcut action produces at most one request.

### 7. Insertion and delivery reporting

- Capture the original target without stealing focus.
- Insert or replace text through the best supported native path.
- Preserve and restore the clipboard on success.
- Leave output on the clipboard and show the calm fallback message when insertion is unavailable.
- Report delivery outcome to the backend without allowing reporting failure to invalidate the delivered dictation.

### 8. Menu bar and control-center integration

- Add the required menu-bar actions.
- Wire profile selection, local-AI feature state, engine status, and Pause Shortcuts.
- Update existing profile and history views for the new contract.
- Keep unfinished future features clearly inactive rather than partially functional.

### 9. Verification and documentation

- Run all automated checks.
- Perform the manual acceptance scenarios below.
- Update README development commands and API examples affected by the implementation.
- Remove stale tester naming only where it overlaps the milestone, without disturbing unrelated user changes.

## Required automated tests

### Rust

Add or update tests for:

- The exact six built-in profile IDs.
- Each profile's prompt instruction.
- Standard profile behavior, including Very Casual lowercasing without Ollama.
- Explicit raw processing behavior.
- AI feature enable/disable gating.
- Raw text persistence before local processing.
- Typed cleanup status in dictate and history responses.
- Delivery-status validation and update.
- History-disabled dictation behavior.
- Existing-database migration.
- API response shape and structured fatal errors.

Continue running:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add a Swift test target if one does not exist.

Test at minimum:

- Default shortcut representation.
- Shortcut persistence and reset.
- Rejected/conflicting shortcut behavior.
- Recording state transitions.
- Repeated key-down suppression.
- Escape cancellation.
- Short accidental press cancellation.
- One submission per completed recording.
- Profile persistence.
- Global local-AI feature disabled behavior.
- API decoding for cleanup and delivery status.
- Very Casual selecting local lowercase output.
- Direct insertion success.
- Clipboard fallback.
- Prior clipboard restoration.
- Delivery reporting failure not changing a successful insertion into a user-visible failure.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

Tests must use mocks/fakes for global shortcuts, audio capture, Accessibility insertion, pasteboard access, and backend requests. Automated tests must not type into the developer's active application.

## Manual acceptance

Use a configured local whisper.cpp model and `scripts/dev.sh`.

Complete all scenarios:

1. Hold Control + Option + Space in TextEdit, speak, release, and observe inserted text.
2. Repeat in at least one browser text field and one code editor.
3. Select existing text and confirm Standard Dictation replaces it.
4. Change the shortcut, restart Kylian, and confirm the new shortcut persists.
5. Reset the shortcut and confirm the default returns.
6. Press Escape during recording and confirm nothing is transcribed, inserted, or saved.
7. Tap the shortcut for less than the short-press threshold and confirm it is ignored.
8. Confirm the floating pill never steals focus.
9. Confirm successful insertion restores the previous clipboard.
10. Deny or remove insertion permission and confirm the result remains on the clipboard with "Copied to clipboard."
11. Stop Ollama and confirm Standard Dictation remains usable without calling the AI engine; Very Casual still lowercases locally.
12. Confirm that Standard Dictation history has no AI rewrite failure when Ollama is unavailable.
13. Disable local AI features and confirm Standard Dictation still uses the selected profile while AI Compose is unavailable.
14. Re-enable local AI features and confirm AI Compose becomes available again without changing the selected Standard profile.
15. Confirm no production Record button is visible.
16. Confirm no audio file remains after success, cancellation, or failure.
17. Confirm normal logs do not contain transcript text.

## Completion criteria

This milestone is complete only when:

- The Standard Dictation shortcut works end to end without opening the main window.
- Hold, release, Escape, and accidental short-press behavior match this document.
- The floating pill communicates recording, processing, success, raw fallback, and clipboard fallback without stealing focus.
- The result inserts at the cursor or replaces selected text.
- Clipboard fallback is calm and recoverable.
- A successful raw transcript survives local processing and insertion problems.
- History exposes structured processing and delivery outcomes.
- The six built-in profiles, local profile behavior, and explicit Raw mode behave as specified.
- The shortcut and active preferences persist.
- `scripts/dev.sh` provides the agreed development workflow.
- Required Rust and Swift checks pass.
- Deferred features remain out of scope.

## Explicit non-goals

Do not implement any of the following in this milestone:

- AI Compose.
- AI Edit Selection.
- Selected-text capture for AI transformation.
- Profile-specific shortcuts.
- Custom profile creation or editing.
- History regeneration or version chains.
- The final history card-grid redesign.
- Vocabulary management.
- WebSocket or streaming transcription.
- Partial transcript display.
- Production backend bundling or automatic lifecycle management.
- Model download UI.
- Full onboarding.
- Mobile, Windows, or Linux clients.
- Cloud services, accounts, synchronization, billing, or telemetry.
- Audio persistence.
