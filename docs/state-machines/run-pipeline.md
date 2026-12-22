# Run pipeline state machines

`Sources/App/` holds 12 state machines worth a chart and 6 small ones. Three of them, the pipeline state, the recording phase, and the run task with its single commit point, decide whether the clipboard is written, whether Esc still applies, and whether a recording can get stuck. All three, together with the success flash, the error reset, Copy result again, and pausing shortcuts, are model-checked by `RunLifecycleModel` and replayed against the real `AppState`. Every rule checked holds. The Fn latch mirror is checked by `FnShortcutModel` (see [input-output.md](input-output.md)). The rest are covered by example-based tests only.

| Machine | Owner | Kind | Importance | Validation |
| --- | --- | --- | --- | --- |
| [Pipeline state and run ownership](#pipeline-state-and-run-ownership) | `AppState`, `PipelineTransitions` | Mixed | High | Model-checked |
| [Recording phase](#recording-phase) | `PipelineRun`, `ReleaseTail`, `AppState+VoiceRun` | Mixed | High | Model-checked |
| [Run task and the commit point](#run-task-and-the-commit-point) | `AppState+VoiceRun`, `AppState+Delivery`, `PipelineRun` | Implicit | High | Model-checked |
| [Success flash](#success-flash) | `StatusIndicator` | Implicit | Medium | Model-checked |
| [Error reset](#error-reset) | `StatusIndicator` | Implicit | Medium | Model-checked |
| [Copy result again](#copy-result-again) | `ResultActions` | Implicit | Medium | Model-checked |
| [Paste Last request](#paste-last-request) | `ResultActions` | Implicit | Medium | Characterization tests |
| [Streamed delivery](#streamed-delivery) | `AppState+Delivery`, `PipelineRun.streamingTypist` | Implicit | High | Not formally validated |
| [Run context at the trigger](#run-context-at-the-trigger) | `AppState.resolveRunContext` | Implicit | Medium | Not formally validated |
| [Early transformation](#early-transformation) | `PipelineRun`, `AppState+VoiceRun` | Implicit | Medium | Not formally validated |
| [Output volume and mute](#output-volume-and-mute) | `OutputVolumeChain`, `OutputDucker` | Implicit | Medium | Characterization and run tests |
| [Input volume](#input-volume) | `InputVolumeChain`, `InputVolumeBooster` | Implicit | Medium | Run and booster tests |
| [Quitting](#quitting) | `AppState.prepareForTermination` | Implicit | Medium | Example tests |
| Speech warm-up, once-per-launch notices, foreground activity | see [Small machines](#small-machines) | Implicit | Low | Example tests |

## Pipeline state and run ownership

`AppState.pipelineState` is what the menu bar icon, the recording cue, and the menu show. `AppState.activeRun` is the run that owns it. Every key, menu, and cancel event goes through the pure `PipelineTransitions.command(for:in:run:hasLastResult:)`, which returns start, stop, cancel, or ignore; `AppState` performs the command, and the run task's completions move the state on.

State: [`AppState.pipelineState`](../../Sources/App/AppState.swift#L36), [`AppState.activeRun`](../../Sources/App/AppState.swift#L107), [`AppState.runTasks`](../../Sources/App/AppState.swift#L111), [`PipelineRun.deliveryCommitted`](../../Sources/App/PipelineRun.swift#L74), the event table in [`PipelineTransitions`](../../Sources/App/PipelineTransitions.swift#L61).

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Recording: trigger, workflow, or revise shortcut
    Error --> Recording: trigger, workflow, or revise shortcut
    Idle --> Transcribing: file transcription starts (Menu Bar or Finder Open With)
    Error --> Transcribing: file transcription starts (Menu Bar or Finder Open With)
    Idle --> Translating: selected-text run or retry starts
    Error --> Translating: selected-text run or retry starts
    Recording --> Transcribing: the stop reaches the run task
    Recording --> Translating: the browser's page names a selected-text workflow
    Recording --> Idle: Esc, pausing shortcuts, or a hold released within 300 ms
    Recording --> Error: microphone or recognizer fails
    Transcribing --> Translating: transcript arrives
    Transcribing --> Error: empty transcript or recognizer failure
    Transcribing --> Idle: Esc, menu/cue cancel, or voice trigger press (ignored for file runs)
    Translating --> Idle: committed and delivered, with the success flash
    Translating --> Idle: Esc, menu/cue cancel, or voice trigger press before commit (ignored for file runs)
    Translating --> Error: provider fails or the clipboard refuses
    Error --> Idle: error reset, pausing shortcuts, or a successful copy
    Idle --> Error: a copy fails
```

Invariants:

- A run owns the pipeline exactly while the state is recording, transcribing, or translating. Enforced: `beginRun` sets both, `clearRunTracking` clears the run before the state leaves; model-checked.
- Only the shortcut that started a recording stops it; another workflow's shortcut or the revise shortcut is ignored. Enforced in `PipelineTransitions`; model-checked.
- Paused shortcuts change nothing; pausing cancels a run that has not committed. Enforced by the guards in `triggerPressed` and friends and by the `didSet` of `pauseReasons`; model-checked. Only the change from no pause reason to one cancels: a second reason coming or going leaves a revision, retry, or Run again started while paused alone (`HotkeyPauseTests`, not in the model).
- The cancel shortcut is enabled exactly while not paused and the state is recording, transcribing, or translating. Enforced by `pipelineState`'s `didSet`; checked by the conformance replay.
- From every state, idle can be reached, and without further input every run ends, given the duration limit. Model-checked.
- `PipelineEvent.finishRecording` maps to `.stopRecording` in `.recording` when an active run exists (and `.ignore` otherwise), driving interactive cue Finish with `RunStopReason.cue`. `RunLifecycleModel` and `RunLifecycleConformanceTests` explore and replay `.cueFinish`, `.cueCancel`, and live `cueControls` across all 6 configurations.

Tests: `PipelineTransitionsTests` (the whole event table), `AppStateTriggerTests`, `AppStateRevisionTests`, `HotkeyPauseTests`, `RunLifecycleModelTests`, `RunLifecycleConformanceTests`.

## Recording phase

While the state is recording, `PipelineRun.recordingPhase` decides what a stop does. In hold mode, a hold released within 300 ms of the key press is a tap and is discarded (except for pre-qualified Right ⌘ / Right ⌥ holds, which already waited 300 ms in `FnKeyGesture`). In hybrid mode, releasing within 300 ms while unlatched routes through `PipelineCommand.latchOrStopRecording`, sets `PipelineRun.isLatched = true`, and keeps recording hands-free until a second press of the same shortcut stops it (revisions started from the menu in hybrid mode start latched); releasing at or past 300 ms stops like hold mode. A hotkey stop without at least 80 ms of continuous quiet audio starts a release tail, so a last word spoken while releasing is kept; it ends once continuous quiet audio reaches 80 ms (`ReleaseTail.quietDuration`) or after 200 ms. Menu stops, interactive cue Finish stops (`RunStopReason.cue`), the duration limit, and failures stop at once; `cue` and `failure` also cut an active release tail short immediately, and `cue` skips the `< 300 ms` hold discard.

While website routes leave both voice and selected text possible (`PipelineRun.pendingWebsiteRoute == .workflowAndInput`), the state is already recording but the microphone is not open yet. A hold released within 300 ms then only sets `wasReleasedEarly`. Once the page is known, at most 250 ms after the lookup starts, a voice workflow discards the tap and a selected-text workflow goes on to translating.

State: [`PipelineRun.recordingPhase`](../../Sources/App/PipelineRun.swift#L64), [`PipelineRun.lastBufferWasQuiet`](../../Sources/App/PipelineRun.swift#L65), [`PipelineRun.releaseTailDeadline`](../../Sources/App/PipelineRun.swift#L70), [`PipelineRun.recordingDurationTask`](../../Sources/App/PipelineRun.swift#L62), [`PipelineRun.stopWaiter`](../../Sources/App/PipelineRun.swift#L63), decisions in [`ReleaseTail`](../../Sources/App/ReleaseTail.swift#L19) and [`requestStopRecording`](../../Sources/App/AppState+VoiceRun.swift#L337).

```mermaid
stateDiagram-v2
    [*] --> Capturing
    Capturing --> Discarded: hold released within 300 ms
    Capturing --> ReleaseTail: hotkey stop after a loud buffer
    Capturing --> Stopping: hotkey stop after a quiet buffer
    Capturing --> Stopping: menu stop, cue finish, duration limit, or failure
    ReleaseTail --> Stopping: quiet buffer, 200 ms deadline, cue finish, or failure
    ReleaseTail --> ReleaseTail: loud buffer or another hotkey press
    Stopping --> [*]: the run task finishes the recorder
    Discarded --> [*]
    note right of Discarded
        A discarded tap is cancelled: no feedback,
        history, recording, provider request, or clipboard write.
    end note
```

Invariants:

- A stop request in the release tail or while stopping changes nothing, except a failure, which ends the tail at once. Enforced in `requestStopRecording`; model-checked.
- The duration limit stops only a run still capturing. Enforced in `stopRecordingIfDurationExceeded`; model-checked.
- A hold released within 300 ms is discarded silently, for dictation and revision alike. Model-checked: no clipboard write, history, error, or flash.

Tests: `ReleaseTailDecisionTests`, `ReleaseTailPipelineTests`, `ShortTapTests`, `TriggerTimingTests`, `WebsiteLookupTests`, `AppStateTriggerTests.recordingDurationLimitStopsRecordingAndCompletesPipeline`, `RunLifecycleModelTests`.

## Run task and the commit point

A voice run's task is `runPipeline`: open the microphone, wait for the run's configuration, start transcription, wait for the stop, wait for the transcript, wait for the provider, then commit. The commit, in `commit(_:runID:recordReleaseToClipboard:)`, writes the clipboard, appends the success record, sets `deliveryCommitted`, and synchronously revokes any interactive recording cue controls (`syncRecordingCueInteraction()`) before any paste delay awaits; after it, Esc, cue Cancel, and trigger presses no longer apply, and the run pastes and succeeds. After every wait the task checks that it still owns the pipeline, so a cancelled run's late transcript or provider output changes nothing.

State: the task's position (implicit in `runPipeline`'s awaits), [`VoiceRunWork`](../../Sources/App/AppState+VoiceRun.swift#L6), [`PipelineRun.failure`](../../Sources/App/PipelineRun.swift#L71), [`PipelineRun.failedRecordID`](../../Sources/App/PipelineRun.swift#L73), [`PipelineRun.deliveryCommitted`](../../Sources/App/PipelineRun.swift#L74), [`PipelineRun.preparedTransformer`](../../Sources/App/PipelineRun.swift#L76).

```mermaid
stateDiagram-v2
    [*] --> Starting
    Starting --> WaitingForStop: microphone open, transcription started
    WaitingForStop --> WaitingForTranscript: stop, state becomes transcribing
    WaitingForStop --> Failed: recording failed before the stop
    WaitingForTranscript --> WaitingForProvider: text, state becomes translating
    WaitingForTranscript --> Failed: empty or failed transcript
    WaitingForProvider --> Committed: output, clipboard written, success record
    WaitingForProvider --> Failed: provider fails, failed record kept
    WaitingForProvider --> Failed: clipboard refuses, result kept for Copy result again
    Committed --> Pasting: automatic paste on
    Committed --> Succeeded: automatic paste off
    Pasting --> Succeeded: paste done or skipped with a notice
    Succeeded --> [*]
    Failed --> [*]
    note right of Committed
        Before the commit, Esc, a trigger press, or pausing
        cancels the run. Its late work then changes nothing.
    end note
```

Invariants:

- Only the commit and explicit copy actions write the clipboard; Esc never writes the clipboard or history; a committed run is never cancelled. Model-checked, and the conformance replay compares clipboard writes and history records after every step.
- `finishRunSucceeded` and `finishRunFailed` act only for the run that owns the pipeline. Enforced by `isCurrentRun`; covered by the replay's late completions of cancelled runs.
- A cancelled run's late transcript or provider output changes nothing, even when it arrives at the same instant as Esc or a trigger press. Model-checked with races of a completion and a key before the run task runs; replayed.
- Selected-text, file transcription, and retry runs share the transformation and commit but are not in the model. File runs enter `.transcribing` directly (even while shortcuts are paused), ignore Dictate / Dictate & Send hotkeys and Pause Shortcuts changes while processing, cancel immediately via Esc / custom Cancel shortcut, interactive cue Cancel, or Menu Bar **Cancel file transcription**, bypass streaming, caret fit, editor capture, auto-paste, and `UsageStats`, and keep failed-record Retry strictly copy-only (`DictationRecord.isFileTranscription`).

Tests: `AppStateDeliveryTests`, `AppStateFailureTests`, `AppStateFileRunTests`, `MediaFileOpenTests`, `AppStateResultTests`, `PipelineLifecycleRegressionTests`, `RecoveryReliabilityTests`, `RunLifecycleModelTests`, `RunLifecycleConformanceTests`.

## Success flash

A successful run or copy shows a checkmark on the menu bar icon and the recording cue for one second, with the success sound. Every change to the flag re-applies the cue.

State: [`StatusIndicator.isShowingSuccess`](../../Sources/App/StatusIndicator.swift#L23), [`StatusIndicator.flashTask`](../../Sources/App/StatusIndicator.swift#L35).

```mermaid
stateDiagram-v2
    [*] --> Off
    Off --> On: run succeeds or a copy succeeds
    On --> On: another success restarts the timer
    On --> Off: the timer fires
    On --> Off: a run starts or an error shows
```

Invariants: the flash shows only while idle with no run (model-checked). Every replacement cancels the timer first, and the timer checks for cancellation once it has the main actor, so a timer whose sleep ended just as a newer flash, a run, or an error replaced it does nothing. Before 2026-11-15 it relied on `Task.sleep` honoring cancellation, and such a timer hid the newer checkmark and dropped the newer timer, which then hid the next one early. The error reset, below, checks its run ID instead.

Tests: `AppStateResultTests.successFeedbackFlashClearsAfterDelay`, `StatusDisplayCharacterizationTests`, `RunLifecycleModelTests`.

## Error reset

An error clears itself after four seconds, unless a newer error replaced it or a run owns the pipeline.

State: [`StatusIndicator.errorResetTask`](../../Sources/App/StatusIndicator.swift#L38), [`StatusIndicator.errorResetRunID`](../../Sources/App/StatusIndicator.swift#L40).

```mermaid
stateDiagram-v2
    [*] --> NoReset
    NoReset --> Pending: a failed run or copy shows an error
    Pending --> Pending: a newer error replaces the run ID
    Pending --> NoReset: the delay passes, back to idle unless a run owns the pipeline
    Pending --> NoReset: a run starts, a copy succeeds, Esc, or pausing
```

Invariants: a pending reset always sits behind an error with no run (model-checked); a reset for an older error never clears a newer one (enforced by the run ID; `AppStateTriggerTests.canceledStaleErrorResetDoesNotClearNewError`).

## Copy result again

When the clipboard refuses a committed result, the result is kept so Copy result again can deliver it later. `output` is what history keeps, `delivered` the sentence-fitted text.

State: [`ResultActions.pendingClipboardResult`](../../Sources/App/ResultActions.swift#L43).

```mermaid
stateDiagram-v2
    [*] --> None
    None --> Kept: commit, the clipboard refuses the write
    Kept --> None: Copy result again succeeds, success record added
    Kept --> None: a later commit writes the clipboard
    Kept --> Kept: Copy result again fails, the error shows
```

Tests: `AppStateFailureTests.clipboardFailureMovesToErrorAndDoesNotMarkSuccess`, `ResultActionsCharacterizationTests.copyResultAgainObserversHearAFailedClipboardWrite`, `RunLifecycleModelTests`.

## Paste Last request

Paste Last copies the newest result and, with automatic paste on, pastes it where automatic paste would. It awaits the delivery target, an optional caret read, and the paste delay; a newer Paste Last or any new run supersedes it.

State: [`ResultActions.pendingPasteID`](../../Sources/App/ResultActions.swift#L45), cleared by `cancelPendingPaste()` from [`clearRunTracking`](../../Sources/App/AppState.swift#L725).

```mermaid
stateDiagram-v2
    [*] --> NoRequest
    NoRequest --> CopyOnly: Paste Last with automatic paste off
    CopyOnly --> NoRequest: copied, like Copy last
    NoRequest --> Capturing: Paste Last with automatic paste on
    Capturing --> NoRequest: superseded, a run started, or no result
    Capturing --> Pasting: clipboard written, an error on screen cleared
    Pasting --> NoRequest: pasted
    Pasting --> NoRequest: copied only, with a notice and the flash
    Pasting --> NoRequest: superseded or a run started, nothing pasted
```

Tests: `AppStateDeliveryTests.pasteLast*`, `ResultActionsCharacterizationTests`.

## Streamed delivery

With a streaming provider, the result is typed into the editor, or previewed in the cue only, as deltas arrive. The run owns its typist; cancel stops it at once, and a provider that cannot stream falls back to one atomic request. Delivery still ends at the single commit point.

State: [`PipelineRun.streamingTypist`](../../Sources/App/PipelineRun.swift#L75) and the locals of [`streamAndDeliver`](../../Sources/App/AppState+Delivery.swift#L170): whether it types into the editor, whether the caret context was read, and the atomic fallback text.

```mermaid
stateDiagram-v2
    [*] --> Deciding
    Deciding --> Atomic: no streaming provider, or the typist cannot start
    Deciding --> Streaming: typist started, editor or preview only
    Streaming --> Streaming: delta typed or previewed
    Streaming --> Fallback: provider asks for an atomic request
    Streaming --> Cancelled: run cancelled, typist stopped
    Streaming --> Failed: provider error, failed record, partial-text notice
    Streaming --> Committed: stream ends, text normalized and fitted
    Fallback --> Committed: atomic output, pasted if nothing was typed
    Fallback --> Failed: atomic request fails
    Committed --> [*]
```

Invariants: a typist the run no longer owns is never cancelled or cleared by it (enforced by `isActiveStreamingTypist`); typed text and the clipboard carry the same fitted text (enforced). Not modeled: the streamed path is the next candidate for a model, because typing into the wrong app is a user-visible failure.

Tests: `AppStateDeliveryTests` (streaming cases), `StreamingTransformerTests`, `TypedDeliveryTests`, `RecoveryReliabilityTests`.

## Run context at the trigger

A voice run opens the microphone first; the opt-in selection read and the delivery-target capture run beside it and finish before the instruction is used. A selected-text run reads the selection before anything else and fails fast without one.

State: the outcome of [`resolveRunContext`](../../Sources/App/AppState.swift#L472), `PipelineRun.deliveryTarget`, and three once-per-launch flags from [`didNotifyEmptySelectionContext`](../../Sources/App/AppState.swift#L114) on.

```mermaid
stateDiagram-v2
    [*] --> Reading: the workflow asks for the selection
    [*] --> Target: no selection needed
    Reading --> Target: text captured
    Reading --> Target: voice run, nothing selected or no Accessibility, notice once per launch
    Reading --> StartFailed: selected-text run, nothing selected, no Accessibility, or editor changed
    Reading --> Abandoned: the run no longer owns the pipeline
    Target --> Ready: delivery target captured if pinning, spacing, or caret fit need it
    Target --> Abandoned: the run no longer owns the pipeline
    Ready --> [*]
    StartFailed --> [*]
    Abandoned --> [*]
```

Tests: `AppStateSelectionTests`, `RecoveryReliabilityTests.selectionIsReadBeforeDelayedDeliveryCapture`, `RecoveryReliabilityTests.cancellationDuringSourceCaptureIgnoresLateSelection`.

## Early transformation

With early transformation on, a pause of 300 ms during dictation runs an offline pass over the audio so far and sends it to the provider. At delivery the attempt is used only if its input and instruction match the final ones exactly.

State: [`PipelineRun.pauseCheckTask`](../../Sources/App/PipelineRun.swift#L41), [`PipelineRun.pauseAttempt`](../../Sources/App/PipelineRun.swift#L42), [`PipelineRun.pauseOutcome`](../../Sources/App/PipelineRun.swift#L44), `quietSince`, `pauseCheckedQuiet`, and the [`schedulePauseTransformation`](../../Sources/App/AppState+VoiceRun.swift#L403) task.

```mermaid
stateDiagram-v2
    [*] --> Listening
    Listening --> QuietTimer: quiet buffer while capturing
    QuietTimer --> Listening: loud buffer
    QuietTimer --> OfflinePass: 300 ms of quiet
    OfflinePass --> Listening: same input as the last attempt, or the run moved on
    OfflinePass --> Attempt: new input sent to the provider
    Attempt --> Listening: loud buffer, the attempt keeps running
    Listening --> None: delivery with no attempt
    Attempt --> Hit: delivery input and instruction match
    Attempt --> Miss: they differ, the attempt is cancelled
    Hit --> [*]
    Miss --> [*]
    None --> [*]
```

Tests: `PauseTransformationTests`.

## Output volume and mute

A voice run resolves `PipelineRun.backgroundAudio` (`configuration.backgroundAudio ?? settings.backgroundAudioMode`, gated by `isVoiceInput` so selection/retry/reprocess/automation transforms stay `.keepPlaying`) once at trigger. When `.lower` or `.mute`, `openMicrophone` calls `outputVolume.begin(run.backgroundAudio)` once the microphone is open, and `finishTranscription` and `clearRunTracking` restore it; the repeated restore is a no-op. All changes run in order on one chain (`OutputVolumeChain` + `OutputVolumeChain+BackgroundAudio`).

State: [`OutputVolumeChain.pending`](../../Sources/App/OutputVolumeChain.swift#L12), [`PipelineRun.backgroundAudio`](../../Sources/App/PipelineRun.swift#L56), and the ducker's saved restore records (see [input-output.md](input-output.md#output-ducking-muting-and-the-restore-records)).

```mermaid
stateDiagram-v2
    [*] --> Normal
    Normal --> Lowered: a lowering voice run's microphone opens
    Normal --> Muted: a muting voice run's microphone opens
    Lowered --> Normal: the recorder finishes, cancels, fails, or is superseded
    Muted --> Normal: the recorder finishes, cancels, fails, or is superseded
    Normal --> Normal: crash recovery at launch restores a saved lowering or mute
```

Tests: `OutputDuckingTests`, `OutputDuckerTests`, `OutputDuckerMuteTests`, `OutputVolumeCharacterizationTests`, `BackgroundAudioRunTests`.

## Input volume

When `PipelineRun.raisesMicrophoneVolume` (`isVoiceInput && settings.raiseMicrophoneVolumeWhileRecording`) is true, `openMicrophone` queues `inputVolume.raise(deviceUID:)` for `audioRecorder.activeInputDeviceUID` asynchronously after capture starts, and `finishTranscription` and `clearRunTracking` restore it. All changes run in order on `InputVolumeChain`, never delaying recording or delivery; `AppState.restoreOutputVolumeAfterCrash()` recovers both output and input state on launch.

State: [`InputVolumeChain.pending`](../../Sources/App/InputVolumeChain.swift#L12), [`PipelineRun.raisesMicrophoneVolume`](../../Sources/App/PipelineRun.swift#L58), and `InputVolumeBooster`'s `inputVolumeRestore` record (see [input-output.md](input-output.md#input-volume-raising-and-the-restore-record)).

Tests: `InputVolumeBoosterTests`, `MicrophoneVolumeRunTests`, `OwnerBoundaryContractTests.inputVolumeFailuresLogTheirCode`.

## Quitting

Every quit path ends the run, waits up to two seconds for run tasks and both the output-volume/mute and input-volume restores (`outputVolume.pending`, `inputVolume.pending`), then up to two seconds to flush usage stats and history ([`AppState.prepareForTermination`](../../Sources/App/AppState.swift#L421)).

```mermaid
stateDiagram-v2
    [*] --> Running
    Running --> Cancelling: quit requested
    Cancelling --> Draining: any run cancelled
    Draining --> Flushing: pending work done, or 2 s passed
    Flushing --> Quit: stats and history written, or 2 s passed
    Quit --> [*]
```

Tests: `PipelineRunTests.quittingEndsTheActiveRun`, `PipelineRunTests.quittingWaitsForACancelledRunToUnwind`, `OutputVolumeCharacterizationTests.quittingWaitsForACancelledRunsVolumeRestore`, `OutputDuckingTests.quittingWaitsForTheVolumeRestore`.

## Small machines

| Machine | State | What it remembers |
| --- | --- | --- |
| Speech warm-up | [`SpeechReadiness.preparedLocaleIDs`](../../Sources/App/SpeechReadiness.swift#L13) | The bound locales last prepared, so an unchanged set is not prepared again. |
| Speech fallback notice | [`SpeechReadiness.didShowFallbackNotice`](../../Sources/App/SpeechReadiness.swift#L14) | Whether the model-fallback notice was shown this launch. |
| Accessibility notice for paste | [`DeliveryCoordinator.didNotifyAutoPasteNotTrusted`](../../Sources/App/DeliveryCoordinator.swift#L24) | Shown once per launch. |
| Foreground activity | [`AppState.foregroundActivityChanged`](../../Sources/App/AppState.swift#L112), the run's `ProcessInfo` activity | Begun when a run starts, ended in `clearRunTracking`; Suggest checks stop and wait while it is active, and a deferred update install resumes when it ends ([SyrupApp.swift L109-L114](../../Sources/App/SyrupApp.swift#L109-L114)). |
| Onboarding paste hold | [`AppState.holdsPasteForOnboarding`](../../Sources/App/AppState.swift#L56) | While the onboarding's try-it page is open and Syrup is in front, runs do not paste. |
| Recording cue caption | `AppState.recordingCueCaption` | Derived on demand: the revision note or non-active workflow name, combined with active Hybrid (`"Press again to finish"`) or modifier (`"Double-tap … to finish"`) latch hints; updated in place by `RecordingCueController` without resetting live transcript or wave state. |
