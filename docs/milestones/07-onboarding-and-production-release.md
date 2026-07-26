# Milestone 07: Onboarding and Production Release

## Purpose

Turn the managed development application from Milestone 06 into a trustworthy
Kylian release that a new user can download from GitHub, install, configure,
update, and use without opening Terminal.

Core outcome:

> An Apple Silicon user on macOS 14 or newer can download a signed and
> notarized Kylian DMG from GitHub Releases, drag Kylian into Applications,
> complete a resumable first-run setup, perform a real dictation, and receive
> future stable updates through the app.

This milestone owns:

- Final first-run onboarding.
- Production application identity and packaging.
- Developer ID signing and Apple notarization.
- GitHub Releases distribution.
- Sparkle 2 application updates.
- Launch-at-login behavior.
- Safe migration from legacy development data.
- User-facing reset, uninstall, support, and release diagnostics.
- Production release automation and validation.

It does not change the product's local-first processing model. Speech
recognition and optional rewriting still run through the local components
established in Milestone 06.

## Preconditions

Do not begin this milestone until Milestones 01 through 06 are complete and
their automated and manual checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)
- [`02-ai-compose-and-history-regeneration.md`](02-ai-compose-and-history-regeneration.md)
- [`03-ai-edit-selection.md`](03-ai-edit-selection.md)
- [`04-custom-profiles.md`](04-custom-profiles.md)
- [`05-vocabulary.md`](05-vocabulary.md)
- [`06-managed-local-engine.md`](06-managed-local-engine.md)

The application must already provide:

- Standard Dictation, AI Compose, and AI Edit Selection.
- History and regeneration.
- Built-in and custom profiles.
- Vocabulary hints.
- A managed, authenticated, loopback Rust backend.
- Bundled whisper.cpp and reviewed FFmpeg helpers.
- Curated speech-model downloads.
- An optional Kylian-managed Ollama instance and AI-model downloads.
- Local Engine settings and privacy-safe diagnostics.
- A development app-bundle assembly workflow.

Before creating the first production artifact, the project owner must also
provide or confirm:

- A stable reverse-DNS application bundle identifier.
- The Apple Developer Team used for Developer ID signing.
- The permanent GitHub owner and repository used for releases.
- The permanent HTTPS Sparkle appcast URL.
- The production application name `Kylian`.
- The initial public version and monotonically increasing build number.

Do not invent a production bundle identifier, Team ID, signing identity,
repository, or feed URL. These values become part of the application's update
and permission identity and must remain stable after release.

## Authoritative distribution model

Use the supported direct-distribution path:

- [Developer ID](https://developer.apple.com/developer-id/) for application
  signing outside the Mac App Store.
- Apple's current
  [notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
  using `notarytool`.
- [GitHub Releases](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)
  for immutable public release assets.
- [Sparkle 2](https://sparkle-project.org/documentation/) for in-app application
  updates.
- Sparkle's
  [publishing workflow](https://sparkle-project.org/documentation/publishing/)
  for the signed update archive and appcast.

Pin the major Sparkle version and use a reviewed exact dependency version for a
release. Do not copy an updater implementation into the project.

The updater and release downloads must not require a GitHub account or
authentication token. If the source repository is not publicly readable, use
a dedicated public GitHub release/feed repository rather than shipping GitHub
credentials in Kylian.

## Supported release

Milestone 07 supports exactly:

- Apple Silicon (`arm64`).
- macOS 14 or newer.
- One stable application-update channel.
- Direct download from GitHub.
- Drag-and-drop installation from a DMG.

Every executable in the production application must run natively as `arm64`,
including:

- The Kylian application executable.
- The Rust backend helper.
- `whisper-cli`.
- FFmpeg.
- Any additional executable helper introduced during implementation.

Do not rely on Rosetta. Fail packaging if an executable is missing an `arm64`
slice or unexpectedly contains an unsupported architecture.

Set and verify the minimum macOS version consistently in:

- Swift build settings.
- The application property list.
- Bundled helpers where applicable.
- Sparkle appcast entries.
- GitHub release notes.
- User-facing system requirements.

The initial minimum is macOS 14. An update must not be offered to a system that
does not meet that update's declared minimum version.

## Stable application identity

Production identity includes:

- Bundle identifier.
- Display name.
- Executable name.
- Developer Team ID.
- Code-signing requirement.
- Sparkle public key.
- Sparkle appcast URL.
- Application Support location.
- Login-item registration identity.
- URL destinations for releases, issues, and documentation.

Keep non-secret identity values in one reviewed configuration source and
validate their agreement during packaging.

Do not:

- Use the old `LocalDictationTester` product identity in a release.
- Change the bundle identifier between ordinary releases.
- Generate a different signing identity per build.
- point a release build at a developer or localhost update feed.
- Allow users to edit the update-feed URL in production.
- Include a private signing or notarization key in the repository or app
  bundle.

Debug builds may use a clearly separate identity and feed behavior. A debug
installation must not replace, update, or inherit macOS permissions from the
production application accidentally.

## Production bundle

Build on the managed bundle layout established in Milestone 06.

The application bundle contains:

- Native Swift application code.
- The managed Rust backend.
- Reviewed `whisper-cli` and FFmpeg binaries.
- Compatibility and integrity manifests.
- Curated model metadata.
- Required application resources.
- Sparkle.
- Kylian license information.
- Third-Party Notices.

The application bundle does not contain:

- Speech-model weights.
- AI-model weights.
- Ollama.
- User history or settings.
- Development configuration.
- Signing credentials.
- Notarization credentials.
- Sparkle private keys.
- Developer-only recording controls.

Downloaded models and mutable application data remain in the Kylian-managed
Application Support locations established in Milestone 06. Replacing the app
bundle during installation or update must not replace or delete those
directories.

## Code signing and hardened runtime

### Signing order

Sign nested code from the inside out.

At minimum:

1. Sign executable helpers and nested frameworks.
2. Sign Sparkle components using its documented requirements.
3. Sign the completed Kylian application bundle.
4. Verify the sealed application before packaging.
5. Sign the final disk image where required by the chosen packaging workflow.

Use a `Developer ID Application` identity belonging to the confirmed Team ID.
Enable the hardened runtime.

All nested code must satisfy the application's designated requirement and
production signing policy. Do not ad hoc sign a helper inside an otherwise
production-signed release.

### Entitlements

Use the narrowest entitlements compatible with:

- Microphone capture.
- Accessibility-based text insertion.
- Global shortcut behavior.
- Child-process supervision.
- Local loopback communication.
- Sparkle's documented updater architecture.

Do not add broad file, network, automation, or debugger entitlements merely to
make signing pass.

Keep entitlements checked in and reviewable. Separate app and helper
entitlements when their responsibilities differ.

The application property list must contain accurate, calm microphone usage
text. Do not claim that Kylian needs access it does not use.

### Verification

The packaging workflow must run strict code-signing checks against:

- Every nested executable and framework.
- The completed app bundle.
- The app copied back out of the final DMG.
- The app extracted from the Sparkle update archive.

Verification must confirm:

- Expected Team ID.
- Expected bundle identifier.
- Hardened runtime.
- No unsigned nested code.
- No unsealed resource modifications.
- Native `arm64` architecture.
- macOS 14 minimum deployment target.

## Notarization

Use `xcrun notarytool`; do not add a legacy `altool` path.

The production workflow must:

1. Assemble and sign the final application.
2. Submit the appropriate signed archive to Apple's notarization service.
3. Wait for a terminal notarization result.
4. Fail on rejection or an unknown result.
5. Preserve the submission identifier in private workflow logs.
6. Retrieve and retain the notarization log for a failed release.
7. Staple and validate the notarization ticket on the application.
8. Build, sign, notarize, staple, and validate the distributable DMG as
   required by the selected Apple workflow.
9. Build the Sparkle archive from the same verified application state.

Never publish an artifact while notarization is still pending.

Do not expose signing credentials, notarization credentials, full certificate
material, or sensitive Apple response data in public workflow artifacts.

The release is not complete merely because Apple's service accepted the
upload. Validate the stapled result offline on a clean test machine.

## DMG installation experience

The GitHub-facing installer is a signed and notarized DMG.

Opening it shows:

- Kylian.
- A visible Applications-folder shortcut.
- A simple instruction to drag Kylian into Applications.

Keep the DMG intentionally simple. Do not add a custom installer, privileged
helper, or package script.

The DMG includes or exposes:

- Kylian's license.
- Third-Party Notices.
- A link to release notes or documentation where appropriate.

The application must run from `/Applications` without:

- Terminal commands.
- Manually starting the backend.
- Homebrew.
- A separately installed whisper.cpp or FFmpeg.
- Removing quarantine attributes.
- Disabling Gatekeeper.

Do not instruct users to bypass macOS security warnings. A Gatekeeper or
notarization failure is a release blocker.

## GitHub release contents

Each stable GitHub Release contains:

- The signed and notarized Apple Silicon DMG.
- The signed Sparkle update archive.
- The versioned Sparkle appcast-entry metadata used for that release.
- Release notes.
- SHA-256 checksums for downloadable artifacts.
- Machine-readable build/release metadata where useful.

The published release description clearly states:

- Version and build.
- Apple Silicon requirement.
- macOS 14 minimum.
- Important user-visible changes.
- Any known limitations.
- A link to installation or support documentation.

The appcast is served from a permanent HTTPS URL controlled through the
project's GitHub hosting. The appcast may reference immutable GitHub Release
assets, but its URL must not change for every release.

Do not publish mutable `latest.zip` artifacts as the source of update
integrity. Each published archive has a versioned, immutable filename.

## Versioning and release channels

Use semantic public versions such as:

```text
1.0.0
1.1.0
1.1.1
```

Use Git tags such as:

```text
v1.0.0
v1.1.0
v1.1.1
```

Each release also has a monotonically increasing numeric macOS build number.
Sparkle version comparison must use the monotonically increasing build value
where appropriate.

Requirements:

- Tag, app version, app build, release title, archive metadata, and appcast
  entry agree.
- A public version/build pair is never reused.
- A published asset is never replaced in place.
- A fix receives a new patch version and higher build number.
- Milestone 07 has one stable update channel only.

Do not introduce beta, nightly, canary, or per-user channels.

## Sparkle update behavior

### User-visible policy

The default update settings are:

- Automatically check for application updates: on.
- Automatically download an available application update: on.
- Ask before installing and relaunching: always.

Expose both automatic checking and automatic downloading in Settings. Provide
`Check for Updates…` as a manual action.

An update may download in the background, but Kylian must not:

- Install without confirmation.
- Force a relaunch.
- Interrupt an active recording.
- Interrupt transcription, rewriting, regeneration, or text delivery.
- Quit a managed process while an active operation still depends on it.

If the user approves installation during active work, wait for a safe idle
point or explain that the update can be installed after the operation.

The install prompt provides:

- Version.
- Release notes.
- Install and Relaunch.
- Later.

### Integrity

Use Sparkle's current EdDSA signing workflow.

- Store the Sparkle private key only in the protected release environment.
- Embed only the public key in the application.
- Sign every update archive.
- Generate the appcast using reviewed Sparkle tooling.
- Serve the appcast over HTTPS.
- Retain Apple code-signing validation in addition to Sparkle archive
  validation.

Kylian accepts only an update that preserves the expected:

- Bundle identifier.
- Developer Team/code-signing identity.
- Sparkle signature.
- Version progression.
- Supported architecture.
- Minimum system compatibility.

Do not implement a bypass for a failed update signature.

### Feed publication order

Publishing an appcast entry makes a release visible to installed applications.
Therefore:

1. Build and validate all artifacts.
2. Create a draft GitHub Release.
3. Upload all final assets to the draft.
4. Complete human release review.
5. Manually publish the GitHub Release.
6. Publish the appcast entry only after the release and referenced assets are
   publicly readable.
7. Fetch the public appcast and archive from a clean environment and verify
   them again.

Never point the appcast at draft, missing, temporary, or authentication-gated
assets.

### Failure and recovery

If update discovery, download, signature verification, or installation fails:

- Keep the currently installed app working.
- Keep user data and models unchanged.
- Show a calm retry action.
- Offer the corresponding GitHub Release page.
- Avoid repeated foreground alerts.
- Record only privacy-safe diagnostic information.

A partially downloaded update is not executable. Clean it up through Sparkle's
supported lifecycle.

If a release is found to be defective:

- Remove it from the update feed.
- Do not replace its existing assets.
- Do not automatically downgrade users who installed it.
- Publish a higher patch version/build.

An appcast entry must declare its minimum supported macOS version. Incompatible
updates are not offered.

Application updates do not silently:

- Change the active speech or AI model.
- Download a model.
- Install Ollama.
- Delete history.
- Reset privacy settings.

## First-run onboarding

### Presentation

Onboarding is a focused, native SwiftUI flow. It must:

- Explain why each required action exists.
- Show progress through the setup.
- Allow Back where returning is safe.
- Persist completed work.
- Resume after the app quits or a download is interrupted.
- Re-evaluate real system state rather than trusting stale completion flags.
- Keep error language calm and actionable.
- Avoid a single giant settings form.

Use a dedicated onboarding coordinator/state model. Do not place permission,
download, process, shortcut, login-item, or updater behavior directly in
SwiftUI views.

Use protocols and fakes for:

- Permission state.
- Speech-model state and downloading.
- Ollama detection and lifecycle.
- AI-model state and downloading.
- Shortcut registration.
- Launch-at-login registration.
- Update preferences.
- Data import.
- Practice dictation.

The onboarding state schema must be versioned so future releases can add
repair or informational steps without corrupting earlier completion.

### Exact step order

Use this order:

1. Welcome and local-privacy explanation.
2. History and privacy defaults.
3. Microphone permission, then optional Accessibility permission.
4. Speech-model selection and download.
5. Optional Ollama and local AI setup.
6. Shortcut configuration.
7. Launch-at-login and application-update preferences.
8. Practice dictation with the available profile dropdown visible.
9. Ready.

Do not reorder expensive downloads ahead of explaining privacy and requesting
the required microphone permission.

### Completion gates

Onboarding can finish only when:

- Microphone permission is granted.
- One compatible speech model is installed, verified, and active.
- The managed backend and transcription capability can become ready.
- Shortcut configuration is valid.

These remain skippable:

- Accessibility permission.
- Ollama installation.
- AI-model download.
- Practice dictation.

If a required step is incomplete, the user may quit Kylian. The next launch
returns to the unresolved step without repeating completed downloads or
already granted permission requests.

Do not falsely mark a step complete because the user clicked a button. Verify
the resulting permission, model, service, or registration state.

## Onboarding step requirements

### 1. Welcome and local privacy

Explain in plain language:

- Speech and optional AI processing run locally.
- Recorded audio is used for the current request and never stored.
- History and settings stay on the Mac.
- No telemetry or automatic crash upload exists.
- Kylian contacts the internet for user-requested model downloads and
  application update checks.
- Ollama is optional and installed separately.

Do not imply that Kylian never uses the network. Downloads and GitHub-hosted
updates are network activity even though dictation processing is local.

### 2. History and privacy defaults

Show the two previously agreed settings:

- Save raw transcripts in local history: on by default.
- Save selected text used by AI Edit in local history: on by default.

The user can change either setting before continuing. The same controls remain
available in Settings.

Explain:

- What each setting stores.
- That it supports later recovery and regeneration.
- That audio is not stored.
- That history can be deleted.

Apply the selected values before the practice dictation or any other operation
that could write history.

### 3. Permissions

#### Microphone

Microphone permission is required.

Before presenting the macOS prompt:

- Explain that it is used only to capture dictation.
- Explain that audio is not kept.
- Present a clear Continue action.

If denied or restricted:

- Do not repeatedly trigger the system prompt.
- Show the actual state.
- Provide Open System Settings.
- Recheck when the application becomes active.
- Keep onboarding incomplete until access is granted.

#### Accessibility

Accessibility permission is recommended but skippable.

Explain that it enables Kylian to insert or replace text in the active
application. If skipped or denied:

- Dictation remains available.
- Successful output uses the clipboard fallback.
- The user sees the existing calm clipboard message.
- Settings continues to show how to grant access later.

Do not describe missing Accessibility access as a fatal transcription error.

Do not request unrelated permissions.

### 4. Speech model

Kylian requires one speech model before onboarding can finish.

The screen:

- Preselects the recommended Balanced model.
- Shows Fast, Balanced, and Accurate alternatives.
- Distinguishes English-only and multilingual choices.
- Shows download size and required free space.
- Requires explicit Download action.
- Uses the verified downloader from Milestone 06.
- Shows progress, cancellation, retry, and validation.

No speech model is bundled in the DMG and no speech model download starts
before user confirmation.

If the user goes offline:

- Preserve completed setup.
- Explain that a model download requires a connection.
- Allow retry later.
- Do not offer an unverified manual model file.

### 5. Optional local AI

Offer:

- `Set Up Local AI`.
- `Not Now`.

If Ollama is missing:

- Explain what it enables.
- Open the official Ollama installation destination only after user action.
- Detect the supported installation when the user returns.
- Do not install it silently.

If the user continues:

- Start the dedicated Kylian-managed Ollama instance.
- Show the recommended curated AI model.
- Require explicit confirmation before downloading it.
- Show progress and recovery through the manager from Milestone 06.
- Confirm AI readiness before marking setup complete.

If the user chooses Not Now:

- Standard Raw dictation remains available.
- AI cleanup profiles are unavailable.
- AI Compose is unavailable.
- AI Edit Selection is unavailable.
- Custom Profile Preview is unavailable.
- AI shortcuts remain visible later but clearly unavailable.

The user can complete Local AI setup later from Local Engine settings.

### 6. Shortcuts

Show the three defaults:

- Standard Dictation — `Control + Option + Space`.
- AI Compose — `Control + Option + Command + Space`.
- AI Edit Selection — `Control + Option + Shift + Space`.

Allow each shortcut to be changed.

Requirements:

- Detect conflicts among Kylian shortcuts.
- Detect registration failure or known system conflicts where the platform
  exposes them.
- Do not continue with an internally duplicated shortcut.
- Explain how to retry or choose another combination.
- Preserve the shortcut behavior and minimum hold-duration rules from earlier
  milestones.

If Local AI is not ready:

- Keep Compose and Edit shortcuts visible.
- Mark them unavailable.
- Do not register an action that can only fail.
- Make the path to Local AI setup obvious.

### 7. Startup and updates

Show:

- `Launch Kylian at login` — on by default.
- `Automatically check for updates` — on by default.
- `Automatically download updates` — on by default.
- A clear statement that Kylian asks before installation and relaunch.

Register launch at login using the supported macOS application login-item API.
Do not create an ad hoc user LaunchAgent.

The preference is user-controlled and remains available in Settings.

#### Interaction with Ollama

There is no separate Ollama login item created by Kylian.

At login:

1. macOS launches Kylian if `Launch Kylian at login` is enabled.
2. Kylian evaluates `Launch Ollama with Kylian`.
3. If enabled, Kylian starts its dedicated managed Ollama instance.
4. Otherwise, Ollama remains stopped.

The same Ollama rule applies when the user opens Kylian manually.

Therefore:

- Enabling both toggles starts Kylian and its managed Ollama at login.
- Disabling Kylian launch at login means Kylian cannot start Ollama at login.
- Kylian never installs a standalone Ollama login item.
- Kylian never starts or stops the user's shared Ollama server.

Keep the Milestone 06 `Quit Ollama when Kylian quits` preference independent
and default off.

### 8. Practice dictation

Show:

- A safe practice text field.
- A profile dropdown.
- A short instruction to hold and release the configured Standard Dictation
  shortcut.
- Skip.

The profile dropdown shows only currently available choices:

- If Local AI is ready, show the Standard Dictation profiles.
- If Local AI is unavailable, show Raw only.

There is no microphone or Record button in a production onboarding build.
Recording starts only through the configured global shortcut.

The practice action uses the real production pipeline:

- Global shortcut.
- Audio capture.
- Managed backend.
- Active speech model.
- Selected profile or Raw mode.
- History settings.
- Accessibility insertion or clipboard fallback.

Do not bypass Accessibility by injecting directly into the practice field. If
Accessibility is unavailable, explain that the result was copied and let the
user paste it into the field.

The practice dictation is a real dictation and follows the selected history
preferences. Do not secretly suppress or force its history record.

The step is successful when the actual pipeline produces usable output,
whether delivered through insertion or the documented clipboard fallback.

### 9. Ready

Summarize:

- Active speech model.
- AI availability.
- Standard Dictation shortcut.
- Compose and Edit shortcut availability.
- Accessibility insertion or clipboard-fallback state.
- Launch-at-login state.
- Update state.

Provide:

- Finish.
- Open Settings.
- A concise reminder that Kylian remains available from the menu bar.

Finishing records the versioned onboarding completion state.

## Returning users and repair onboarding

Do not force completed users through ordinary onboarding after an application
update.

Use Sparkle release notes for update information. Put new optional setup in
Settings.

Automatically reopen a focused repair/setup flow only when a required
capability is genuinely unusable, such as:

- No compatible speech model is installed.
- Microphone permission was revoked.
- Required bundled engine validation fails.
- A data migration cannot safely complete.

Do not reset unrelated preferences or replay informational screens merely
because the onboarding schema version changed.

Settings includes `Run Onboarding Again`.

Running onboarding again:

- Does not delete data.
- Does not reset settings to defaults.
- Does not redownload installed models.
- Reuses current permission and engine state.
- Lets the user review or change the same choices.

## Legacy development-data import

Milestone 06 explicitly leaves legacy development data in place. Milestone 07
provides a one-time, explicit import.

Detect recognized earlier locations, including the former
`local-dictation` paths, before creating meaningful user content in the new
production store.

When recognized data exists:

- Show what was found.
- Offer `Import Existing Local Data`.
- Offer `Start Fresh`.
- Explain that the original remains untouched as a backup.

Do not silently move or delete legacy data.

### Import safety

The importer:

- Runs before normal onboarding writes user content.
- Reads only recognized schemas and file types.
- Uses typed decoding and database migrations.
- Copies into a staging destination.
- Validates the staged result.
- Atomically adopts the validated result.
- Leaves the original directory intact.
- Rolls back the new destination on failure.
- Reports a calm error without exposing content.

Import only recognized Kylian data:

- History and version relationships.
- Custom profiles and immutable profile snapshots.
- Vocabulary.
- Relevant privacy and shortcut preferences.
- Compatible managed model files after current checksum validation.

Do not import:

- Temporary audio.
- Stale authentication tokens.
- Developer backend ports.
- Development update feeds.
- External executable paths.
- Old helper binaries.
- Unrecognized files.

If both the legacy store and production store already contain meaningful user
data, do not overwrite either and do not attempt an unreviewed merge. Explain
the conflict, preserve both locations, and provide Reveal in Finder and Copy
Diagnostics. A general cross-store merge tool is out of scope.

Choosing Start Fresh:

- Creates the new Kylian store.
- Leaves the legacy store untouched.
- Does not ask again automatically after onboarding completes.

## Data safety across updates

An application update replaces the signed application bundle only.

It preserves:

- History.
- Raw transcripts and processing versions.
- Selected-text history according to the existing setting.
- Built-in/custom profile state and historical snapshots.
- Vocabulary.
- Shortcuts.
- Privacy preferences.
- Launch preferences.
- Downloaded speech models.
- Kylian-managed AI models.
- Onboarding completion.

For a database schema update:

- Use a new forward migration.
- Create a recoverable backup before migration.
- Apply the migration transactionally.
- Verify the resulting schema.
- Keep the current application available if migration can be rolled back
  safely.
- Never rewrite an old migration only for new installations.

If a downloaded model becomes incompatible with a new engine:

- Do not delete it silently.
- Do not select a different model silently.
- Mark it incompatible.
- Explain the required replacement or redownload.
- Keep user history and settings intact.

An update failure must not mutate the database or model stores merely because
the new app was downloaded.

## Delete All Kylian Data

Settings provides a destructive `Delete All Kylian Data` action.

Before deletion:

- Show an explicit confirmation.
- List the categories that will be removed.
- State that the operation cannot be undone.
- Clarify that the Kylian application itself and separately installed Ollama
  application are not removed.

After confirmation:

1. Cancel active operations safely.
2. Disable Kylian launch at login.
3. Stop the owned backend.
4. Stop a Kylian-owned Ollama process regardless of the ordinary quit
   preference because its managed store is about to be deleted.
5. Close databases and file handles.
6. Delete only validated Kylian-managed paths.
7. Clear Kylian preferences and onboarding completion.
8. Return to first-run onboarding or quit cleanly.

Remove:

- Local history.
- Custom profiles.
- Vocabulary.
- Preferences.
- Downloaded speech models.
- Kylian-managed Ollama models.
- Managed engine configuration.
- Bounded Kylian diagnostics/logs.

Do not remove:

- The Ollama application.
- The user's shared Ollama models.
- An unowned Ollama process.
- Files outside validated Kylian-managed directories.
- A legacy development-data backup left by import.

Protect path deletion against symlinks, traversal, unresolved variables, and
unexpected mount points. Do not promise secure erasure.

Document that dragging Kylian to the Trash does not automatically execute data
cleanup. Users who want local data removed should use the in-app action before
removing the application, or follow an exact documented manual procedure.

## Support and privacy-safe diagnostics

Provide:

- `Copy Diagnostics`.
- `Open GitHub Issues`.
- A link to the current GitHub Release.
- Version and build information.
- Access to Third-Party Notices.

Open GitHub Issues only after explicit user action. Do not automatically:

- Create an issue.
- Upload a log.
- Attach diagnostics.
- Include clipboard contents.
- Include history.

Copied diagnostics may contain:

- Kylian version/build.
- macOS version and architecture.
- Backend/API/helper versions.
- Code-signing/notarization status where locally inspectable.
- Engine and model identifiers/states.
- Permission states, not protected content.
- Safe process exit codes.
- Safe update error codes.
- Managed paths and disk-space state where useful.

They must exclude:

- Audio.
- Raw or final transcripts.
- Selected text.
- Profile instructions.
- Vocabulary entries.
- Clipboard contents.
- Authentication tokens.
- Ollama prompts or responses.
- Signing/notarization credentials.
- Sparkle private material.

Show enough context for the user to understand what will be copied. Nothing is
uploaded automatically.

Do not add analytics, telemetry, or automatic crash reporting.

## Licensing and notices

Production distribution is blocked until the bundled dependency review from
Milestone 06 is complete and accepted by the project owner.

Maintain a machine-readable inventory for every bundled third-party binary or
framework:

- Name.
- Exact version or source revision.
- Source URL.
- License.
- Build configuration where relevant.
- Required attribution or source-offer information.
- Corresponding notice location.

Generate a human-readable Third-Party Notices artifact and include it:

- In the application bundle.
- In an accessible About/Settings destination.
- In the distributable package or accompanying release materials as required.

The release workflow fails when:

- A bundled component is absent from the inventory.
- A required notice is missing.
- The recorded component version differs from the packaged manifest.
- The reviewed FFmpeg build configuration differs from the packaged binary.

Do not treat this milestone document as legal advice. Escalate unresolved
redistribution questions before publishing.

## GitHub Actions release workflow

### Security boundary

Use a protected GitHub release environment for:

- Developer ID certificate material and its import password.
- Apple notarization credentials.
- Sparkle EdDSA private key.
- Any narrowly scoped credential required to publish the appcast.

Requirements:

- Secrets never enter pull-request builds from forks.
- Secrets never appear in command output.
- Secret files use temporary locations and restrictive permissions.
- Temporary keychains and secret files are removed after the job.
- Publish permissions use least-privilege GitHub tokens.
- The protected environment requires intentional release approval.

Unsigned pull-request and branch builds remain possible for testing. They must
be labeled and must not be presented as production releases.

### Tag-driven draft

Pushing a stable semantic version tag starts the release workflow.

The workflow:

1. Checks out the exact tagged commit.
2. Confirms the tree, tag, app version, and build metadata agree.
3. Uses pinned/reviewed Swift, Rust, Sparkle, whisper.cpp, and FFmpeg inputs.
4. Runs all required Rust and Swift checks.
5. Builds the optimized `arm64` backend and macOS application.
6. Assembles the production bundle.
7. Validates helper manifests and Third-Party Notices.
8. Signs nested code and the application.
9. Verifies code signing and architecture.
10. Notarizes and staples the application.
11. Creates, signs, notarizes, staples, and validates the DMG.
12. Produces the Sparkle update archive from the same verified app.
13. Adds the Sparkle EdDSA signature.
14. Computes SHA-256 checksums.
15. Generates release metadata and draft release notes.
16. Creates a draft GitHub Release and uploads final artifacts.

The workflow does not publish the release automatically.

The project owner reviews:

- Version/build.
- Release notes.
- Test results.
- Architecture and minimum OS.
- Code-signing identity.
- Notarization.
- Third-party notices.
- Checksums.
- DMG behavior.
- Sparkle signature and feed candidate.

Only then does the owner manually publish the GitHub Release.

### Appcast publication

Use a separate workflow or protected phase triggered by the published release.

It:

- Resolves the immutable published assets.
- Generates or updates the stable appcast.
- Preserves valid earlier stable entries needed by existing users.
- Declares minimum macOS compatibility.
- Uses versioned HTTPS asset URLs.
- Publishes the appcast to the permanent GitHub-hosted destination.
- Downloads the public appcast and archive again.
- Verifies the archive's Sparkle signature, Apple signature, version, and
  availability.

Do not update the appcast when the release remains a draft.

### Release immutability

After publication:

- Do not overwrite an asset.
- Do not move a tag.
- Do not reuse a version/build.
- Do not regenerate an archive under the same public filename.

If a release must be withdrawn, remove its appcast entry and publish a new
higher patch release. Retain enough private release records to audit what was
published.

## Development and release separation

Keep development fast without weakening production:

- `scripts/dev.sh` continues to support the managed development bundle.
- Local debug builds may be unsigned or ad hoc signed.
- A local packaging command may assemble a release-shaped bundle without
  publishing it.
- A release validation command performs all non-secret checks locally.
- Actual Developer ID signing/notarization uses the protected release path.

Production-only safeguards must not be disabled by a general command-line flag
inside the shipped app.

Development builds may expose the earlier test recording and diagnostic
controls. Production builds must not contain or reveal them.

Document:

- Local build prerequisites.
- How to create a release candidate.
- Required secret names without secret values.
- How to rotate signing/notarization/Sparkle credentials.
- How to verify a downloaded release.
- How to withdraw a bad version safely.

## Ordered implementation plan

Keep the repository buildable and tests passing at each checkpoint.

### 1. Baseline and release identity

- Confirm Milestones 01 through 06 are complete.
- Run all existing Rust, Swift, script, and Milestone 06 packaging checks.
- Inspect the actual app bundle, data paths, permissions, managed processes,
  helper manifests, and development packaging.
- Confirm stable application identity with the project owner.
- Record supported platform, GitHub repository, appcast URL, signing identity,
  and version/build rules.
- Preserve unrelated user changes.

### 2. Production app-bundle configuration

- Add the production property list, stable identifiers, minimum OS, version,
  microphone usage description, and reviewed entitlements.
- Integrate Sparkle through its documented package path.
- Remove production exposure of developer-only controls.
- Add license and Third-Party Notices presentation.
- Add strict architecture, manifest, identity, and bundle validation.

### 3. Onboarding foundation

- Add the versioned onboarding coordinator and persisted state.
- Add protocol-backed permission, model, Ollama, shortcut, startup, updater,
  import, and practice services.
- Implement resume and real-state reconciliation.
- Implement completion gates and repair entry.
- Add Run Onboarding Again.

### 4. Onboarding screens

- Implement the exact agreed screen order.
- Connect privacy toggles before history-bearing actions.
- Implement microphone and optional Accessibility flows.
- Connect speech model download and required readiness.
- Connect optional Ollama/AI setup.
- Add shortcut conflict validation.
- Add launch and update preferences.
- Add shortcut-only practice dictation and Ready summary.

### 5. Login behavior

- Implement `Launch Kylian at login`, default on.
- Keep it synchronized with actual macOS registration state.
- Apply `Launch Ollama with Kylian` after every Kylian launch.
- Ensure there is no separate Ollama login item.
- Preserve owned-process rules and the separate quit toggle.

### 6. Data import, update preservation, and reset

- Add one-time legacy detection before meaningful new-store writes.
- Add staged, verified, non-destructive import.
- Preserve the original legacy data.
- Add update-safe database migration/backup behavior.
- Add Delete All Kylian Data with validated paths and explicit confirmation.
- Document manual cleanup after the application has already been removed.

### 7. Sparkle updates

- Add the stable production appcast configuration and public key.
- Implement automatic-check and automatic-download preferences, default on.
- Add Check for Updates.
- Gate install/relaunch on user confirmation and idle operation state.
- Add failure recovery and GitHub Release fallback.
- Verify OS, architecture, version, bundle, Apple signature, and Sparkle
  signature behavior.

### 8. Signing, notarization, and DMG

- Add reproducible inside-out signing.
- Add hardened runtime and narrow entitlements.
- Add notarization, waiting, log retrieval, stapling, and validation.
- Build the simple drag-to-Applications DMG.
- Build the Sparkle archive from the same verified app.
- Add SHA-256 checksums and release metadata.

### 9. GitHub release automation

- Add protected tag-driven draft workflow.
- Keep signing secrets out of untrusted builds.
- Add manual release review.
- Add published-release appcast workflow.
- Add public download/update verification.
- Add immutable release and withdrawal documentation.

### 10. Support and final verification

- Add Copy Diagnostics and Open GitHub Issues.
- Verify diagnostics redaction.
- Complete the third-party license inventory.
- Update installation, onboarding, update, reset, and release documentation.
- Run all automated checks.
- Complete clean-machine manual acceptance.

## Required automated tests

### Rust

Run the complete backend suite even if this milestone makes no Rust behavior
changes:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

Add or update backend tests if implementation changes:

- Version/capability reporting used by onboarding.
- Managed-data path selection.
- Database migration behavior.
- History-disabled operation.
- Authentication and loopback restrictions.
- Clean shutdown during application update/reset.
- No transcript-bearing diagnostics.

### Swift

Add tests for:

- Onboarding step order.
- Versioned persisted onboarding state.
- Resume after quit.
- Real-state reconciliation.
- Required microphone gate.
- Denied microphone recovery.
- Accessibility skip and clipboard fallback.
- Privacy-setting defaults.
- Privacy changes applied before practice history.
- Balanced speech model preselection.
- Explicit model-download requirement.
- Download cancel/retry/resume behavior.
- Required active speech-model gate.
- Local AI setup and Not Now.
- AI shortcut availability after skipping AI.
- Shortcut conflict handling.
- Launch Kylian at login default on.
- Registration failure and recovery.
- Launch Ollama with Kylian interaction.
- No separate Ollama login item.
- Update-check default on.
- Automatic-download default on.
- Installation always requiring confirmation.
- No install/relaunch during active work.
- Practice dictation starting only from the global shortcut.
- No production Record button.
- Profile dropdown availability with and without AI.
- Practice insertion and clipboard fallback.
- Practice history following the selected settings.
- Ready summary.
- Run Onboarding Again preserving state.
- Focused repair onboarding.
- Legacy-data detection.
- Start Fresh leaving legacy data untouched.
- Staged import success, validation failure, and rollback.
- Existing-target conflict preserving both stores.
- Database backup and migration rollback.
- App update preserving settings, history, and models.
- Delete All confirmation and exact deletion scope.
- Login item disabled during deletion.
- Owned processes stopped during deletion.
- Shared Ollama data/process untouched.
- Update discovery and version comparison.
- Minimum-system-version filtering.
- Sparkle failure retaining current app.
- GitHub Release fallback.
- Diagnostics redaction.

Use fakes for:

- macOS permission APIs.
- Login-item registration.
- Sparkle updater controller.
- Global shortcuts.
- Audio/dictation coordination.
- Backend and Ollama processes.
- Model downloads.
- Filesystem/import/reset.
- System Settings and browser opening.

Automated tests must not:

- Change the developer's real permissions.
- Register the test process at login.
- Launch or stop the developer's Ollama.
- Download real models or app updates.
- Delete real Application Support data.
- Publish a GitHub Release.
- Use production signing secrets.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

### Packaging and workflow checks

Add non-destructive checks for:

- Version/tag/build agreement.
- Stable bundle identifier.
- Production name.
- macOS 14 minimum.
- `arm64` architecture for every executable.
- Required nested signatures.
- Expected Team ID.
- Hardened runtime.
- Entitlement allowlist.
- Compatibility/integrity manifest agreement.
- Third-party inventory and notices.
- Absence of speech/AI models from the bundle.
- Absence of developer-only controls/configuration.
- Absence of private keys and credentials.
- DMG contents and Applications shortcut.
- SHA-256 checksum agreement.
- Sparkle appcast parsing.
- Sparkle EdDSA signature validation.
- Appcast minimum system version.
- Immutable/versioned asset URLs.

Syntax-check changed shell scripts:

```bash
bash -n path/to/changed-script.sh
```

Run `shellcheck` when available.

Validate GitHub Actions workflow syntax with an appropriate local linter when
available. Release workflow tests must stop before external publication.

## Manual acceptance

Complete the following on clean Apple Silicon macOS 14 test environments where
practical.

### Installation and trust

1. Download the DMG from the public GitHub Release without signing in.
2. Verify its published SHA-256 checksum.
3. Open it through Finder with quarantine intact.
4. Confirm Gatekeeper accepts the signed and notarized DMG.
5. Drag Kylian into Applications.
6. Launch Kylian normally without Terminal or security bypass instructions.
7. Confirm the app, nested backend, whisper.cpp, and FFmpeg are native
   `arm64`.
8. Confirm no backend, model, or Ollama prerequisite must be installed
   manually.

### Onboarding

9. Confirm Welcome and privacy language matches actual network/storage
   behavior.
10. Confirm both history settings are visible and default on.
11. Deny microphone access and confirm onboarding cannot finish and offers
    Open System Settings without prompt loops.
12. Grant microphone access and confirm onboarding resumes.
13. Skip Accessibility and confirm onboarding continues.
14. Confirm Balanced speech is preselected and no download starts
    automatically.
15. Cancel a speech download, relaunch Kylian, and confirm setup resumes.
16. Complete a verified speech-model download.
17. Choose Not Now for Local AI and confirm AI actions are unavailable while
    Raw dictation remains available.
18. Confirm all three shortcuts are shown and editable.
19. Create a shortcut collision and confirm onboarding prevents it.
20. Confirm Launch Kylian at login and both update defaults are on.
21. Confirm the practice step has no Record button.
22. Trigger Standard Dictation using the shortcut and complete the practice
    flow.
23. With Accessibility skipped, confirm the practice output uses the calm
    clipboard fallback.
24. Finish onboarding and confirm Kylian remains available in the menu bar.

### Permissions, AI, and login

25. Grant Accessibility later and confirm direct insertion works.
26. Complete Local AI setup later and confirm profiles, Compose, and Edit
    become available.
27. Log out and in with Launch Kylian at login enabled and confirm Kylian
    starts.
28. With Launch Ollama with Kylian disabled, confirm managed Ollama stays
    stopped.
29. Enable Launch Ollama with Kylian, log out and in, and confirm Kylian starts
    its dedicated instance.
30. Disable Kylian launch at login and confirm neither Kylian nor its managed
    Ollama is started by Kylian at login.
31. Open Kylian manually and confirm the Ollama launch preference is still
    honored.
32. Confirm no separate Ollama login item exists and shared Ollama remains
    untouched.

### Updates

33. Check for an available signed test update.
34. Confirm it downloads automatically when the preference is enabled.
35. Confirm it asks before installation and relaunch.
36. Start a dictation and confirm installation cannot interrupt active work.
37. Choose Later and confirm Kylian keeps running.
38. Approve the update while idle and confirm successful relaunch.
39. Confirm version/build changed and history, settings, profiles, vocabulary,
    and models remain.
40. Test a corrupted or incorrectly signed archive and confirm it is rejected.
41. Test an incompatible minimum-macOS update and confirm it is not offered.
42. Disconnect during download and confirm the current version remains usable.
43. Confirm the failure UI offers Retry and the GitHub Release.
44. Remove a bad test version from the feed and confirm it is no longer
    offered.

### Migration, reset, and support

45. Place recognized legacy development data on a clean account and confirm
    the one-time import choice appears.
46. Import it and confirm the new store is valid while the original remains.
47. Force import validation failure and confirm the new store rolls back and
    the original remains.
48. Choose Start Fresh and confirm legacy data is not deleted.
49. Run onboarding again and confirm existing data/settings are preserved.
50. Copy diagnostics and inspect it for transcripts, selections, profile
    instructions, vocabulary, tokens, prompts, and credentials.
51. Open GitHub Issues and confirm nothing is submitted automatically.
52. Invoke Delete All Kylian Data and cancel at confirmation.
53. Confirm nothing was removed.
54. Confirm deletion and verify Kylian data/models and login registration are
    removed.
55. Confirm the Ollama application, shared Ollama models, unowned processes,
    and legacy import backup remain untouched.
56. Confirm Kylian returns to onboarding after reset.

### Release infrastructure

57. Confirm a tag creates a draft release rather than publishing immediately.
58. Confirm unsigned/unnotarized or notice-incomplete artifacts fail the
    workflow.
59. Confirm release secrets are unavailable to pull-request/fork jobs.
60. Manually review and publish a release.
61. Confirm the appcast changes only after publication.
62. Download the public appcast/archive and independently verify signatures,
    version, architecture, minimum OS, and availability.
63. Confirm a published asset cannot be silently overwritten by the workflow.
64. Install the notarized app and launch it once while offline to validate the
    stapled ticket and local runtime after models are already installed.

Any Apple signing, notarization, login-item, Accessibility, Gatekeeper, or
Finder scenario that cannot run in CI requires recorded manual verification
before public release.

## Completion criteria

Milestone 07 is complete only when:

- A new Apple Silicon macOS 14 user can install and launch Kylian from the
  public GitHub DMG without Terminal or Gatekeeper bypasses.
- The app and every bundled executable are correctly signed, hardened,
  notarized, stapled, and verified.
- The production bundle contains the managed engine but no model weights,
  Ollama executable, developer controls, credentials, or private keys.
- First-run onboarding follows the agreed order and resumes safely.
- Microphone access and a verified speech model gate completion.
- Accessibility, Local AI, and practice dictation remain skippable.
- Privacy/history defaults are disclosed and user-controlled.
- Shortcuts, profile availability, launch behavior, and practice dictation
  behave exactly as specified.
- Launch Kylian at login defaults on.
- Managed Ollama starts at login only through Kylian and only when both
  relevant preferences cause that behavior.
- Automatic update checking and downloading default on, while installation
  and relaunch always require confirmation.
- Sparkle accepts only compatible, correctly signed, forward-moving releases.
- GitHub release creation is tag-driven but remains a manually published
  draft.
- The appcast is published only after immutable public assets exist.
- Failed updates preserve the working application, models, and user data.
- Legacy data import is explicit, verified, and non-destructive.
- Delete All Kylian Data removes only owned data and leaves external Ollama
  intact.
- Third-party licensing inventory and notices match the shipped bundle.
- Support actions do not upload private content or add telemetry.
- All Rust, Swift, packaging, workflow, and manual release checks pass.

## Explicit non-goals

Do not implement:

- Intel (`x86_64`) support.
- macOS versions below 14.
- Mac App Store distribution.
- PKG or privileged installation.
- Windows or Linux installers.
- Beta, nightly, canary, or multiple update channels.
- Delta application updates.
- Automatic downgrades.
- Replacing published releases in place.
- Silent update installation.
- Forced relaunches.
- An editable production update feed.
- Automatic crash reporting.
- Analytics or telemetry.
- Automatic GitHub issue creation.
- Bundled speech-model weights.
- Bundled AI-model weights.
- Bundled or silently installed Ollama.
- A separate Ollama login item.
- Arbitrary or cloud-backed models.
- Cloud transcription or rewriting providers.
- Custom model storage locations.
- A production in-window Record button.
- Importing unknown legacy files or merging two populated data stores.
- Secure-erasure guarantees.
- Cloud sync, accounts, billing, or other platform clients.
