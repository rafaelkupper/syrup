# Development guide

Syrup is implemented and distributed as a macOS menu bar app. This guide covers the current development workflow. Historical verification reports are retained under `docs/verification/`.

## Build

`project.yml` is the project source. Never edit `Syrup.xcodeproj` directly. Regenerate with `xcodegen` after changing the manifest or adding/removing Swift files. Xcode resolves KeyboardShortcuts, FluidAudio, and Sparkle through Swift Package Manager.

```sh
xcodegen
xcodebuild -scheme Syrup -configuration Debug build
```

Debug builds use ad-hoc signing by default and need no distribution certificate. Pass `SYRUP_CODE_SIGN_IDENTITY` and `SYRUP_DEVELOPMENT_TEAM` to `xcodebuild` with your own stable signing identity and team to preserve TCC grants across rebuilds. A compilation check does not establish permission behavior.

Open the built Debug `Syrup.app` for manual checks. The app appears in the menu bar and has no Dock icon. `script/launch_syrup_with_env.sh` can launch the newest Debug build with ignored `.env` endpoint settings; it terminates the running Syrup process first. Use it only when intentionally replacing that process.

## Test

```sh
script/ci_test.sh
# Existing production build; tests only:
script/test-isolated.sh
# Focused state-machine checks:
script/test-isolated.sh -only-testing:SyrupTests/AppStateTriggerTests
```

The isolated script copies components to a temporary checkout and uses a distinct bundle identifier, URL scheme (`syrup-test-<token>` via `SYRUP_URL_SCHEME`), and ad-hoc signing, and strips `CFBundleDocumentTypes` from the temporary host `Info.plist` (keeping a copy at `production-Info.plist` for metadata verification), so test preference domains and LaunchServices URL/document registrations never mix with an installed Syrup. Each run gets its own token in that bundle identifier (`org.syrup.SyrupIsolatedTests.<token>`), and tests name every preference domain through `testDomainName(_:)` as `org.syrup.tests.<token>.<name>.<UUID>`, and only names under those two prefixes are ever deleted. Tests never write a preference file: `TestDefaults` is a `UserDefaults` subclass that keeps each suite's values in memory, shared by suite name, and every test builds its settings on it. cfprefsd saves a real domain up to about 10 seconds after the test process ends, so a run that deleted its files on exit could see them come back (a round-6 review saw 449 do so). The one file a run still writes is its host's own domain, where KeyboardShortcuts saves the default shortcuts; the script deletes it on exit, and the next run does if cfprefsd wrote it again. In the temporary folder it also deletes the host's own folder (`org.syrup.SyrupIsolatedTests.<token>`) and the SwiftPM lock files named after its copy, and clears those of earlier runs that are over; a host domain cfprefsd saved after back-to-back runs removed its run's marker goes once ten minutes old, unless its run is live. Every run leaves a marker in `~/Library/Caches/org.syrup.tests/runs/` with its script's PID and temporary copy; the next run removes the files and copy of every earlier run whose PID no longer runs the script, which catches killed runs whatever TMPDIR they had, and never touches a run that is still going, even one paused in a debugger. A plain `xcodebuild test` uses the token `local`; its files go once they are an hour old. Its temporary directory is deleted on exit by default. Set `SYRUP_TEST_ROOT` only when keeping build/results for diagnosis is useful; delete that task-owned directory afterward. Under XCTest the entry point (`SyrupMain` in `Sources/App/SyrupApp.swift`) starts an inert host, so even a direct `xcodebuild test` never registers hotkeys, starts model downloads, or runs retention cleanup. Tests that use a real model or measure real timing are opt-in through environment variables: `SYRUP_ON_DEVICE_REAL=1`, `SYRUP_MISHEARING_REAL=1`, and `SYRUP_RELEASE_TIMING=1`. `xcodebuild` passes a variable to the test process only with the `TEST_RUNNER_` prefix, which it removes, so run for example `TEST_RUNNER_SYRUP_ON_DEVICE_REAL=1 script/test-isolated.sh`. The model conformance replays in `Tests/SyrupTests/StateMachines/` visit every reachable state of each model by default; `TEST_RUNNER_SYRUP_FULL_CONFORMANCE=1` makes them take every transition instead, which takes about a minute. Run that alone (`-only-testing` the two conformance suites): next to the rest of the suite its load on the main actor makes other tests' five-second waits time out. See [docs/state-machines/](docs/state-machines/README.md).

`script/ci_test.sh` first runs `script/check-boundaries.sh`. It fails when an engine SDK (FluidAudio, Sparkle, FoundationModels, KeyboardShortcuts), `Speech`, or `AVFoundation` is imported outside its folders, in any import form (`@_exported`, `@testable`, `import struct Module.Symbol`); when `Core/`, `Translation/`, or `Transcription/` imports SwiftUI or AppKit; when `Core/` names a type or free function declared in another folder; when a folder other than `Settings/`, `Onboarding/`, and `Hotkey/` names anything declared in `App/` (those three may use `AppState`, `UpdateController`, and `userMessage`); when a `RunConfiguration` is built outside `RunConfigurationBuilder`; and when any source file uses an audio file API (`AVAudioFile`, `AVAudioRecorder`, `AVAssetWriter`, `ExtAudioFileCreateWithURL`, `AudioFileCreateWithURL`), because audio is never written to disk. The type checks are grep-based over code with comments and string literals removed. `SYRUP_BOUNDARY_ROOT` points the script at another tree. Next it runs `python3 -I script/provider-corpus/generate.py --check`, which fails when `Tests/SyrupTests/ProviderCorpus.swift` differs from what the generator makes from `script/provider-corpus/corpus.json`; after editing the corpus, run the generator without `--check` and commit both files. It also runs `python3 -I script/test_mutation.py`, `python3 -I script/test_release.py`, `python3 -I script/test_integrations.py`, compiles Debug and Release builds (verifying `Contents/Helpers/syrup` exists in the Release bundle), runs the isolated test suite, and finishes with `python3 -I script/mutation.py`, which fails when the suite still passes against a small break in a Swift line the branch changed (ARCHITECTURE.md, Testing, describes it).

Async tests wait with `eventually` and `settleRun` from `Tests/SyrupTests/TestSupport.swift`, which also holds the shared pipeline fakes and `AppState.fixture(...)`, an `AppState` whose every service is a fake unless the test passes one. Wait for a signal, not a number of yields: `AppState.waitForPendingWork()` before asserting that nothing else happens, `SpyPipelineMetrics.bufferLevelCount` for a captured buffer reaching the run, or a fake's own counter.

There is no hosted CI. Run `script/ci_test.sh` locally for the production compilation and isolated suite. Tests use Swift Testing with protocol seams and controlled endpoint/process fixtures. Check the live microphone, speech permissions, editor focus, and pasted/typed output using [docs/QA.md](docs/QA.md).

## Source map

| Area | Responsibility |
| --- | --- |
| `Sources/App/` | Entry point, production wiring (`AppState.production`) and test host, menu, pipeline state and the active run (`AppState`), the voice run's phases (`AppState+VoiceRun`), read-only file transcription (`AppState+FileRun`, `MediaFileOpen`), transformation and the delivery commit (`AppState+Delivery`), pre-recording switcher HUD lifecycle (`AppState+WorkflowSwitcher`), automation host conformance and side-channel transform (`AppState+Automation`), the event table (`PipelineTransitions`), editor delivery (`DeliveryCoordinator`), menu bar icon, recording cue, success flash, and error reset (`StatusIndicator`), Copy and Paste Last (`ResultActions`), speech warm-up and each run's model (`SpeechReadiness`), ordered output/input audio chains (`OutputVolumeChain`, `OutputVolumeChain+BackgroundAudio`, `InputVolumeChain`), user messages, feedback, metrics |
| `Sources/Automation/` | Automation model, `AutomationHost`, `AutomationCenter`, `AutomationRegistry`/`AutomationScope`, `AutomationRuntime`, `AutomationLog`, `DeepLinkParser`, `ControlSocketServer`, `ControlRequestHandler`, `CommandLineInstall`, and `Intents/` (AppIntents, `SyrupShortcuts`, `SyrupFocusFilter`) |
| `Sources/Control/`, `Sources/ControlTool/` | Shared Foundation+Darwin control wire protocol, same-UID Unix socket framing/client, CLI parser/runner, and `SyrupCLI` executable entry point (`Contents/Helpers/syrup`) |
| `Sources/Audio/`, `Sources/Transcription/` | Input devices, starred/excluded microphone preferences and priority resolution (`MicrophonePreferences`, `InputResolution`), CoreAudio HAL seam and device control (`AudioHardware`, `DeviceControl`), crash-safe output ducking/muting and microphone volume raising (`LevelRestoreRecord`, `OutputDucker`, `InputVolumeBooster`), read-only on-demand media file decoding (`MediaFile`, `AssetAudioReader`), bounded live buffers, speech permission/assets, demand-driven file transcription (`FileTranscription`), Apple and downloadable transcription |
| `Sources/Translation/` | Prompt composition, the one `RunConfiguration` builder, provider configuration, atomic and streamed output |
| `Sources/Context/`, `Sources/Paste/`, `Sources/Clipboard/` | Opt-in selection, editor identity, paste/typing, clipboard commit/recovery |
| `Sources/Core/` | Domain types and text rules that use nothing from another folder: workflows and run configuration, background audio modes (`BackgroundAudioMode`), providers and named OpenAI-compatible profiles, tones, speech engines, history snapshots, glossary, JSON/CSV glossary import, workflow and global replacements, portable configuration format and codec (schemas 1–3), transcript cleanup, operation timeouts, the account-scoped API-key store |
| `Sources/Settings/`, `Sources/Hotkey/` | Preferences (`AppSettings`), audio/microphone settings helpers (`AudioSettingsCopy`, `MicrophoneRows`), configuration transfer/copy, settings panes (including provider profiles), shortcuts |
| `Sources/History/`, `Sources/Learning/` | Opt-in history, glossary proposals, mishearing checks, cleanup of the retired learning flow |
| `Sources/Stats/`, `Sources/Onboarding/` | Usage counts for Home (on by default, no content), first-run window |
| `Sources/RecordingCue/`, `Sources/Assets.xcassets/` | Recording/output feedback, optional interactive Finish/Cancel child hit window, and app icons |
| `Sources/WorkflowSwitcher/` | Pre-recording keyboard workflow switcher HUD state model, key map, view, and non-activating key panel controller |
| `integrations/raycast/`, `integrations/alfred/` | Packaged Raycast extension and Alfred 5 workflow backed by the opt-in `syrup` CLI (`Contents/Helpers/syrup`) |
| `Tests/SyrupTests/` | Component and workflow regression tests |

`Transcriber` and `TextTransformer` are the engine/provider seams. `userMessage(for:)` (`Sources/App/UserMessage.swift`) maps typed boundary errors into the one line a person sees. UI state belongs on the main actor; heavy work and file operations use the established asynchronous paths. See [ARCHITECTURE.md](ARCHITECTURE.md) for contracts and [AGENTS.md](AGENTS.md) for privacy and clipboard invariants.

## Local files and evidence

- Copy `.env.example` to `.env` when using the optional launcher or evaluation scripts, then fill only the variables those scripts need. Keep `.env` local and ignored. Never print or commit its contents. Saved API keys live in the app-support secret store.
- `Syrup.xcodeproj` is generated and ignored. Its current package-resolution file is retained for local builds.
- Keep each release archive and its matching dSYMs under ignored `dist/` or `DerivedData/`. Verify that the symbols match the packaged binary before removing disposable exports and older build products. These generated files are not included in the source snapshot.
- The release script writes prepared ZIPs, checksums, and verification evidence under ignored `dist/`. A fresh checkout has no prepared release artifacts.
- Write results in dated `docs/verification/` or `docs/logs/` files. Record manual checks as passed, failed, unavailable, or unrun, and preserve measured durations and token counts without user content.
- Keep active task plans under `plans/syrup/YYYY-MM-DD/`. Remove completed plans when their useful results are covered by current docs or dated evidence.

The 1024-pixel app icon source is `Sources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png`. Smaller variants remain referenced by the asset catalog.
