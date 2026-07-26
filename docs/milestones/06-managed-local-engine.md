# Milestone 06: Managed Local Engine

## Purpose

Make Kylian own and manage its local runtime components instead of requiring developers or users to start the backend manually.

Core outcome:

> Launching a development Kylian app bundle starts a compatible bundled backend automatically, uses bundled audio/transcription tools, and provides in-app management for speech and local AI models.

This milestone builds the reusable Local Engine layer and settings interface.

It does not yet deliver:

- Final first-run onboarding.
- A signed and notarized release.
- A DMG or other production installer.
- Automatic application updates.

Those belong to Milestone 07.

## Preconditions

Do not begin this milestone until Milestones 01 through 05 are complete and their automated checks pass:

- [`01-standard-dictation.md`](01-standard-dictation.md)
- [`02-ai-compose-and-history-regeneration.md`](02-ai-compose-and-history-regeneration.md)
- [`03-ai-edit-selection.md`](03-ai-edit-selection.md)
- [`04-custom-profiles.md`](04-custom-profiles.md)
- [`05-vocabulary.md`](05-vocabulary.md)

The product must already provide:

- Standard Dictation, AI Compose, and AI Edit Selection.
- A platform-neutral Rust backend.
- Typed health and capability responses.
- Configurable local whisper.cpp and Ollama integrations.
- Local application data, profiles, vocabulary, and history.
- A macOS menu-bar application and Settings destination.
- A repository-root development command.

Extend the existing backend, engine, health, capability, settings, and development systems. Do not create a second backend implementation inside Swift.

## Managed component strategy

Kylian manages these components:

### Bundled inside the macOS application

- Compiled Rust backend.
- Compatible `whisper-cli`.
- Compatible FFmpeg binary, after completing and documenting the required license review.

### Downloaded and managed by Kylian

- Curated whisper.cpp speech models.
- Curated local AI models stored in Kylian's isolated Ollama model directory.

### Installed separately by the user

- Ollama for macOS.

Kylian:

- Makes Ollama installation easy to discover.
- Opens the official installer/download destination after explicit user action.
- Detects the installed Ollama CLI.
- Runs a dedicated Kylian-owned Ollama server process.

Kylian must not:

- Silently install Ollama.
- Silently download any speech or AI model.
- Attach to an unknown backend.
- Use the user's normal Ollama server or model directory.
- Download arbitrary executables at runtime.

## Component ownership and locations

### Application bundle

Use a deliberate bundle layout with stable helper lookup. Exact internal paths may follow macOS conventions, but separate:

- Executable helper tools.
- Static metadata/manifests.
- License notices.

Never search the user's `PATH` for production backend, whisper.cpp, or FFmpeg binaries.

Development overrides may use external binaries only behind an explicit debug-only configuration.

### Application Support

Use Kylian's macOS Application Support directory for managed writable data, including:

- Speech models.
- Kylian-managed Ollama models.
- Download staging.
- Managed engine configuration.
- Logs and crash diagnostics.
- Local database paths selected for the managed backend.

Keep speech and AI model directories separate.

Do not:

- Write mutable data into the signed application bundle.
- Store models in temporary directories.
- Repurpose the user's general Ollama model directory.
- Use unresolved home-directory environment variables to construct destructive targets.

The Local Engine screen shows:

- Storage used by speech models.
- Storage used by Kylian-managed AI models.
- Exact managed location.
- Reveal in Finder.

Custom storage locations and model-directory migration are out of scope.

## Bundled component integrity

### Compatibility manifest

Ship a bundled manifest describing:

- Backend version.
- Supported API version.
- whisper.cpp build/version.
- FFmpeg build/version.
- Supported host architecture.
- Expected relative paths.
- Integrity hashes where practical.
- Third-party license/notice locations.

At launch, validate:

- Each required helper exists.
- Each helper is executable.
- The architecture is compatible with the current Mac.
- The backend API/build version is compatible with the client.
- Packaged integrity metadata is internally consistent.

Do not execute a helper that fails validation.

### License review

Before bundling FFmpeg or whisper.cpp:

- Record exact source versions and build configuration.
- Review applicable licenses and redistribution obligations.
- Include required notices and source/build references.
- Generate a Third-Party Notices artifact inside the application.
- Keep the chosen FFmpeg build configuration documented and reproducible.

Do not treat this milestone document as legal advice. A release cannot advance to Milestone 07 until the project owner accepts the documented redistribution plan.

### Repair behavior

Signed/bundled executable resources are not self-repaired by downloading replacement binaries.

If a bundled helper is missing or corrupted:

- Do not execute it.
- Show which component failed.
- Offer Copy Diagnostics.
- Explain that the development bundle must be rebuilt or the release app reinstalled.

Downloaded model files may be repaired by verified redownload.

## Managed backend lifecycle

### Launch

Production-style behavior:

- Start the bundled Rust backend automatically when Kylian launches.
- Bind only to loopback.
- Use a dynamically assigned loopback port.
- Generate a cryptographically random per-launch authentication token.
- Pass sensitive startup values without placing them in command-line arguments visible to process listings.
- Capture a machine-readable readiness event containing the selected port and compatible API version.
- Do not mark the engine ready until authenticated health succeeds.

Avoid a "find a free port, close it, then bind later" race. Prefer allowing the backend to bind port `0` and report the actual port through the supervised process channel.

### Authentication

Managed mode requires authentication for backend API calls, including health and capabilities.

Requirements:

- Use a per-launch token with sufficient entropy.
- Keep it in memory.
- Do not persist it to user defaults, SQLite, logs, or diagnostics.
- Do not place it in URLs.
- Reject missing or invalid authentication with a structured response.
- Ensure the Swift client adds it consistently.

Developer mode may explicitly disable managed authentication for command-line testing, but that behavior must not leak into a release configuration.

### Ownership

Kylian owns only the backend process it started.

It must:

- Record the child process handle.
- Avoid attaching to an unknown service merely because it answers on a familiar port.
- Keep the backend running when shortcuts are paused.
- Shut down the child gracefully when Kylian fully quits.
- Escalate to forced termination only after a bounded graceful timeout.
- Prevent orphaned managed backends where practical.

Use an ownership channel, parent-process monitoring, or equivalent mechanism so a managed backend exits if its controlling Kylian process disappears unexpectedly.

### Monitoring and restart

Monitor:

- Process exit.
- Authenticated health.
- API version compatibility.
- Required bundled components.
- Active speech model availability.
- Local AI readiness separately.

On an unexpected backend crash:

- Restart with bounded exponential backoff.
- Stop retrying after a small documented threshold.
- Never enter an infinite crash loop.
- Keep raw diagnostic output redacted.
- Show an Engine Needs Attention state with Retry and Copy Diagnostics actions.

Do not restart the backend in the middle of a healthy active dictation merely because an optional Ollama component is unavailable.

### Developer override

Retain a debug-only way to connect to a manually started backend.

Requirements:

- It is not visible in release UI.
- It is clearly labeled in debug builds.
- It cannot accidentally attach to a production user's unknown process.
- `scripts/dev.sh` documents the managed and external-backend workflows.

## Speech model manager

### Curated manifest

Ship a curated speech-model manifest with:

- Stable model ID.
- User-facing class: Fast, Balanced, or Accurate.
- English-only or multilingual designation.
- Exact filename.
- Source URL.
- Expected download size.
- Required free-space estimate.
- Cryptographic checksum.
- Compatible whisper.cpp version/build.
- Optional short resource guidance.

Keep the manifest in the app bundle for this milestone. Do not trust an unsigned remote manifest to supply executable paths or arbitrary download URLs.

### Presentation

The Speech Models interface:

- Shows a recommended Balanced model first.
- Offers Fast, Balanced, and Accurate choices.
- Distinguishes English-only and multilingual models.
- Shows exact download and disk requirements.
- Shows installed, downloading, verifying, selected, corrupted, and unavailable states.
- Keeps advanced filenames/details behind a disclosure.

No model downloads automatically.

### Download lifecycle

Downloads begin only after explicit user action.

The manager must:

- Check free space before starting.
- Download to a uniquely named staging file under Kylian's managed directory.
- Show progress and byte counts.
- Support cancellation.
- Support retry.
- Resume only when the remote server and validation logic support safe ranged downloads.
- Verify expected size and checksum.
- Atomically move a verified model into its final path.
- Remove invalid staging files safely.
- Never execute or load a partially downloaded model.
- Prevent path traversal and symlink-based writes outside the managed model directory.

Do not print model URLs containing sensitive query data to normal logs.

### Selection

- One installed speech model is active.
- Switching models applies to the next dictation.
- A dictation already processing keeps the model snapshot with which it started.
- Model switching must not corrupt an in-flight job.
- If changing the active model requires a managed backend restart, defer or coordinate that restart safely and explain the brief interruption.

### Deletion

- Prevent deleting the active speech model.
- Require selecting another installed model first.
- Delete only a resolved, validated path inside the managed speech-model directory.
- Report recovered disk space.
- Preserve history, profiles, and vocabulary.

### No import

Do not provide:

- Import Model.
- Use Model at External Path.
- Arbitrary model URL.

All speech models in this milestone come through Kylian's curated downloader.

## Kylian-managed Ollama

### Isolation model

Kylian uses an installed Ollama CLI to start a dedicated server with:

- A Kylian-specific loopback port.
- A Kylian-specific model directory.
- A Kylian-owned process handle.

Ollama officially supports configuring its listening address and model directory using `OLLAMA_HOST` and `OLLAMA_MODELS`. See the [Ollama configuration FAQ](https://docs.ollama.com/faq).

On macOS, the installed application includes its CLI under the app bundle resources, as documented in [Ollama's macOS documentation](https://docs.ollama.com/macos).

This is logical ownership isolation, not a hardened security container:

- Another process running as the same macOS user may still access local files or the loopback server.
- The UI and documentation must not claim operating-system sandbox isolation.

Kylian must ignore:

- The default shared Ollama port.
- The user's normal `~/.ollama/models` store.
- Models installed only in that shared store.

The tradeoff is potential duplicate disk usage when the same model exists in both stores. Show this clearly in Local Engine settings.

### Installation detection

Detect:

- Standard Ollama macOS application installation.
- The documented CLI inside the installed app bundle.
- A supported executable version.

When missing:

- Show Get Ollama.
- Open the official Ollama download/installation destination after user action.
- Explain that Ollama is optional and used only for cleanup, Compose, Edit, custom profile Preview, and regeneration.
- Keep Standard Raw mode and whisper.cpp transcription available.

Do not:

- Download the Ollama executable directly.
- Run a package manager automatically.
- Request administrator credentials.
- Mark Ollama as installed merely because the default shared API port responds.

### Start and lifecycle controls

When Ollama is installed but the Kylian-managed instance is stopped:

- Show Start Ollama.
- Start only after explicit action unless the launch toggle is enabled.

Provide two settings:

- `Launch Ollama with Kylian` — default off.
- `Quit Ollama when Kylian quits` — default off.

Rules:

- The launch toggle starts the dedicated Kylian-managed instance during Kylian launch.
- The quit toggle applies only to the dedicated instance Kylian started and owns.
- Never stop the user's shared Ollama application/server.
- If a Kylian-owned Ollama process crashes, show its state and offer Retry.
- Do not enter an unbounded restart loop.
- Pausing shortcuts does not stop Ollama.

Do not automatically start Ollama because the user invoked an AI shortcut while the managed service is disabled. The shortcut availability must reflect AI readiness.

### Environment

Launch the dedicated Ollama process with:

- `OLLAMA_HOST` set to a Kylian-specific loopback address/port.
- `OLLAMA_MODELS` set to Kylian's managed AI-model directory.
- Any additional narrowly scoped supported settings required by the chosen version.

Do not repurpose `HOME`, `CODEX_HOME`, or other broad system variables.

Do not mutate the user's global `launchctl` environment to configure Kylian's instance. Set environment only on the owned child process.

### Backend connection

Pass the dedicated Ollama base URL to the managed Rust backend at launch.

The backend:

- Connects only to that Kylian-owned loopback port.
- Does not fall back to default port `11434`.
- Reports disabled, stopped, starting, ready, missing model, and incompatible states through typed capabilities/health.

If Kylian-managed Ollama is unavailable:

- Standard Dictation uses Raw mode.
- AI Compose is unavailable.
- AI Edit Selection is unavailable.
- Custom Profile Preview is unavailable.
- Existing AI failure/recovery rules remain intact.

## AI model manager

### Curated manifest

Ship a curated compatible AI-model manifest with:

- Stable Kylian model ID.
- Ollama model reference.
- User-facing Fast, Balanced, or Accurate class.
- Recommended model.
- Expected download size where reliably known.
- Resource guidance.
- Compatibility metadata for Kylian's prompt requirements.

Do not provide arbitrary model-name input in this milestone.

The curated list must exclude remote/cloud-backed models. Milestone 06 is local-only.

### Multiple models and selection

- Allow multiple Kylian-managed AI models to be installed.
- Exactly one installed model is active when AI is enabled.
- Show the recommended Balanced option first.
- Model selection applies to future AI operations.
- In-flight operations continue with the model snapshot they started with.

### Download

Use the dedicated local Ollama API to pull a curated model.

Requirements:

- Require explicit user action.
- Show streaming progress and current state.
- Support cancellation when the API/version permits it safely.
- Recover clearly after interrupted pulls.
- Refresh the Kylian-owned model inventory after completion.
- Never treat a model present only in the user's shared store as installed for Kylian.

### Deletion

Because Kylian owns the isolated model directory, it may delete models it downloaded.

Rules:

- Prevent deleting the active AI model.
- Require selecting another installed model first.
- Require confirmation showing model name and approximate recovered space.
- Delete through the dedicated Ollama API or another documented safe method.
- Never delete from the user's shared Ollama store.

### No arbitrary or imported models

Do not add:

- Arbitrary Ollama model-name input.
- Imported GGUF files.
- External model paths.
- Shared-store adoption.

## Local Engine settings

Add or complete a Local Engine settings destination.

### Backend section

Show:

- Running, starting, restarting, stopped, incompatible, or failed state.
- Backend and API version.
- Loopback-only managed mode.
- Retry/Restart action where safe.
- Copy Diagnostics.

Do not show the authentication token or transcript-bearing logs.

### Speech section

Show:

- Bundled whisper.cpp and FFmpeg readiness.
- Active speech model.
- Installed speech models.
- Available curated downloads.
- Download progress.
- Storage usage.
- Reveal in Finder.
- Repair/redownload for corrupted downloaded models.

### Local AI section

Show:

- Ollama missing, installed, starting, stopped, incompatible, or ready.
- Get Ollama or Start Ollama action as appropriate.
- Launch and Quit lifecycle toggles.
- Active Kylian-managed AI model.
- Curated available models.
- Download and deletion controls.
- Kylian-owned storage usage.
- Clear explanation that the normal Ollama store is separate.

### Diagnostics

Copy Diagnostics includes:

- Kylian version/build.
- Backend/API versions.
- Helper integrity/readiness states.
- Selected model IDs, not prompt or transcript contents.
- Process exit codes.
- Safe recent component errors.
- Storage paths and available space where appropriate.

It excludes:

- Authentication token.
- Raw or final text.
- Selected text.
- Custom profile instructions.
- Vocabulary entries.
- Clipboard contents.
- Full Ollama prompts/responses.

## Capabilities and provider shape

Keep engine state typed.

The capability model should distinguish:

- Transcription provider: local whisper.cpp.
- AI provider: local Kylian-managed Ollama.
- Installed vs configured vs ready.
- Supported dictation modes.
- Active speech model.
- Active AI model.
- Vocabulary-hint support.
- Existing AI Edit limits.

Do not implement external/cloud providers in this milestone.

Avoid overengineering a marketplace or plugin system. Use provider boundaries sufficient to keep local engine ownership clear.

## Configuration and data migration

Managed Kylian launch supplies explicit paths and ports to the backend.

Requirements:

- Do not depend on a user's shell environment.
- Preserve existing TOML/env configuration for developer/manual backend use.
- Clearly define precedence between managed launch values and developer overrides.
- Never let an untrusted config override production bundle helper paths.
- Keep managed writable paths under Kylian Application Support.

The milestone must document how existing development data is handled.

Do not silently move or delete an existing `~/.local/share/local-dictation` database. A user-facing migration/import decision belongs to Milestone 07 onboarding unless this milestone implements a safe, explicit developer migration command.

## Development build workflow

Update repository scripts so developers can exercise the managed runtime.

Provide:

- A reproducible command that builds the Rust backend.
- Reproducible whisper.cpp and FFmpeg acquisition/build steps.
- A development app-bundle assembly command.
- A primary `scripts/dev.sh` workflow that can launch the managed development bundle.
- An explicit external-backend debug mode for focused API development.
- Clear caching so large model assets are not copied or downloaded unnecessarily on every build.

Do not commit downloaded model binaries to Git.

The development bundle may be unsigned or ad hoc signed in this milestone. Production Developer ID signing and notarization are Milestone 07.

## Ordered implementation plan

Keep the repository buildable and tests passing at each checkpoint.

### 1. Baseline and architecture record

- Confirm Milestones 01 through 05 are complete.
- Run all Rust and Swift checks.
- Inspect actual backend startup, configuration, health, capabilities, model paths, scripts, and app structure.
- Record the helper layout, process protocol, authentication design, writable paths, and lifecycle ownership before implementation.
- Preserve unrelated user changes.

### 2. Managed backend protocol

- Add loopback port `0` support and machine-readable readiness.
- Add managed-mode authentication.
- Add client/backend API version handshake.
- Add parent ownership/orphan exit behavior.
- Add graceful shutdown and bounded restart behavior.
- Keep developer manual mode functional.

### 3. Development bundle and bundled tools

- Build/package the Rust backend as a helper.
- Build/package compatible whisper.cpp and reviewed FFmpeg artifacts.
- Add the compatibility/integrity manifest.
- Add Third-Party Notices and reproducible build metadata.
- Add helper validation and safe repair guidance.

### 4. Speech model manager

- Add the curated bundled manifest.
- Implement staging, progress, cancellation, verification, atomic install, selection, and safe deletion.
- Add active/in-flight model semantics.
- Add storage usage and diagnostics.
- Connect active selection to the managed backend.

### 5. Managed Ollama supervisor

- Detect supported Ollama installation/CLI.
- Add Get Ollama and Start Ollama.
- Launch a dedicated port and Kylian model directory.
- Add ownership tracking and the two lifecycle toggles.
- Pass the dedicated base URL to the backend.
- Ensure no shared Ollama fallback.

### 6. AI model manager

- Add the curated local-only model manifest.
- Pull through the dedicated local API.
- Add progress, installed inventory, active selection, and safe deletion.
- Prevent deletion of the active model.
- Keep shared-store models untouched.

### 7. Local Engine settings and diagnostics

- Implement backend, speech, and AI sections.
- Add typed status presentation and recovery actions.
- Add safe Copy Diagnostics.
- Add storage display and Reveal in Finder.

### 8. Development workflow

- Update `scripts/dev.sh`.
- Add reproducible development app-bundle assembly.
- Preserve explicit external-backend debug workflow.
- Document caches, prerequisites, and cleanup.

### 9. Verification and documentation

- Document managed runtime behavior.
- Document local paths and ownership.
- Document Ollama isolation and lifecycle settings.
- Document bundled licenses/builds.
- Run automated checks.
- Complete manual acceptance.

## Required automated tests

### Rust

Add tests for:

- Port `0` binding and readiness reporting.
- Managed authentication required.
- Missing and invalid tokens rejected.
- Token absent from logs and errors.
- API version compatibility.
- Graceful shutdown.
- Parent ownership/orphan behavior where testable.
- Managed path precedence.
- Developer manual-mode compatibility.
- Dedicated Ollama loopback URL validation.
- No fallback to shared port.
- Typed managed component capabilities.
- Active speech/AI model configuration.
- Existing dictation, profile, vocabulary, and history behavior remaining intact.

Run:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

### Swift

Add tests for:

- Bundled helper discovery.
- Missing/incompatible helper handling.
- Integrity/manifest validation.
- Backend launch and readiness parsing.
- Authentication header injection.
- API version mismatch.
- Graceful stop.
- Unexpected exit and bounded restart/backoff.
- Crash-loop stopping behavior.
- Pause Shortcuts not stopping backend.
- Development external-backend override isolation.
- Speech manifest decoding.
- Free-space checks.
- Download progress, cancellation, retry, checksum failure, and atomic install.
- Corrupted model repair.
- Active speech model selection.
- Active speech model deletion prevention.
- Ollama installation/CLI detection.
- Dedicated environment construction.
- Dedicated port/model-directory use.
- Shared Ollama ignored.
- Start Ollama.
- Launch Ollama with Kylian toggle, default off.
- Quit Ollama with Kylian toggle, default off.
- Never stopping an unowned/shared Ollama process.
- AI manifest decoding.
- AI pull progress and interrupted recovery.
- Multiple AI models and active selection.
- Active AI model deletion prevention.
- Kylian-owned model deletion.
- Local Engine status mapping.
- Safe diagnostics redaction.
- Storage usage and Reveal in Finder actions.

Use fakes for:

- Processes.
- Filesystem integrity checks.
- Network downloads.
- Disk-space queries.
- Backend HTTP.
- Ollama API.
- Model manifests.
- Workspace paths.

Automated tests must not:

- Launch the developer's installed Ollama.
- Stop any real process.
- Download real models.
- Delete real model directories.
- Expose tokens in test failure output.

Run:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

### Scripts and packaging

Validate:

```bash
bash -n scripts/dev.sh
```

Run `shellcheck` on changed shell scripts when available.

Add non-destructive packaging checks for:

- Required helper presence.
- Expected architectures.
- Manifest/hash agreement.
- License/notice inclusion.

## Manual acceptance

Complete these scenarios on a clean development machine/account where practical:

1. Build the development Kylian app bundle using the documented command.
2. Launch it without manually starting the Rust backend.
3. Confirm the backend binds dynamically to loopback and authenticated health succeeds.
4. Confirm another process on port 8787 does not interfere.
5. Confirm an unauthenticated request to the managed backend is rejected.
6. Quit Kylian and confirm its backend exits.
7. Pause shortcuts and confirm the backend remains running.
8. Force a backend crash and confirm bounded restart behavior.
9. Force repeated crashes and confirm Kylian stops retrying and shows Engine Needs Attention.
10. Corrupt or remove a bundled helper in a disposable development bundle and confirm Kylian refuses to execute it.
11. Open Local Engine and confirm backend, speech, AI, storage, and diagnostic sections.
12. Download the recommended Balanced speech model.
13. Cancel and retry a speech-model download.
14. Corrupt a staged model and confirm verification rejects it.
15. Select Fast, Balanced, and Accurate installed models and confirm future dictations use the selection.
16. Try deleting the active speech model and confirm Kylian prevents it.
17. Confirm there is no Import Model or arbitrary model URL action.
18. On a Mac without Ollama, confirm Get Ollama opens the official destination only after a click.
19. Install Ollama and confirm Kylian detects the supported CLI.
20. Start the dedicated Kylian-managed Ollama instance.
21. Confirm it uses a non-shared loopback port and Kylian-specific model directory.
22. Confirm models in the user's shared Ollama store do not appear as Kylian-installed.
23. Download two curated AI models and switch the active selection.
24. Try deleting the active AI model and confirm Kylian prevents it.
25. Select another model, delete the inactive Kylian model, and confirm the shared store is unchanged.
26. Confirm Launch Ollama with Kylian defaults off and works when enabled.
27. Confirm Quit Ollama when Kylian quits defaults off and works when enabled.
28. Confirm Kylian never stops an Ollama process it does not own.
29. Stop Kylian-managed Ollama and confirm Standard Raw mode remains available while Compose/Edit/Preview are unavailable.
30. Restart managed Ollama and confirm AI features recover.
31. Complete Standard, Compose, and Edit workflows through the managed backend.
32. Confirm profiles, vocabulary, history, and regeneration still work.
33. Copy diagnostics and confirm it contains no token, transcripts, selections, vocabulary, profile instructions, or prompts.
34. Disconnect from the network after models are installed and confirm local runtime operation remains functional.

## Completion criteria

This milestone is complete only when:

- Kylian owns an authenticated loopback backend process.
- No manually started backend is required for the managed development bundle.
- Bundled backend, whisper.cpp, and reviewed FFmpeg resources are validated before execution.
- Speech models can be downloaded, verified, selected, repaired, and safely deleted.
- Ollama installation is easy to discover but never silently performed.
- Kylian runs a dedicated Ollama server with isolated port and model storage.
- AI models can be downloaded, selected, and safely deleted without touching the shared Ollama store.
- Lifecycle toggles behave exactly as agreed.
- Local Engine settings provide actionable health, storage, repair, and safe diagnostics.
- Existing dictation, AI, profiles, history, and vocabulary features remain functional.
- Runtime operation is local after the selected models are installed.
- Required Rust, Swift, script, and packaging checks pass.
- Milestone 07 concerns remain out of scope.

## Explicit non-goals

Do not implement:

- Final first-run onboarding.
- Production Developer ID signing.
- Apple notarization.
- DMG, PKG, App Store, or other production distribution.
- Automatic application updates.
- External/cloud transcription providers.
- External/cloud AI providers.
- Arbitrary Ollama model names.
- Ollama cloud models.
- Shared Ollama model-store adoption.
- Imported speech or AI model files.
- External model paths.
- Custom model storage locations.
- Automatic model downloads.
- Silent Ollama installation.
- Modifying the user's global Ollama environment.
- Stopping unowned Ollama processes.
- Streaming or partial transcription.
- Other platform clients.
- Cloud sync, accounts, billing, or telemetry.
- Audio persistence.
