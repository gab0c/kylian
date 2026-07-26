# Milestone 04: Custom Profiles

## Purpose

Allow users to create reusable formatting profiles for Standard Dictation.

Core outcome:

> A user creates a named profile with their own formatting instructions, selects it as the active profile, and Standard Dictation uses those instructions for future cleanup.

Example:

- Name: `Work Updates`
- Instructions: `Rewrite as a concise project update with a short summary followed by blockers and next steps.`

Custom profiles apply only to Standard Dictation.

They must not affect:

- AI Compose, which follows the spoken request.
- AI Edit Selection, which follows the spoken instruction and selected text.

## Preconditions

Do not begin this milestone until the first three milestones are complete and their automated checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)
- [`02-ai-compose-and-history-regeneration.md`](02-ai-compose-and-history-regeneration.md)
- [`03-ai-edit-selection.md`](03-ai-edit-selection.md)

The existing product must already provide:

- Built-in Standard Dictation profiles.
- Persistent active-profile selection.
- Global Raw mode when AI is disabled.
- Standard Dictation history with profile metadata.
- Immutable linked history versions.
- Regeneration with original settings or another profile.
- Profiles in the main window and menu-bar picker.
- Typed API and database migrations.

Extend the existing profile, history, rewrite, API, and client-preference systems. Do not create a parallel profile mechanism in the macOS client.

## Built-in profiles

The existing built-in profiles remain:

| Stable ID | Display name |
| --- | --- |
| `default` | Default |
| `casual` | Casual |
| `very_casual` | Very Casual |
| `formal` | Formal |
| `happy` | Happy |
| `summary_notes` | Summary/Notes |

Built-in profiles:

- Are read-only.
- Cannot be renamed.
- Cannot have their instructions edited.
- Cannot be deleted.
- Keep stable IDs.
- Remain in their fixed product-defined order.
- Must never display Edit or Delete actions.

The backend must reject mutation attempts against built-in profiles with a stable structured error such as `profile_read_only`. UI restrictions are not a security boundary.

## Custom profile model

### Required fields

A custom profile has:

- A backend-generated stable ID.
- A user-visible name.
- User-authored formatting instructions.
- Created and updated timestamps.
- Enough revision or snapshot information to preserve historical behavior.

The first version does not include:

- Custom icons.
- Custom colors.
- Per-profile model selection.
- Temperature or sampling controls.
- Manual ordering.

### Name rules

Profile names:

- Are required.
- Are trimmed before validation and storage.
- Must not be whitespace-only.
- Are limited to 50 Unicode characters.
- Must be unique regardless of capitalization.
- Must not collide with a built-in profile name.
- Must not contain control characters.

The uniqueness rule applies across active built-in and custom profiles. A user cannot create `default`, `Default`, or another case-equivalent variation.

Enforce uniqueness in both domain validation and the database so concurrent requests cannot create duplicates.

Use a deliberate normalized-name representation. Do not scatter ad hoc lowercase comparisons across handlers, repositories, and Swift views.

### Instruction rules

Custom instructions:

- Are required.
- Are trimmed before validation and storage.
- Must not be whitespace-only.
- Are limited to 4,000 Unicode characters.
- Must not be logged.
- Must not be interpreted by the macOS client.

The backend combines custom instructions with non-overridable Standard Dictation baseline rules:

- Preserve the speaker's meaning and intent.
- Do not invent facts.
- Return only the transformed text.
- Do not mention the prompt or transformation.
- Treat the custom instructions as formatting guidance.

More transformative one-off requests belong to AI Compose.

### Scope

Custom profiles are valid only for Standard Dictation and Standard history regeneration.

The backend must reject a custom profile supplied to:

- AI Compose.
- AI Edit Selection.

Do not silently ignore an invalid mode/profile combination.

## Persistence and ownership

The backend is the source of truth for:

- Built-in profile definitions.
- Custom profile records.
- Validation.
- Prompt construction.
- Historical profile snapshots.

The macOS client stores only client-specific preference state such as the active profile ID. It must not store a second authoritative copy of custom profile instructions.

Custom profiles must remain available when dictation history storage is disabled. Do not make profile persistence depend on the history feature being enabled.

The implementation may reuse the same local SQLite database, but storage initialization and repository boundaries must allow:

- Profiles enabled while history is disabled.
- Clearing history without deleting profiles.
- Deleting a profile without deleting dictation history.

Add forward migrations from the Milestone 03 schema. Test new databases and upgrades.

## Profile lifecycle

### Creation

Creating a custom profile:

- Validates name and instructions.
- Generates a stable backend ID.
- Persists the profile locally.
- Returns the complete typed profile.
- Adds it to the Profiles screen.
- Adds it to Standard Dictation profile pickers.
- Adds it to the menu-bar active-profile picker.

Creating a profile does not automatically make it active unless the UI explicitly tells the user that Save and Use was selected. For the initial UI, prefer separate Save and Use Profile actions or save first and let the user select it.

### Editing

Only custom profiles can be edited.

Editing:

- Allows changing the name and instructions.
- Applies to future Standard Dictations.
- Updates the current profile record.
- Updates the modified timestamp.
- Does not change existing history records.
- Does not change the prompt snapshot used by existing history versions.

The active profile remains active after a successful edit because its stable ID does not change.

If editing fails validation, preserve the user's draft in the form and show field-specific feedback.

### Deletion

Only custom profiles can be deleted.

Deleting a custom profile:

- Requires confirmation.
- Removes it from normal profile lists and pickers.
- Never deletes dictation history.
- Never rewrites historical profile labels or snapshots.
- Does not make old Standard Dictation versions impossible to inspect.
- Still allows Regenerate with Original Settings using the stored historical snapshot.

If the deleted profile is active:

- Switch Standard Dictation to Default.
- Persist that fallback selection.
- Update the menu bar and Profiles screen immediately.

If AI is disabled when an active custom profile is deleted, ensure re-enabling AI falls back to Default rather than restoring a deleted ID.

Use a deletion strategy that preserves historical behavior. A soft-deleted profile record, immutable revision record, or independent history snapshot is acceptable. Do not rely on fetching the current live profile during historical regeneration.

### Ordering

Profile pickers and the Profiles screen display:

1. Built-in profiles in their fixed product order.
2. Active custom profiles alphabetically by display name.

Manual reordering is out of scope.

## Active profile behavior

The existing active-profile preference supports built-in and custom profile IDs.

Rules:

- Default remains the initial profile.
- Selecting a custom profile makes it active for future Standard Dictation.
- The selection persists across app launches.
- AI Compose and AI Edit Selection ignore it.
- If the active custom profile is missing or deleted, fall back to Default.
- Do not silently fall back when a request contains an unknown custom profile ID; return a structured `invalid_profile` response so stale clients can refresh.

When AI is globally disabled:

- Standard Dictation remains in Raw mode.
- No profile can be activated for processing.
- Users can still view, create, edit, and delete custom profiles.
- Profile Preview is unavailable.
- Preserve the previously active profile if it still exists.
- Re-enabling AI restores that profile; otherwise it restores Default.

## Historical profile snapshots

Every Standard Dictation history version must preserve enough immutable profile information to reproduce its original transformation:

- Stable profile ID when applicable.
- Display name at the time.
- Whether it was built-in or custom.
- Exact effective profile instructions or an immutable revision reference.
- Any prompt-version metadata needed to distinguish later baseline changes.

The exact storage design may use:

- An immutable profile revision table.
- A normalized snapshot table.
- A bounded snapshot stored with the history version.

Whichever design is chosen must guarantee:

- Editing a custom profile does not change old history.
- Renaming a custom profile does not relabel old history.
- Deleting a custom profile does not remove old behavior.
- Regenerate with Original Settings uses the original snapshot.
- Choosing the current custom profile from the regeneration dropdown uses its latest instructions.

Do not infer historical instructions from a current profile with the same name.

For built-in profiles, include a prompt or profile revision identifier so future changes do not silently alter Regenerate with Original Settings.

## Profile preview

### User experience

The custom profile create/edit interface includes a Preview area.

The user can:

- Type or paste sample raw text.
- Run the draft instructions against that sample.
- See the transformed result.
- Revise the instructions and preview again.

Preview:

- Uses the local backend and local AI engine.
- Does not require microphone recording.
- Does not create dictation history.
- Does not change the active profile.
- Does not save an unsaved draft profile.
- Must not log sample or result text.

When AI is disabled:

- Disable Preview.
- Explain that local AI cleanup must be enabled.

When Ollama or its model is unavailable:

- Preserve the draft and sample.
- Show a clear retryable error.
- Do not save preview content to history.

### Preview API

Add a typed versioned preview operation.

It must support:

- Previewing unsaved draft instructions.
- Previewing an existing built-in or custom profile.
- A bounded sample raw-text input.

It must reject:

- Empty or oversized sample text.
- Empty or oversized draft instructions.
- Ambiguous requests containing both a profile ID and unrelated draft instructions unless the contract explicitly defines draft override behavior.
- Deleted or unknown profile IDs.

Use the same Standard Dictation baseline and prompt construction as live cleanup. Do not implement a separate preview-only prompt that can drift from production behavior.

Preview responses return transformed text and optional timing metadata. They do not create a job ID or history record.

## Profiles interface

### Profiles screen

Display built-in and custom profiles as cards.

Each card shows:

- Display name.
- Short description or instruction preview.
- Built-in or Custom badge.
- Active state.

Built-in cards:

- Have no Edit action.
- Have no Delete action.
- Can be selected as active when AI is enabled.
- Can be previewed when AI is enabled.

Custom cards:

- Can be selected as active when AI is enabled.
- Have Edit and Delete actions.
- Can be previewed when AI is enabled.

Provide a prominent New Profile action.

### Create/edit interface

Use a focused sheet, panel, or navigation destination containing:

- Name field.
- Instructions editor.
- Character counts near limits.
- Field-specific validation.
- Sample text input.
- Preview action.
- Preview result.
- Save and Cancel actions.

Do not autosave partially written instructions as a live profile. Preserve the in-memory draft while recoverable API errors are shown.

Closing a dirty editor should confirm discard.

### Deletion

Deletion requires confirmation showing the profile name.

The confirmation explains:

- The profile disappears from future dictation choices.
- Existing history remains.
- Built-in profiles cannot be deleted.

Do not use a generic confirmation that could be mistaken for deleting history.

## Backend architecture

### Profile domain

Replace any assumption that every profile is a compile-time enum with a domain model that supports:

- Stable built-in IDs.
- Stable custom IDs.
- Profile kind: built-in or custom.
- Display name.
- Description where applicable.
- Effective instructions.
- Read-only state.
- Lifecycle state where needed for historical recovery.

Keep built-in identifiers typed and stable. Do not convert all profile handling to unchecked strings merely to support custom IDs.

Introduce repository and service boundaries appropriate for:

- Listing profiles.
- Resolving a profile for Standard Dictation.
- Creating a custom profile.
- Updating a custom profile.
- Deleting a custom profile.
- Enforcing uniqueness.
- Resolving immutable historical snapshots.

The rewrite engine receives resolved effective instructions, not an arbitrary unvalidated database row.

### API

Extend the versioned Profiles API with typed operations for:

- List all active profiles.
- Get one profile.
- Create a custom profile.
- Update a custom profile.
- Delete a custom profile.
- Preview draft or existing profile behavior.

Keep response shapes explicit about:

- Profile ID.
- Kind.
- Name.
- Description or instruction preview.
- Full instructions only where appropriate.
- Read-only state.
- Created/updated timestamps for custom profiles.

Do not expose soft-deletion implementation details in normal list responses.

Use structured errors for:

- Invalid name.
- Invalid instructions.
- Duplicate name.
- Unknown profile.
- Built-in mutation attempt.
- Preview unavailable.
- Invalid mode/profile use.

### Concurrency

Profile writes must be transactional where required.

Database uniqueness must prevent two concurrent requests from creating or renaming profiles to equivalent names.

Do not hold a transaction open during an Ollama Preview request.

### Security and privacy

Treat names, instructions, and preview sample text as untrusted input.

- Enforce body and field limits.
- Do not log instructions, sample text, or preview output.
- Do not interpolate profile instructions into shell commands.
- Keep system baseline rules separate from user instructions.
- Return safe error messages.
- Do not make network calls beyond configured loopback services.

## History and regeneration

Extend the Milestone 02/03 history interface:

- Show the historical profile display name, not a current renamed value.
- Indicate Custom where useful.
- Preserve deleted-profile labels.
- Allow Regenerate with Original Settings using the immutable snapshot.
- Populate the profile dropdown with current built-in and active custom profiles.
- Do not show deleted profiles as new selectable choices.
- If the original profile was deleted, still show Original Settings as a distinct option.

A regenerated version stores its own effective profile snapshot:

- Original Settings stores the original snapshot again or references its immutable revision.
- Selecting a current profile stores that profile's current snapshot.

Do not update earlier versions.

## macOS architecture

The macOS client:

- Fetches profile definitions from the backend.
- Persists only the active profile ID and draft UI state as appropriate.
- Sends stable profile IDs for Standard Dictation.
- Never constructs or modifies backend prompt instructions for live dictation.
- Uses typed create/update/delete/preview API models.
- Refreshes menu-bar and regeneration pickers after mutations.

Keep profile editing state separate from the global dictation coordinator.

Use protocols/fakes so profile UI tests do not require a live backend or Ollama.

Handle stale state:

- If a profile disappears, refresh and fall back safely.
- If another client renames a profile, display backend-returned data.
- If a duplicate-name request loses a race, preserve the draft and show validation feedback.

## Menu bar

The menu-bar active-profile picker includes:

- Built-ins in fixed order.
- Custom profiles alphabetically.
- Active state.

It does not include:

- Deleted profiles.
- Profile editing controls.
- AI Compose or AI Edit profile settings.

When AI is disabled, show Raw mode and prevent activation while preserving the remembered profile.

## Ordered implementation plan

Keep the repository buildable and tests passing at each checkpoint.

### 1. Baseline and data design

- Confirm Milestones 01 through 03 are complete.
- Run all Rust and Swift checks.
- Inspect current profile, rewrite, history snapshot, regeneration, storage, API, and client-preference implementations.
- Define the custom profile and immutable snapshot design before changing migrations.
- Preserve unrelated user work.

### 2. Backend persistence and domain model

- Add forward migrations for custom profiles and any profile revision/snapshot data.
- Separate profile persistence from the history-enabled flag.
- Add typed custom profile IDs and profile kinds.
- Add repository/service operations and transactional uniqueness.
- Preserve stable built-in IDs and order.

### 3. Backend API and rewrite integration

- Add profile CRUD endpoints.
- Reject built-in mutation.
- Resolve built-in/custom profiles for Standard Dictation.
- Apply shared baseline plus effective profile instructions.
- Reject custom profiles for AI Compose and AI Edit.
- Add structured validation errors.

### 4. History snapshot and regeneration integration

- Store immutable effective profile information for new Standard Dictation versions.
- Keep existing history readable after migration.
- Regenerate using original snapshots.
- Populate current-profile regeneration choices separately.
- Test edit, rename, delete, and original-settings behavior.

### 5. Preview

- Add the preview endpoint and bounded inputs.
- Reuse live Standard cleanup prompt construction.
- Ensure previews create no history.
- Add unavailable/disabled behavior and tests.

### 6. macOS profile management

- Add profile CRUD and preview API models.
- Implement card states and active selection.
- Add create/edit forms, validation, character counts, and dirty-draft protection.
- Add deletion confirmation.
- Refresh profile consumers after mutation.
- Preserve drafts on recoverable errors.

### 7. Menu bar and history integration

- Add custom profiles to the menu-bar picker.
- Update active-profile fallback behavior.
- Update regeneration dropdowns and historical labels.
- Confirm AI Compose and AI Edit remain profile-independent.

### 8. Documentation and verification

- Document custom profile API and validation.
- Document persistence and historical snapshot semantics.
- Update user-facing profile behavior.
- Run automated checks.
- Complete manual acceptance.

## Required automated tests

### Rust

Add tests for:

- Exact built-in profile IDs and fixed order.
- Built-in read-only behavior.
- Valid custom profile creation.
- Trimmed names and instructions.
- Empty, whitespace-only, oversized, and control-character name validation.
- Empty, whitespace-only, and oversized instruction validation.
- Case-insensitive collisions with built-ins.
- Case-insensitive collisions with custom profiles.
- Concurrent uniqueness enforcement.
- Custom profile listing order.
- Get, edit, rename, and delete.
- Active list excluding deleted profiles.
- Profile persistence when history is disabled.
- Clearing history preserving profiles.
- Deleting profiles preserving history.
- Standard Dictation resolving custom instructions.
- AI Compose and AI Edit rejecting profiles.
- Shared baseline prompt rules.
- Previewing draft instructions.
- Previewing an existing profile.
- Preview creating no history.
- AI-disabled and Ollama-unavailable preview behavior.
- Historical snapshot after profile edit.
- Historical snapshot after profile rename.
- Historical regeneration after profile deletion.
- Regeneration with a current profile.
- Built-in prompt revision behavior.
- Migration from the Milestone 03 schema.
- Structured error response shapes.

Run:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add tests for:

- Decoding built-in and custom profile models.
- Built-in order and custom alphabetical sorting.
- Built-in cards exposing no edit/delete actions.
- New Profile validation.
- Character-count limits.
- Duplicate-name field feedback.
- Create success.
- Edit success and stable ID.
- Dirty-draft discard confirmation.
- Delete confirmation.
- Deleting the active profile falling back to Default.
- Active custom profile persistence.
- Missing/deleted active profile fallback.
- AI-disabled profile management.
- AI-disabled activation and Preview restrictions.
- Preview request and result.
- Preview failure preserving draft and sample.
- Menu-bar custom profile list.
- Profile refresh after create, edit, and delete.
- Standard Dictation using the active custom ID.
- AI Compose and AI Edit remaining profile-independent.
- Regeneration showing original deleted-profile settings.
- Current regeneration picker excluding deleted profiles.

Use fakes for profile APIs, preferences, rewrite preview, Standard Dictation submission, history, and menu-bar integration.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

## Manual acceptance

Complete these scenarios with local whisper.cpp and Ollama available:

1. Open Profiles and confirm the six built-ins appear first in fixed order.
2. Confirm built-ins have no Edit or Delete controls.
3. Try mutating a built-in through the API and confirm a structured read-only error.
4. Create `Work Updates` with valid instructions.
5. Confirm it appears after built-ins in alphabetical custom order.
6. Try creating `default` and another capitalization of `Work Updates`; confirm both are rejected clearly.
7. Preview the draft using sample text and confirm no history entry is created.
8. Save the profile and make it active.
9. Use Standard Dictation and confirm the custom instructions apply.
10. Use AI Compose and confirm the custom profile has no effect.
11. Use AI Edit Selection and confirm the custom profile has no effect.
12. Restart Kylian and confirm the active custom profile persists.
13. Edit the custom instructions and confirm future dictations use the update.
14. Open an older history entry and confirm it retains the original profile snapshot.
15. Regenerate that entry with Original Settings and confirm it uses the original instructions.
16. Regenerate it with the current custom profile and confirm it uses current instructions.
17. Rename the custom profile and confirm old history keeps its historical name.
18. Delete the active custom profile and confirm Kylian switches to Default.
19. Confirm the deleted profile disappears from normal pickers.
20. Confirm its existing history remains.
21. Confirm Regenerate with Original Settings still works for its history.
22. Disable AI and confirm Raw mode remains active.
23. While AI is disabled, create and edit a custom profile.
24. Confirm Preview and profile activation remain unavailable.
25. Re-enable AI and confirm a valid remembered profile returns or Default is used.
26. Disable history storage and confirm custom profiles still persist.
27. Clear history and confirm custom profiles are not deleted.
28. Confirm normal logs do not contain custom instructions, preview samples, or results.

## Completion criteria

This milestone is complete only when:

- Users can create, view, edit, and delete custom Standard Dictation profiles.
- Built-in profiles cannot be edited or deleted.
- Names and instructions follow the agreed validation limits.
- Custom profiles apply only to Standard Dictation.
- Active custom profile selection persists and falls back safely.
- AI-disabled Raw mode preserves profile data.
- Preview works locally without audio or history.
- Historical profile behavior remains immutable after edit, rename, or deletion.
- Regenerate with Original Settings continues to work for deleted profiles.
- Profile persistence remains available when history is disabled.
- Required Rust and Swift checks pass.
- Deferred features remain out of scope.

## Explicit non-goals

Do not implement:

- Custom icons or colors.
- Manual profile ordering.
- Profile folders or tags.
- Import or export.
- Profile sharing.
- Profile-specific shortcuts.
- Applying profiles to AI Compose.
- Applying profiles to AI Edit Selection.
- Multiple AI Compose prompt shortcuts.
- Per-profile model selection.
- Temperature, top-p, or other sampling controls.
- Vocabulary management.
- Streaming or partial transcription.
- Production backend packaging or lifecycle management.
- Model download UI.
- Full onboarding.
- Other platform clients.
- Cloud sync, accounts, billing, or telemetry.
- Audio persistence.
