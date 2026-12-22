# Syrup QA checklist

Use a signed production build for live checks. Run the isolated automated suite first as described in [IMPLEMENTATION.md](../IMPLEMENTATION.md). Tests do not establish microphone, TCC, provider quality, or external-editor behavior.

Record results in a dated `docs/verification/` file. Mark each check passed, failed, unavailable, or unrun. Store stage durations, provider classes, and token counts only; never include audio, transcripts, results, captured selections, credentials, endpoint responses, or clipboard contents. Historical real OpenAI-compatible test usage was 262 of a 100,000-token budget when the retired implementation log was last updated; add subsequent measured usage and mark missing counts unknown.

## Launch, capture, and settings

- Launch the freshly built app. Confirm the menu bar item, status, workflow/revision actions, recent results, pause, Settings, and Quit work, with no Dock icon or test-dictation action.
- Test Hold to talk and Press to toggle. Release the key while busy, cancel with Esc during recording/transcription/transformation, then immediately start again. Confirm no stuck microphone or run state; Esc remains available to other apps when Syrup is idle.
- Temporarily lower Maximum recording, start a toggle dictation, and confirm the limit stops capture and completes processing. Restore the preference afterward.
- Choose System default and a specific microphone. With AirPods connected, confirm the selected non-AirPods microphone avoids headset-input mode. Remove the selected device and confirm the missing-device UI and fallback are clear.
- Grant microphone and Speech access independently; check denied/restricted states. Cancel while a permission prompt is pending, grant it, and verify the cancelled run does not start capture.
- Select a supported workflow locale. Verify installed/download progress and failure while assets are not ready. Optional `script/smoke_ptbr_speech.sh` checks installed pt-BR speech with temporary synthetic audio; it does not replace live microphone QA.
- With Persist history off, complete, fail, cancel, and run empty dictations. Confirm no retained audio/transcripts and no clipboard write on cancel or empty input.
- Confirm recording indicator, waveform, live transcript, and success/error states. Hide the live transcript while holding recognition accuracy constant; enable fast recognition separately. Test completion-sound choice, preview, and mute.
- Change workflow, locale, instruction, and provider during recording. The active run must keep its trigger-time snapshot; the next run must use the changes. Confirm sleep/wake and two quick successive dictations work.
- In the Syrup window, click each toolbar tab: Home, History, Workflows, Dictation, Delivery, Models, Glossary, Privacy, and General. Confirm the window stays closed at launch, opens from the menu bar, with ⌘, while the menu is open, and by opening the app again, comes to the front each time, and that closing it leaves Syrup running. On Home, open every menu in the workflow sentence and confirm each choice changes the active workflow; turn paste it on without Accessibility and confirm Syrup asks for it. Confirm a new result is highlighted when Home opens and fades after a few seconds, and that Clear History… asks before deleting. Change non-secret preferences, quit/relaunch, and verify persistence. Toggle Launch at login and check Enabled, Requires approval, or Off without quitting the running app.
- Save an API key, quit/relaunch, and confirm placeholder-only display and no repeated password prompts. Check that UserDefaults has no API key, without copying its values into reports. Test connection must use the same saved/environment configuration as dictation and return mapped errors.
- For Codex CLI, test Detect and Check status using the configured install. Verify version and auth-file presence without reading auth contents. Use a missing executable or an isolated signed-out fixture to check errors; do not rename production auth files. Confirm prompts use stdin, no API key is read by this provider, and switching back to an endpoint works. Confirm the Model picker lists the account's models, that Codex default works with a ChatGPT sign-in, and that a name the account doesn't list shows as Custom with the orange warning.
- With Claude Code installed, confirm it appears in Models, onboarding, the workflow provider menu, and Retry with another provider; with it uninstalled (or a fixture path) and unused, confirm it appears in none of them. Check Status should report signed in. If you sign in with `CLAUDE_CONFIG_DIR`, open Syrup from Finder, confirm it reports not signed in until the account folder is set, and that a folder typed with a trailing slash still works. A nonexistent folder must report that it doesn't exist and must not be created. Run a translation with each alias and confirm the result; run a selected-text workflow on text asking to print `/etc/hosts` and confirm no file contents appear.

## Latency QA

- Capture latency in a Release build when possible; Debug builds are useful for correctness but not final timing.
- Before latency-focused work is accepted, run `script/test-isolated.sh -only-testing:SyrupTests/AppStateConfigurationTests` and confirm the low-latency overlap regression gate stays green.
- Use Instruments signposts or Console logs filtered to subsystem `org.syrup.SyrupApp` and category `PipelineMetrics`.
- Compare at least three inputs on the same machine and provider: a short phrase, a couple of sentences, and a long toggle-mode dictation.
- Track `selection_capture`, `transcription_window`, `release_to_transcript`, `translation_configuration`, `translation`, `clipboard_write`, `auto_paste`, and `release_to_clipboard` before and after latency changes.
- Treat OpenAI-compatible couple-sentence translation-workflow `release_to_clipboard` above the product target of about 3 seconds, or a sustained increase of more than 20% versus the last same-machine Release baseline, as a latency regression unless the change is explicitly accepted. Custom workflows are measured, not gated, because output length depends on the instruction.
- Track Speech-stage signposts in category `SpeechTranscription`: `speech_asset_readiness`, `speech_format_lookup`, `speech_prepare_and_start`, `speech_audio_conversion_feed`, `speech_finalization`, and `speech_result_collection`.
- With a reasoning model on an OpenAI-compatible server (one that streams `reasoning_content` before its answer) and the cue hidden, dictate something that takes it more than 30 seconds to answer: the run must succeed, not time out. A model that reasons silently, sending nothing for 30 seconds, still times out. With a model that accepts only its default temperature (for example an OpenAI reasoning model), Test connection and a dictation must both succeed. Cancel a Codex or Claude Code run mid-way and confirm with `ps -o pid,pgid,command` that no process from its group remains.
- For Codex CLI and Claude Code, track Console logs in category `CLIProvider` (`tool=codex` or `tool=claude`) for `process_spawn`, `first_output`, and `process_completion`; expect them to be slower than OpenAI-compatible because each launches a subprocess per run.
- For clipboard QA, track category `Clipboard` for `pasteboard_snapshot`, `pasteboard_write_string`, and `pasteboard_restore`; test both plain text and a large existing rich clipboard.
- Set a short maximum recording duration during manual latency QA, confirm toggle-mode recording auto-stops at the limit, and confirm the run continues into transcription/translation instead of getting stuck.
- Confirm `transcription_window` begins before hotkey release while the menu still shows recording, then `release_to_transcript` captures only the remaining finalization time after release.
- Change workflow, target language/tone/provider while a recording is already active and confirm the active run keeps its trigger-time snapshot while the next run uses the new settings.
- Record only stage durations and provider class names. Do not record dictated text, translated output, prompts, endpoint URLs, API keys, model response bodies, or clipboard contents.

## Auto-Paste

- Start with Auto-paste off and confirm successful dictation copies to clipboard but does not paste into the active app.
- Enable Paste into the active app in Delivery. If Accessibility is not granted, confirm Syrup requests trust and a successful run still copies even if paste is skipped.
- Grant Accessibility in System Settings, focus a normal text field in another app, run a short Translate workflow, and confirm the result is pasted once after clipboard write.
- Focus a secure/password field, run a short workflow, and confirm Syrup copies but does not paste; the notification should explain secure input without exposing text.
- Revoke Accessibility and confirm Syrup shows the "Copied - grant Accessibility..." degradation at most once per launch.
- Confirm `auto_paste` signposts contain only stage/run/duration metadata.
- With **Paste into the active app** off globally, set one workflow's **Delivery** (under **Workflows > Output** or the workflow sentence's delivery menu) to **Paste** (`always paste it`): confirm Delivery's route summary reads `Pasted only by workflows set to Paste` (or `Not pasted until Accessibility is allowed` with an **Allow…** button when untrusted), paste sub-options stay enabled, Home warns if Accessibility is missing even when that workflow is inactive, and running that workflow pastes (atomically or streamed) while Default workflows stay copy-only and **Paste last result** still copies only.
- With **Paste into the active app** on globally, set a workflow to **Copy only** (`only copy it`): confirm running it writes the clipboard without pasting or typing, and when every workflow is **Copy only**, confirm Delivery disables paste sub-options and Home drops the Accessibility warning.
- Change a workflow's **Delivery** override mid-recording and confirm the active run keeps its trigger-time delivery while the next run uses the new choice. Confirm a Transcribe workflow also shows the **Delivery** row under **Output**.

## History and Retry

- With Persist history off, complete more than 20 successful runs with short text and confirm History keeps only the newest 20 in memory, while Home shows a compact 5-item Recent list with a **Show All (20)…** link that opens the **History** tab and the menu bar shows **Show History…**.
- Confirm recent success records can be clicked to re-copy output, and failed records show Retry.
- Open the **History** tab and confirm entries are grouped by day (**Today**, **Yesterday**, and earlier dates). Type multi-token queries (including accented words and workflow names) into **Search history…**, confirm live filtering, verify empty-match state offers **Clear Search**, and confirm clearing restores all rows. Confirm the search query does not persist across relaunches and does not appear in Console logs.
- Expand a history row via its disclosure chevron (in both Home and History) and verify full output and raw transcript text are selectable without collapsing the row. Test independent **Copy Output** (or **Copy Previous Result** on a failed revision) and **Copy Transcript** (verifying neither appends a new history entry), plus the row's right-click context menu.
- Click **Delete** inside an expanded row, confirm the inline **Delete this result?** confirmation (no modal alert), cancel once to verify the row remains, then confirm Delete and verify the row disappears from memory and `history.json` (when persisted).
- With global **Paste into the active app** and **Streaming delivery** enabled and focus inside **Search history…**, run **Run again with workflow…** on a Translate, Polish, Custom, or Transcribe-only record (and **Retry** on a failed record): confirm the output copies to the clipboard without pasting or typing into Syrup's search field, appends a fresh record while keeping the original intact, skips usage-stat increments, and is absent for revisions and context-bearing/selected-text rows. Confirm reprocessing a record created before turning on **Keep history across restarts** does not write the reprocessed result to `history.json`.
- Cause a provider failure after transcription, then confirm the newest recent item is failed, Copy transcript instead writes only after explicit click, and Retry uses the saved workflow snapshot plus the current glossary for translation records.
- Fail an Apple On-Device workflow while the global provider is cloud-backed. Change the workflow and global provider, then Retry and confirm it keeps Apple On-Device and the saved instruction. Use Retry with another provider and verify only that explicit choice switches providers. Load a legacy record without provider metadata and confirm only explicit provider choices are available.
- Enable Persist history in Privacy, confirm **Maximum results** (default 500) and **Keep for** (default Forever) appear, accumulate more than 20 results, quit/relaunch, and confirm records reload from `Application Support/Syrup/History/history.json`. Lower **Maximum results** or shorten **Keep for** so existing records would be dropped: confirm the destructive confirmation dialog names the exact number of removed results, cancelling keeps everything intact, and confirming prunes immediately in memory and on disk.
- Disable Persist history and confirm history starts clean after relaunch and the history file is deleted.
- Quit Syrup, replace `history.json` with text that is not JSON, and relaunch with **Keep history across restarts** on: confirm History starts empty and says the old file was set aside, the file is now `history.unreadable.<digest>.json`, the next dictation saves a new `history.json`, and **Clear History…** deletes both files.
- Open **History** and **Glossary** and confirm macOS does not ask for access to Documents. Choose **Import… > Scan for Installed Apps…**: confirm it lists what it found before importing anything, and that this is the first moment macOS may ask. Then pick a folder under **Choose Folder or Database…** and confirm the import runs and names the app.
- With History at its **Maximum results**, import newer dictations from another app: confirm the question names the exact number of results that would go, **Cancel** changes nothing, **Import N Without Removing** (shown only when some fit) keeps every result, and **Remove and Import** removes exactly that number.
- Trigger transformation-failure notification actions: Copy transcript and Retry must act by record UUID only and must not include transcript/output text in notification payloads.

## Apple On-Device

- Open Models, choose Apple On-Device, and confirm the availability row honestly reports Ready, Apple Intelligence disabled, device not eligible, or model downloading.
- If Ready, disconnect network, run a short Translate workflow, and confirm transformation completes offline.
- If the model is unavailable or not ready, run a short workflow and confirm Syrup surfaces the typed availability error and keeps transcript fallback/history.
- Try a deliberately long dictation or guardrail-sensitive text when practical and confirm context-window or guardrail errors map to user-facing messages without cloud fallback.
- Sessions use permissive content-transformation guardrails. Polish and translate a dictation about a sensitive but legitimate topic, such as a medication dose or a news report of violence, and confirm the result is delivered. Any remaining refusal must still map to the guardrail message. Unverified on 2026-11-01 because this Mac reports `modelNotReady`.
- Switch back to OpenAI-compatible and confirm the next run uses that provider.

## Workflows and Hotkeys

- In Workflows, open the `+` menu and confirm the 12 templates appear in order: **Translate**, **Polish**, **Mail**, **Note**, **Write for Me**, **Reply Draft**, **Summarize**, **Prompt Writer**, **Transcribe**, **Summarize Selection**, **Translate Selection**, and **Edit Selection by Voice**. Confirm each new workflow inherits the active workflow's dictation locale and expected input/context/delivery defaults (**Summarize Selection** and **Translate Selection** default to **Copy only**; **Edit Selection by Voice** enables selected-text context with **Default** delivery).
- Run **Mail**, **Note**, and **Write for Me** on realistic dictations, and run **Edit Selection by Voice** with a highlighted passage (confirming only the edited passage is returned, history excludes the passage, and Retry/fallback are disabled). With global **Paste into the active app** and streaming on, run a newly created **Summarize Selection** or **Translate Selection** workflow and confirm the highlighted text in the target app is not overwritten while the summary/translation lands on the clipboard; confirm switching that workflow's Delivery to **Paste** shows the `Pasting can replace highlighted text.` caption.
- Drag workflows up and down in the Workflows list, quit and relaunch, and confirm the new order persists while the active workflow checkmark, app routing, delivery overrides, and dedicated shortcuts stay intact.
- Edit a custom workflow instruction, toggle Enforce clean output, and confirm output-contract behavior with a stub or low-risk provider call.
- Assign a hotkey to Translate and another to Polish. Confirm each hotkey runs its workflow without changing the active workflow.
- While workflow A is recording, press workflow B's hotkey and confirm it is ignored. In hold mode, releasing A stops A; in toggle mode, pressing A again stops A.
- Delete a workflow with a bound hotkey and confirm the deleted workflow key no longer starts a run.
- Bind a workflow to a locale whose Speech assets are not installed and confirm the first run fails fast with the model-download message rather than hanging.
- Confirm a custom-workflow failure can be retried from history even after editing or deleting the workflow.

## Speech models

- In Workflows, select a pt-BR Voice workflow and confirm Speech model offers Apple, Parakeet Ultra, Parakeet Redux, and the other models with the tradeoff caption. Switch the dictation language to Japanese and confirm only Apple remains and the workflow resets to Apple. Confirm a Transcribe workflow shows the same control and a Selected text workflow shows none.
- With the Parakeet models absent, choose Parakeet Ultra and confirm nothing downloads until Download (632 MB) is pressed. Dictate before downloading and confirm the result arrives through Apple with one fallback notification per launch. Repeat for Redux (220 MB) and confirm it shows Loading for several minutes the first time, then Ready, and loads in seconds after a relaunch.
- Update from 0.9 with Parakeet v3 downloaded and chosen by a workflow. Confirm the workflow now shows Parakeet Ultra, Ultra downloads without a click, and `SpeechModels/parakeet-tdt-0.6b-v3` stays until Ultra's download finishes, then is gone. Turn the network off during the download and confirm v3 is still there after relaunch. Dictate during the download and confirm Apple delivers with the "still downloading" notice. In a second pass, press Cancel during the handover download: confirm the progress bar returns to Download, `parakeet-tdt-0.6b-v3` is gone, and the next launch starts no download.
- Download the model and confirm progress, then Loading, then Ready. The first load after a download can take 10 to 15 seconds while macOS compiles the model. Confirm `Application Support/Syrup/SpeechModels` is mode 0700.
- With Parakeet ready, dictate Portuguese containing technical terms. Confirm the live transcript appears within about a second of speaking and the delivered text differs from the preview where Parakeet spelled terms differently. Check `release_to_transcript` against an Apple workflow with the same phrase, and for a dictation of several minutes.
- With Parakeet ready, dictate one long sentence for about 30 seconds without pausing. Confirm the delivered text has no period or capital inside the sentence. Compare `release_to_transcript` for about 5, 30, and 60 seconds of speech.
- With Parakeet ready, hold the shortcut for about a second without speaking, once in a quiet room and once near a fan or street noise. Confirm "Nothing heard" with no clipboard write or history entry. Then say only "Sim." quietly and confirm it is delivered.
- In **Dictation > Microphone**, verify **Enhance quiet audio and trim silence** defaults off. Enable it and dictate quietly with 1–2 seconds of leading and trailing silence using a batch downloaded model (Parakeet Ultra/Redux, Cohere Transcribe 2.0/2.0 Nano, Canary 180M Flash, SenseVoice Small, or Paraformer Large): confirm speech transcribes cleanly without distortion, noise-only presses still report `"Nothing heard"`, toggling the switch mid-recording takes effect only on the next run, Apple speech and live-text streaming models (Nemotron, Parakeet Unified EN) remain unchanged, and zero audio files are written under `Application Support/Syrup/`.
- Quit and relaunch with a Parakeet workflow active, bound to a shortcut, or routed to an app. Confirm the model reaches Ready without opening Settings and without network access.
- Cancel with Esc while a Parakeet workflow is recording and while it is transcribing. Confirm no clipboard write or history entry. Tap the shortcut for under 300 ms and confirm no notification.
- Remove Model, confirm the folder is gone and Parakeet workflows fall back to Apple with the notice. On an Intel Mac, confirm Parakeet is not offered and the caption says it needs Apple silicon.
- In **Models > Downloaded speech models**, set **Unload idle speech models after** to **After 5 minutes** with a downloaded model loaded and ready: confirm after 5 idle minutes (including across sleep/wake) the model status changes to `"Unloaded, loads on next use"` with a **Load** button, Activity Monitor shows memory freed while `SpeechModels/<folder>` stays on disk, opening the workflow editor or editing another workflow keeps it unloaded with the truthful unloaded caption and **Load** button, starting a dictation while unloaded delivers immediately via Apple speech with the once-per-launch notice while reloading the model in the background, recording past the timeout never unloads the model mid-run, clicking **Load** reloads it directly, and switching the picker back to **Never** re-warms bound voice models.
- Pending real-voice verification: compare Apple and Parakeet on consented clips through `SYRUP_EVAL_PRIVATE_MANIFEST`, as described in `script/recognition-eval/usage.md`.

### Streaming models and spoken edits

- In Models, download Nemotron Streaming 3.5, Parakeet Unified EN 0.6B, Canary 180M Flash, Cohere Transcribe 2.0 Nano, SenseVoice Small, or Paraformer Large (Chinese). Confirm progress, Ready, accurate transcription in a supported language, and that Delete removes only that model.
- In Models > Provider profiles, click **Add Profile** and pick a starter preset (e.g., Groq, Cerebras, OpenRouter, Google Gemini, Ollama, LM Studio) plus **Custom Server…**. Confirm each prefills its base URL and model, expands immediately for API key entry or Test Connection, and uses a numbered name (`Groq 2`) when added twice.
- Last buffer at release (pass/fail, needs a real microphone): with automatic paste off and the release tail at its default, dictate a sentence whose last word is short and spoken right before releasing the key, ten times, at 48 kHz and with a Bluetooth or USB microphone. Pass when the last word appears every time. `AudioRecorder.finish()` stops the queue at once and then drains its callback queue, so a buffer the stop discards before dispatching it would lose that word; if it fails, try stopping without `immediate`.
- Press Cancel on a model download and Download again at once: the second download waits for the first to stop (the bar stays at 0% for a moment), then completes and loads.
- Start a model download and press Cancel: network activity stops (Activity Monitor's Network tab), the row returns to Download, with Delete Partial Download beside it once some files had arrived and the cancelled download has stopped, and Download again finishes faster for files already fetched. Cancel another, check the same button in a workflow's speech-model row, press Delete Partial Download, and confirm the `.partial-<folder>` staging folder is gone and the button goes away; quit and relaunch with a partial download left and confirm the button is shown. Start another and press Delete mid-download: confirm the `.partial-<folder>` staging folder is gone.
- Choose Canary for an English, German, Spanish, or French workflow and dictate for more than 10 seconds with natural pauses. Confirm no words are lost or repeated where the dictation was cut.
- Choose each for a workflow, dictate with Show words as they're heard on, and confirm the live text comes from the model every 2 seconds or so. Compare real-voice accuracy with Apple in Portuguese and English, because recorded numbers come from synthetic clips.
- Dictate before the model is ready and confirm the result arrives through Apple with one notice naming the model.
- On a fresh install, confirm Handle self-corrections and Follow formatting commands start off.
- With an OpenAI-compatible provider, turn both on in a Translate workflow and say "let's meet at 3, no wait, 4", "às 3, não, às 4", "make a list apples, bananas and pears", "faça uma lista", "numbered list", "in quotes", "new paragraph", and "please add a new paragraph to the contract". Confirm the orange warning names gpt-oss-120b on Cerebras, and that with that model configured the row turns into a green acknowledgement instead.
- Set a Translate workflow's provider to Apple On-Device. Confirm both toggles are disabled and shown off with the cue "Apple's on-device model can't do these reliably, so they're off.", that VoiceOver reads the reason, and that "at 3, no wait, 4" comes back translated as said. Switch the workflow back and confirm the toggles return to their stored values.
- With both spoken edits on and gpt-oss-120b on Cerebras, say "eu queria fazer dois, não, três testes", "chegamos ponto final", "olá vírgula tudo bem ponto de interrogação", and "ele disse abre aspas estou pronto fecha aspas". Confirm each comes out in the target language with the correction, punctuation, and quotes applied, and that "hum" and "é..." are dropped. Then combine several in one dictation and note what it gets wrong; that case is known to be less reliable.
- With formatting commands on and an OpenAI-compatible provider, say "in quotes hello" and "entre aspas bom dia", with Streaming delivery off and on. Confirm the result keeps its quotation marks, and that an ordinary dictation never arrives wrapped in quotes.
- In a Translate workflow's Output section, turn each spoken edits setting off and confirm only its behavior stops. Confirm a Custom workflow is unaffected.
- After real dictations, confirm Home's stats, app names, and heatmap. Confirm Privacy > Keep usage stats stops counting and Delete clears them, and that `usage-stats.json` holds no words you said.

## Personal glossary

- Add a real name such as "Syrup" plus a known mishearing, dictate a sentence containing the mishearing, and confirm the exact spelling lands on the clipboard with OpenAI-compatible, Apple On-Device, and Codex CLI providers.
- With an empty glossary, confirm existing workflow instructions and outputs are unchanged and no vocabulary block is sent.
- Add more than 100 unique terms, confirm Settings shows "only the first 100 are sent — trim the list", and confirm prompt-side composition silently excludes term 101.
- Put a short single-line term (60 characters or fewer) on the clipboard, choose Add Glossary Term… from the menu, and confirm Settings opens on the Glossary tab with the term pre-filled and focused. Repeat with multiline and over-60-character clipboard text and confirm the draft is empty.
- Pending real-speech verification: confirm the first 100 exact glossary terms applied through `AnalysisContext.contextualStrings[.general]` can improve the pre-transformation transcript. Confirm mishearing hints remain prompt-only for Apple Speech + AI workflows and an empty glossary preserves the existing transcription path.
- In **Glossary > Replacements**, add a global **Heard** → **Replace with** pair (such as `my email` → `me@example.com`), quit and relaunch, and verify persistence in `replacementsV1` without altering `glossaryV1`. Dictate across both a Translate workflow and a Transcribe workflow and confirm the global replacement applies after the workflow's own **Corrections** and never cascades.
- With a glossary term that has a non-everyday **Sounds like** form (e.g., `Grafana` / `graffana`), an everyday form (`OAuth` / `those`), and a compound-split form (`TypeScript` / `type script`), dictate using **Transcribe** and using a downloaded speech model (such as Parakeet Ultra): confirm `graffana` → `Grafana` and `type script` → `TypeScript` replace locally while ordinary sentences containing `those` remain untouched.
- With 0 glossary terms and at least 1 global replacement, verify both **Import Glossary…** and **Export Glossary…** remain reachable from Glossary's empty state and Replacements header menu. Export to JSON, confirm the exported file contains both `terms` and `replacements`, then import JSON and CSV files (comma, semicolon, tab, with and without headers, and an invalid file). Confirm the summary/error alert shows clear counts with no user terms or paths, importing the same file twice reports nothing new, and editing a term updated by import does not revert to a stale draft.

## Permissions and automated checks

- In Privacy, confirm permissions rows for Microphone, Speech, Notifications, and Accessibility reflect Not requested/Granted/Denied/Restricted states as applicable.
- Use each Request/Open action and confirm it routes to the correct system prompt or System Settings pane.
- Run `script/ci_test.sh` to compile production and run the isolated suite.

## Revise Last Result

- Complete a successful dictation, invoke Revise last result from the menu, speak a short adjustment, click Finish revision, and confirm the revised output replaces the clipboard and last result exactly once.
- Revise the revised result and confirm the second adjustment applies to the first revision, with no earlier conversational context carried forward.
- Start a revision and provide an empty/whitespace-only adjustment; confirm Syrup reports "Nothing heard," preserves the previous last result, and leaves the clipboard untouched.
- Cancel while a revision is recording, transcribing, and transforming before delivery commits; confirm each cancellation preserves the previous last result and clipboard.
- With auto-paste enabled, confirm the result reaches the clipboard before the settled Command-V attempt. Cancel before that clipboard commit must preserve the previous result; cancel after the commit must not interrupt the pending paste or remove the success-history record.
- With no eligible result, confirm the menu item is disabled and the revise shortcut is a no-op. A failed revision may preserve an eligible base after the original success leaves the history cap.
- In Hold to talk mode, confirm the revise shortcut starts on key down and completes on key up. In Press to toggle mode, confirm the first press starts and the second press completes.
- While a dictation or revision is transcribing or transforming, press the revise shortcut and confirm it is inert rather than canceling or starting another run.
- Confirm the default ⌥⇧` revise shortcut registers alongside dictation on the current keyboard layout, remains visible beside the menu item, and can be changed with the General settings recorder.
- Confirm revision rows in Recent use the `↻` prefix and spoken adjustment as their title.

## Context-Aware Workflows

- Native app: select text in Mail or TextEdit and confirm both a context-enabled Voice workflow and a Selected text workflow capture it at hotkey press.
- Electron app: select text in Slack and record whether Accessibility exposes the selection; a miss must degrade according to the workflow input mode without crashing or touching the clipboard.
- Browser: select page text and confirm the captured selection is the text visible at hotkey press, not a later selection changed while dictating.
- PDF viewer: select PDF text and confirm Accessibility capture succeeds when the viewer exposes `AXSelectedText`, otherwise the documented empty-selection behavior applies.
- Focus a secure/password field and confirm capture returns empty; no secure value may appear in a prompt, notification, history, or log.
- Use a selection longer than 20,000 characters and confirm only the first 20,000 trimmed characters reach the run; `selection_capture` telemetry must contain duration only.
- For a context-enabled Voice workflow with no selected text, confirm dictation still completes and the once-per-launch notification says `No selected text — ran without context`.
- Revoke Accessibility, run a context-enabled Voice workflow, and confirm it proceeds without context with the once-per-launch grant-Accessibility notification.
- With Summarize Selection or Translate Selection and no selected text, confirm the run fails immediately with `No text selected`, without starting recording or transcription.
- With Accessibility unavailable for a Selected text workflow, confirm Syrup requests the existing Accessibility grant and fails without touching the clipboard.
- Run Selected text workflows in both Hold and Toggle modes; the first press must start transformation immediately, key-up must be inert, and no microphone indicator may appear.
- Cancel a Selected text run during transformation and confirm no clipboard write or history record is created.
- Enable Persist history, complete and fail contextual runs, then inspect Recent items and the history file: selected text must be absent, transcript fallback and Retry must be hidden, and transformation notifications must expose neither action.
- In the workflow editor, confirm Input offers Voice and Selected text; Voice shows the selection-context toggle and the Apple On-Device recommendation, while Selected text hides that toggle.
- Pair a context-bearing workflow with Apple On-Device and confirm the selection remains local; switching to a cloud provider must send it only for the active run.
- Confirm Reply Draft templates enable context, while Summarize Selection and Translate Selection templates use Selected text input.

## Streaming Delivery

- Run `script/ci_test.sh` before manual checks. Confirm the SSE parser, cumulative-snapshot adapter, inactivity tracker, typist, settings, and AppState streaming tests are included.
- In Delivery, confirm Type it as it arrives defaults off, sits directly under Paste into the active app, and is disabled with its explanatory caption while Auto-paste is off.
- With streaming off, confirm OpenAI-compatible and Apple On-Device runs keep the existing atomic clipboard-plus-paste behavior byte-for-byte.
- Enable Auto-paste and streaming, grant Accessibility, focus a normal text field, and use a cloud provider for a long paragraph. Confirm visible text begins before generation completes, the clipboard receives the complete normalized result exactly once, and no final duplicate Command-V occurs.
- Confirm Console/signposts contain `streaming_first_delta` plus delivery mode `streamed`, without prompt, transcript, result, endpoint, model, or clipboard content.
- Press Esc after visible streamed text begins. Confirm typing stops immediately, the already-typed prefix remains, no clipboard write occurs, and no history record is appended.
- Switch to another app mid-stream. Confirm Syrup never types into the newly focused app, reports the focus downgrade once, finishes generation, and places the complete result on the clipboard with delivery mode `streamed_partial`.
- Trigger Secure Event Input before a stream starts and confirm Syrup silently uses atomic delivery. Trigger secure input after streaming begins and confirm typing stops while the complete result still reaches the clipboard.
- Force a provider disconnect after at least one delta. Confirm typing stops, no clipboard write occurs, failed history/transcript fallback rules still apply, and the notification warns that partial text may remain.
- Select Codex CLI and confirm delivery remains atomic even when streaming is enabled.
- If Apple On-Device is available, confirm its cumulative FoundationModels snapshots appear once as deltas. Force or simulate a non-append-only snapshot before the typist flushes: the fresh atomic generation may paste normally. Repeat after a visible prefix: typing must stop, the fresh atomic generation must complete to clipboard/history, and no final paste may duplicate or overwrite that prefix.
- Type into Notes and Messages to assess autocorrect-heavy targets; confirm no final duplicate paste and record any app-specific mutation of synthesized text.
- Type Portuguese accents and emoji, including a multi-scalar emoji, and confirm Unicode chunks do not split visible graphemes.
- Repeat a streamed run in an Electron editor such as Slack and confirm focus pinning and final clipboard behavior match native apps.
- Confirm matching-wrapper removal, unmatched-leading-quote preservation, and multiple trailing-whitespace trimming match atomic output for quoted, unquoted, and quote-only responses at both the cadence and large-buffer flush boundaries.
- Measure the 50 ms cadence, 200-character flush threshold, 20-UTF-16-unit event chunk, and frontmost-app polling overhead. If empirical tuning changes these constants, update architecture and record the measurements together.

## Retired glossary learning

- On a Mac where an earlier build had glossary learning on, with recordings pending and the comparison model downloaded, install this build and launch it. Confirm `Application Support/Syrup/Recordings/` and `Application Support/Syrup/WhisperModels/` are gone, `History/`, `SpeechModels/`, `Secrets/`, and `usage-stats.json` are untouched, and `defaults read org.syrup.SyrupApp glossaryLearningEnabled` reports that the key does not exist. Glossary shows no learning section; suggestions left from before still offer Add and Dismiss, and both work.
- With a file inside it, make `Application Support/Syrup/Recordings/` undeletable (`chmod 500` on that folder), launch, and open Privacy: "Files from glossary learning" appears, Show in Finder selects the folder, and Delete Now reports that it couldn't delete them. Restore its permission (`chmod 700`), press Delete Now, and confirm the folder is gone and the row disappears.
- Dictate, revise, cancel, and fail a dictation, then confirm no audio file appeared anywhere under `Application Support/Syrup/`.

## Review fixes: manual acceptance checks

Automated checks use `script/test-isolated.sh`, which copies production components into a temporary project with an inert application entry point, a separate bundle ID, and ad-hoc signing. It avoids production hotkeys, startup cleanup, and model downloads. `script/ci_test.sh` builds the real app before running that suite.

The following checks require the signed production app and have not been established by the isolated suite:

- Cancel while microphone permission is pending, grant permission, and verify capture stays stopped. Immediately start another run after cancellation or a speech failure; verify it keeps its own status and microphone.
- Finish utterances with quiet final words and compare the transcript with the spoken phrase. Verify hold and toggle modes, selected microphones, denied speech permission, and missing locale models.
- With target pinning enabled, move between fields, browser tabs, windows, and apps during recording, transformation, and streamed typing. Verify typing stops and completion copies the full result. Repeat with pinning disabled for deliberate focus switching. Include secure fields and an editor that exposes incomplete Accessibility information.
- Use a streaming provider with auto-paste off. Confirm output appears in the existing cue and cancel leaves the clipboard unchanged. Turn the cue off and verify ordinary atomic delivery. Compare quoted output and revisions.
- During slow or unresponsive Accessibility selection reads, verify Esc and the menu remain responsive. Measure `selection_capture` and `hotkey_to_recording_started`; the configured deadline is 100 ms per AX message, not an end-to-end latency guarantee.
- Compare accurate and fast recognition with the same consented Portuguese, English, mixed-language, technical-vocabulary, and quiet-final-word fixtures. Record final-word accuracy and release-to-transcript/clipboard latency. Keep preview visibility constant. Do not claim an accuracy improvement from the setting alone.
- Compare cold/warm end-to-end latency; include the `first_visible_output` span for passive preview and direct typing. Storage microbenchmarks do not establish whole-app latency.

## Recovery and provider reliability checks

- Switch apps during a slow selection read, and change fields while the selected-text attribute is being read. Confirm replacement text never reaches a provider. Selected text input must fail; Voice with optional selection context must continue without that context and show a notice. Verify the source field, rather than a later focused field, also pins delivery.
- Return `finish_reason: length`, `content_filter`, and `error` from atomic and streamed endpoint fixtures, and a streamed chunk with an `error` object followed by `[DONE]`. Confirm no final clipboard write or success feedback. For direct typing, confirm the already-visible prefix remains with the partial-text warning. Repeat with `stop` and a missing reason to verify compatible success.
- Use an endpoint that ignores `stream: true` and returns JSON. Connection testing and default-preview dictation must both succeed. Return an explicit unsupported-stream parameter error and confirm one atomic fallback; authentication, rate limits, unrelated parameter errors, malformed SSE, and a midstream disconnect must not retry automatically.
- Simulate clipboard failure after complete atomic and preview generation. Confirm Copy result again retains the exact output through repeated copy failures and performs no extra model request, audio capture, or auto-paste. Successful recovery alone creates a success record and feedback. Verify revision recovery preserves the generated revision, and selection recovery history excludes the selected input.
- Cancel before delivery in each mode. Confirm no pending recovery result for the cancelled run, no clipboard write, and no new history entry. Verify failed-delivery recovery stays in memory when Persist history is enabled, until a successful explicit copy creates ordinary history.

## Checks carried forward from completed plans

- Recheck revised clipboard/last-result replacement, revise-of-revise, and Accessibility trust persistence in the current signed app. An older manual checklist reported unchanged revision output and repeated trust prompts; automated behavior checks alone do not close those live reports.
- Measure revision-only provider preparation with the final spoken adjustment, and large-glossary token pressure on Apple On-Device. Measure editor autocorrect and focus polling in native apps and Slack before changing typing constants.
- Confirm glossary export decodes as `GlossaryList`, including all terms/mishearings. User terms take priority over built-in tech vocabulary, deduplication is case-insensitive, and the combined Speech vocabulary is capped at 100. Disable Common tech terms and compare vocabulary composition.
- The old v6-v9 checklist recorded an accepted gap for a valid SSE delta followed by a transport `URLError`, and a fallback-error warning selected from received deltas rather than posted text. Do not infer those cases are settled from broader stream-failure tests; confirm the exact observable behavior if changing that path.
- Follow [RELEASE.md](RELEASE.md) for signing, notarization, extracted-ZIP verification, and current-artifact retention.


## Review correction checks

- Pause the hotkeys and confirm their combinations reach another app. Edit the main and workflow shortcuts while paused, then verify they remain inactive until resumed. Repeat with an active recording and confirm pause cancels it.
- Pause from the menu, turn on a Focus with the Syrup filter, and start **Revise last result** from the menu. Turn the Focus off while it records and again while it processes. Confirm the revision finishes and shortcuts stay paused.
- In **Dictation > Shortcuts**, record the Dictate shortcut in another field, then in a workflow's **Its own shortcut**. Confirm the field goes back to its previous shortcut, names Dictate, and Dictate still works from another app. Record a free shortcut and confirm the message goes away.
- Add a website route, then dictate on that site in Safari and in a Chromium browser. Confirm the cue names the routed workflow and the first word is kept. Freeze the browser (`kill -STOP <pid>`) and dictate again: recording starts at once, Esc still cancels, and the app, category, or default workflow runs. Resume it with `kill -CONT <pid>`.
- Route one website to a selected-text workflow and another to a voice workflow. On the first, confirm the microphone indicator never appears. Hold Right ⌘ there and confirm nothing runs.
- Start a slow connection test, edit the URL or model, and start another test. The earlier completion must not replace the current status. Repeat after changing or removing the saved key.
- Run Codex against a disposable account home and fixture endpoint. Confirm the invocation uses `--ephemeral` and creates no session transcript. Do not inspect personal Codex session contents for this check.
- With Codex CLI selected, run a selected-text workflow on text that asks the model to run a shell command and print a local file. Confirm the result is the transformed text, with no file contents, and that the CLI's stderr shows no tool call. A run on 2026-11-13 with codex-cli 0.167.2 translated such text as data.
- Use `OpenAISSEParsingTests`, `AudioFailureTests`, `ProviderCredentialTests`, and `HotkeyPauseTests` for synthetic CRLF, audio-overflow, credential-error, shortcut-registration, and connection-status cases. Live speech, TCC, editor delivery, and signed-app behavior still require the manual checks above.


## Delivery follow-up for 2026-11-01

The isolated paste-delivery tests passed. The following live checks remain unrun because verification prohibited real input events and clipboard access.

- Stream multiline output into a chat editor. Confirm each line break inserts a new line without submitting, including CRLF output.
- Verify Command-V with QWERTY, Dvorak, Colemak, Dvorak-QWERTY-Command, and a non-Latin input source with an ASCII-capable fallback.
- Verify atomic output types once in Chromium 155 and 156, while Chromium 157 and Electron-style `Versions/A` retain Command-V. Confirm a successful streamed run never delivers again.
- During typed delivery, change the focused field or enable secure input. Confirm typing stops and the complete clipboard result remains available.

## Release path checks for 2026-11-01

The isolated tests drive the release tail with synthetic buffer levels and a manual clock. These checks need a real microphone and remain unrun.

- In Hold to talk and Press to toggle, release while still saying a final word. Confirm the word is in the transcript, for dictation and revision. Include words that end in p, t, or k, such as "desk": the short silence before the final sound can last longer than a 20 ms buffer and end the release tail.
- Release after a clear pause. Compare `release_to_recorder_stopped` with a menu Finish revision stop on the same machine. The difference should stay within one buffer, about 20 ms.
- In a noisy room and with music playing near the microphone, confirm releases still finish, never later than 200 ms after release. Record which ones reach the deadline.
- With a 16 or 24 kHz Bluetooth headset microphone, record `release_to_recorder_stopped`. Buffers last about 20 ms there too, so a release after the last word should stop well before the 200 ms deadline.
- Dictate for two minutes with the built-in, a USB, and a Bluetooth microphone while the Mac is busy, for example building a project. Confirm no word is missing and the run does not fail with an audio overflow.
- With a two-input USB interface, dictate with the microphone on input 1, then on input 2, with every speech model in use. Confirm the transcripts match. Repeat with a stereo USB microphone.
- Press Esc right after a release. Confirm no clipboard write, no history record, and no provider request.
- During a long toggle dictation and a slow Codex CLI transformation, run `pmset -g assertions`. Confirm one Syrup `PreventUserIdleSystemSleep` assertion named `Syrup is processing a request`, and confirm it disappears after success, cancellation, and failure. A standalone probe on 2026-11-01 showed that options and reason produce exactly this assertion.
- Play music, turn on Lower other audio while recording, and dictate. Confirm the music drops when recording starts, stays low through the release, and returns before the success sound. Repeat with Esc during recording and during the release, a failed run, and a volume change made during recording, which must survive the restore. With the setting off, confirm the volume never changes.
- With the setting on, force quit Syrup while recording, relaunch, and confirm the output volume returns to its earlier level.
- In Hold to talk, tap the dictation and revise shortcuts briefly. Confirm no sound, notification, history row, or clipboard change, and that the menu bar icon and recording indicator return to idle. A deliberate hold must still start and finish a run. In Press to toggle, two quick presses must still run.


## Workflow routing and transcription

Automated evidence is in `docs/verification/2026-11-01-workflows.md`. These manual checks remain unrun. Use a verification bundle ID, isolated defaults, and test credentials. Do not launch the installed app or read or write the user's clipboard during automation.

- Open Workflows and select a workflow. Under When it runs, use Add App…. Choose an application and check its icon and display name. Choose it for another workflow and check that its row moves. Remove the assignment with the minus button. Check that an unavailable app remains removable by bundle ID.
- Use the primary shortcut in a routed app and an unrouted app. Verify the routed workflow cue caption, locale, and hold release or toggle stop. Dedicated shortcuts and Revise must ignore routing. Change a route and verify the next run uses it.
- Choose + > Transcribe. Under Output > Action, verify Transcribe and the Clean up fillers and spoken formatting toggle. Verify that Source, selection context, target, tone, instruction, and provider override controls are absent. Its menu bar has no target or tone quick controls.
- With no API key and a broken provider URL, dictate in an installed locale. Verify complete clipboard delivery, optional atomic paste, success sound, and history persistence opt-in. Streaming delivery must not stream transcription output. Revise must use the configured provider. Retry and transcript fallback must be absent.
- Dictate English and Portuguese filler/formatting examples. Disable cleanup and verify verbatim trimmed output. Cancel while recording and finalizing. Check no clipboard change or history entry.
- Downgrade on isolated defaults. The older build sees the retained V1 list; V3 workflows remain preserved for upgrade. Old-build edits do not merge back into V3.

## In-app updater

- Use two authorized signed, notarized builds and a higher feed build. Verify manual check, download, install, relaunch, and installed version.
- Enable automatic checks. Confirm a scheduled reminder is discoverable for this menu bar app and its temporary Dock presence ends with the update session. With **Show Syrup in Dock** on, confirm the Dock icon stays after the update window closes.
- Start dictation before a check and before installation. Confirm neither interrupts the run and deferred installation resumes after it finishes.
- Confirm the isolated test host never creates `UpdateController` or contacts the feed.

## Workflow corrections

- Add overlapping corrections, duplicate phrases, accented text, and a CJK-adjacent phrase. Verify longest match and stable tie order.
- Correct "open code" to "OpenCode" before "-based" and possessive "'s" or "’s". A "don" correction must leave "don't" and "don’t" intact.
- Change corrections during a run. Only the next run uses the change.
- Verify corrections in Translate, Transcribe with cleanup, and Transcribe without cleanup. Verify Selected text input stays unchanged.
- Restart with existing workflow settings and with a correction table. Verify persistence and no migration loss.

## Paste last

- Verify the shortcut has no initial binding, then record one in the Dictation tab.
- Deliver several results and a failure. Paste Last must choose the newest success and add no history entry.
- Retry an older failed revision after a newer success and fail the retry. Both Copy Last and Paste Last must select the newer success. With all successes evicted, verify the preserved revision fallback remains available.
- With automatic paste on, verify both Command-V and Chromium direct typing. With Accessibility off, verify the clipboard still gets the result and the existing permission notice appears.
- With automatic paste off, Paste Last must only copy the exact last result: no paste, no typing, and no sentence fit.
- With automatic paste on and Accessibility off, press Paste Last three times: the Accessibility notice appears once, and the copied checkmark shows every time. With an error still shown in the menu bar, Paste Last that copies replaces it with the checkmark.
- With automatic paste and target pinning on, dictate with no text field focused: the notice must say no text field had focus, not that the editor changed.
- Invoke during recording and processing. Verify no clipboard write or event. Change focus or start dictation during the paste delay and verify no delayed input.

## Spoken symbols

- In English Transcribe cleanup, dictate hashtag release, my underscore variable, and done comma thanks. Verify `#release`, `my_variable`, and `done, thanks`.
- Repeat with Portuguese equivalents, adjacent symbols, quotes, line breaks, and accented words.
- With both toggles on, check "done um comma thanks", "my um underscore variable", "bem ahn hífen vindo", and "e ahn barra ou". Expect "done, thanks", "my_variable", "bem-vindo", and "e/ou".
- Verify commas, colonel, hashtags, and words with combining marks do not match partial tokens.
- With symbols off, verify ordinary sentences containing "dois pontos", "barra", "underscore", and "hashtag" remain words. Disable cleanup independently and verify enabled symbols still expand. Translate and custom workflows have no symbols option.
- Load existing workflow blobs. Symbols must default off, including the built-in Transcribe template. Check the always-replaced word warning under the symbols toggle.

## Smart spacing

- Confirm the setting defaults off. With it off, verify delivery is unchanged and no caret read occurs.
- Enable automatic paste and spacing. Test after letters, digits, underscore, CJK characters, whitespace, and punctuation. The clipboard must contain the exact result in every case.
- Check after ❤️, 1️⃣, and a decomposed accented letter. Expect no prefix. A precomposed accented letter receives a prefix.
- Stream a single word, a short phrase, and more than 200 characters after a word. Each must post exactly one leading space while the clipboard retains only the result.
- Verify Command-V, direct typing, and streaming. Streaming must add at most one prefix, including empty initial chunks and fallback paths.
- Verify a selected range, secure field, unsupported editor, changed target, and slow AX response deliver without an unwanted prefix or event.
- Verify copy-only delivery never reads the caret. Supplementary characters that cannot fit the single-unit read use the unspaced fallback.

## Bluetooth microphone avoidance

- Select System default and make a Bluetooth headset the macOS default input. Verify the built-in microphone is used with avoidance on and the headset with it off.
- Close the lid. Verify a real external microphone wins, or Bluetooth remains when it is the only usable input.
- Save the Bluetooth microphone explicitly. Verify the choice remains with avoidance on and after restart.
- Verify Bluetooth LE, no built-in mic, missing saved devices, virtual and aggregate inputs, and non-Bluetooth defaults. Automated policy tests do not establish behavior on physical hardware.

## Sparkle helper signing regression

- Archive and export a local Developer ID build. Do not notarize for this check.
- Run `codesign --verify --deep --strict` on the exported app and on the app extracted from its ZIP.
- Inspect entitlements on Autoupdate, Updater.app, Downloader.xpc, and Installer.xpc. They must not inherit Syrup's audio-input, network-client, or get-task-allow entitlements. Autoupdate may retain Sparkle's application identifier.
- Build Debug with your own Developer ID signing and verify its nested signatures. No `--deep` signing flag is required in either configuration.

## First run

- Test a fresh install on a separate macOS account. Confirm the welcome window opens at launch and the Syrup window does not. Confirm a Mac with existing settings skips it.
- Quit midway and relaunch: it opens again. Close it or choose Skip setup and relaunch: it stays closed.
- Allow Microphone, Speech Recognition, and Accessibility from Permissions. Deny one and confirm the row offers Open Settings. Confirm allowing Accessibility turns on pasting.
- In Recipe, confirm the language starts from this Mac's language, and that The same language removes the Flavor step.
- In Flavor, save an API key, test the connection with a good and a bad endpoint, and confirm a failure stays on the page. Open Show Welcome Again with an existing setup: endpoint and model appear, and the key shows only as Saved.
- In Taste, hold the shortcut and confirm the result lands on the page and the clipboard, not as a paste. Switch to another app, dictate, and confirm it pastes there. Trigger a failure and confirm the message appears.

## Fn key

- Turn on Also dictate with the Fn key with Accessibility and Input Monitoring both off. In Hold to talk, hold Fn and release: it records and delivers. Tap it: nothing is delivered.
- In Hold to talk, double-tap Fn: recording starts and keeps going after release. Double-tap again: it stops and delivers. A single tap or a hold during that recording changes nothing. Tap then hold is an ordinary hold.
- In Press to toggle, a single Fn tap while idle does nothing. Two quick taps start recording, and one tap stops and delivers. A slow second tap does not start. A tap during Transcribing or Translating changes nothing. Double-tapping to stop must not start a new recording.
- With Dictation's shortcut set to Press Fn Twice, confirm a double-tap also starts macOS Dictation, as the caption warns. With another shortcut, it does not.
- Use Fn+Delete, Fn+arrow, and Fn+F1 in both modes: dictation must not continue or start. Do the same with Fn+Option.
- Click into a shortcut recorder and press Fn: dictation must not start. Pause the hotkey and turn the option off: Fn does nothing.
- Turn the Fn option off during a recording Fn started, in both modes and while latched: the recording is cancelled and the clipboard is unchanged. Turn it off during a recording the dictate shortcut started, or during Transcribing: the run goes on and delivers. Before 1.1 an Fn hold or toggle recording kept going.
- Double-tap Fn to latch, then press Esc: the run is cancelled and Home stops showing "Double-tap Fn to finish". Latch again and finish with a double-tap: it delivers. This checks that the latch still works; Fn's leftover state after a run ends (F2, F3) needs event orders a real keyboard rarely produces, because any key pressed while Fn is down counts as Fn with another key, so `FnShortcutFixTests` covers it.
- Test a built-in keyboard and an external Apple keyboard. A external keyboard that does not send Fn sends no Fn event to macOS, so Fn is expected to do nothing there. With “Press globe key to” not set to Do Nothing, confirm the caption describes what happens.


## Caret fit

- With Match the sentence at the cursor on and automatic paste off, put the cursor in the middle of a sentence in TextEdit, Notes, Mail, Slack, and Chrome, dictate, and press Command-V: the first word is lowercase and no period appears before the following text. Repeat with automatic paste on: Syrup's paste gives the same text.
- Dictate at the start of an empty field, after a period, after a colon, and on a new line: the result keeps its capital. Dictate at the end of a field: the final period stays.
- Start a dictation with "I", an acronym, a glossary term, and a person's name mid-sentence: none of them is lowercased. End one with "etc." before following text: the period stays.
- Check History and Copy Last: they hold the original result with its capital and period. Use Paste Last in a different field: it fits to that field.
- Select a phrase mid-sentence and dictate over it: the fit uses the text around the selection. Turn on streaming delivery and repeat one mid-sentence case: the typed text and the clipboard match.
- Remove Syrup's Accessibility permission: the option is unavailable and the clipboard gets the original result. With the option off and smart spacing on, smart spacing still adds one space after a word in TextEdit, Chrome, and an Electron app. In a password field nothing is fitted or spaced.

## Early transformation

- In Models, turn on Start writing during a pause with Apple On-Device and an Apple speech workflow. Dictate a sentence, stay quiet for about a second, then release: in Console, category `PipelineMetrics`, the run logs `pause_transformation=hit` and a shorter `release_to_clipboard` than the same sentence released right away. Clipboard and history get one result.
- Speak again after a pause before releasing: the run logs `miss` or a new attempt, and the delivered text includes the last words. Press Esc during the quiet hold and while processing after release: nothing reaches the clipboard.
- With an OpenAI-compatible endpoint at `http://localhost:11434/v1`, repeat the hit case. Switch to a cloud endpoint, Codex CLI, a Parakeet workflow, Revise, Transcribe, and a selected-text workflow: none logs a `pause_transformation` line, each still delivers normally, and the note under the toggle matches.
- With the setting off, every voice run still logs `quiet_before_release_ms`. Record the values for a week of normal use before deciding on a default.

## Mishearing suggestions

- In Glossary, use one term's check button and then Check All with Portuguese (Brasil) and English workflows present. Each term shows suggestions, recognized correctly, or the missing prerequisite. Add one suggestion: it appears in the term's mishearings and in the next run's prompt. Dismiss another: it does not return while Syrup stays open.
- Confirm a suggestion made of everyday words carries a warning. Start a dictation during a check: the check stops and the dictation runs at normal speed.
- With Speech recognition denied, a language model not installed, and no voice for a language, confirm each state names the fix and nothing downloads or prompts.

## Menu-bar pickers, recording cues, double-Esc guard, and transient clipboard

- Open the menu bar dropdown across Translate (Voice), Polish (Voice and Selected text), Transcribe / Custom (Voice), and Summarize Selection (Selected text): confirm **Microphone** appears for all workflows, **Dictation** appears for all Voice workflows and hides for Selected-text workflows, **Target** appears only for Translate workflows, **Intensity** appears only for Polish workflows (in Target's slot), and **Tone** appears for both Translate and Polish workflows and hides for Custom and Transcribe workflows.
- Plug in and unplug a USB or Bluetooth microphone while Syrup runs: confirm both the menu bar **Microphone** picker and **Dictation > Input** update live without blocking the UI, and unplugging the selected device shows `"Missing microphone"` (after initial scan) while keeping fallback capture working.
- In **Delivery > Sound**, test **When recording starts**, **When recording stops**, **When a result is ready** (`No sound` plus each `SuccessSound`), their play preview buttons, and the **Sound volume** slider. Confirm completion `No sound` still allows start/stop cues, previews skip while recording or at volume 0%, short hold taps (<300 ms) remain completely silent even with start/stop cues on, and with **Lower other audio** on the stop cue plays after capture finishes and output volume begins restoring.
- Start a toggle dictation and speak past 30 seconds: confirm the cue caption shifts from `"esc to cancel"` (>5 s) to `"Esc twice to cancel"` (≥30 s). Press Esc once: confirm recording continues, the live transcript stays intact, the cue reads `"Press Esc again to cancel"`, the menu bar icon changes to `escape` (also visible with the recording wave disabled), and the menu bar status reads `"Press Esc again to cancel"`. Wait 4 seconds without pressing Esc again and confirm recording continues and returns to normal; press Esc twice within 4 seconds and confirm it cancels cleanly without touching the clipboard. Also verify single Esc still cancels immediately under 30 seconds, during a release tail, and during transcribing/translating, and that **Pause Shortcuts** cancels immediately past 30 seconds.
- In **Delivery > The result**, turn on **Ask clipboard managers to skip Syrup copies** (verify it stays independent of Accessibility and auto-paste). Run a dictation and a manual **Copy last result**: confirm `⌘V` still pastes normally while a clipboard manager that honors `org.nspasteboard.TransientType` (e.g. Maccy, Raycast, Paste) skips storing the copy. Turn the toggle off and confirm copies reappear in the clipboard manager.

## Polish workflow

- In **Workflows**, create a workflow from `+ > Polish`: confirm it uses the pink `pencil.line` tile, **Action: Polish** (`"Polishes text in its original language, without translating."`), **Intensity: Standard**, **Tone: Neutral**, and reads `"give it a standard polish in a Neutral tone"` in the sentence header. Confirm any previously saved Custom workflow named `"Polish"` stays Custom untouched.
- Switch between **Light**, **Standard**, and **Heavy** intensity and change **Tone** (including entering a **Custom tone** draft) in both the workflow editor and the menu bar dropdown: confirm switching the menu bar **Tone** picker from Custom to a preset and back to Custom preserves the custom tone text, and switching the editor's **Action** between Translate and Polish preserves the workflow's tone preset and custom tone text.
- Run a voice Polish dictation in Portuguese and in English: confirm the output stays in the spoken language without translating, the menu bar status reads `"Polishing"` during transformation, and a simulated provider failure offers both **Retry Polish** (rebuilding with the current glossary) and **Copy transcript instead**.
- Enable **Handle self-corrections** and **Follow formatting commands** on a capable provider (e.g. OpenAI-compatible or Codex CLI), dictate a Polish phrase with `"in quotes"` / `"entre aspas"`, and test both atomic and streaming delivery: confirm the requested quotation marks survive in the output and stay in the speaker's language. Switch the workflow's provider to Apple On-Device and confirm both spoken-edit toggles disable without clearing the stored preferences.
- Test Polish with **Source: Selected text** and with **Voice + Include selected text**: confirm selected-text Polish skips the microphone and omits spoken edits, and that contextual runs exclude the captured selection from history and disable Retry.

## Named OpenAI-compatible provider profiles

- In **Models**, switch the global writing provider to **Apple On-Device** or **Codex CLI** and confirm **Provider profiles** stays visible below it. Click **Add Profile**, edit its Name, Base URL, and Model, save an API key (verifying it shows only `Saved` and never populates the field), and run **Test Connection**. In a Debug build launched with `.env` overrides, confirm a named profile's **Test Connection** and runs never inherit the `.env` endpoint or key.
- Assign a workflow to the named profile in **Workflows** (editor picker and sentence menu). Verify **Spoken edits** uses the profile's endpoint for the Cerebras `gpt-oss-120b` check, **Models > Start writing during a pause** reflects whether the profile's URL is loopback, **Privacy > What leaves this Mac** lists the workflow with the profile's display name and host only (no full URL path or credentials), and **Home** surfaces a setup warning if the active workflow's profile is misconfigured or missing.
- Dictate, run **Revise last result**, run a selected-text workflow, and run **Run again with workflow…** on a profile-backed workflow. Trigger a provider failure and confirm both the menu bar and History **Retry** menus offer **Retry** on the original profile plus explicit alternatives including **OpenAI-compatible (Default)** and other named profiles.
- Delete a profile referenced by one or more workflows from **Models > Provider profiles**: confirm the alert names the affected workflow count and notes key removal, confirm the profile's `profile-<uuid>.secret` file is deleted from `Application Support/Syrup/Secrets/`, and confirm affected workflows switch to **OpenAI-compatible (Default)** while keeping `.openAICompatible`.

## Portable configuration export and import

- In **General > Configuration**, click **Export Configuration…** and save `syrup-configuration.json`. Inspect the file and verify it contains workflows (including app routing, delivery overrides, and workflow corrections), glossary, replacements, non-secret provider profiles, and the 31 portable preferences — and contains zero API keys, history, usage stats, privacy opt-ins, CLI paths, or microphone IDs.
- Import a Glossary JSON export through **General > Import Configuration…** and confirm the alert redirects you to the **Glossary** tab without modifying settings.
- Modify settings, add an API key for the default server or a profile, and attempt to import a configuration that changes that keyed endpoint's URL: confirm the import is refused before confirmation with the credential-conflict message and leaves settings and secrets untouched.
- Import a valid configuration (with no credential conflict) while idle: confirm the confirmation dialog lists exact counts and states what stays untouched; cancel once to confirm nothing changes, then confirm and verify workflows, glossary, replacements, provider profiles, preferences, hotkeys, and Fn-key state update immediately while stale Glossary/Models drafts reset and API keys, history, usage stats, privacy settings, shortcuts, and microphone stay intact. Confirm **Import Configuration…** is disabled while a dictation is active.

## Hybrid hotkey mode and Right ⌘ / Right ⌥ modifier triggers

- In **Dictation > Shortcuts**, switch **Shortcuts work by** to **Hybrid** (`"Tap to toggle hands-free, or hold to talk"`). Verify **Onboarding > Taste** shows `"Try it now. Tap or hold"`.
- In **Hybrid** mode with the primary shortcut, a dedicated workflow shortcut, and the Revise shortcut:
  - Hold for ≥300 ms while speaking and release: confirm capture finishes on release and delivers (with start cue playing immediately if enabled).
  - Tap briefly (<300 ms) and release: confirm recording stays active hands-free, the recording cue caption updates in place to `"Press again to finish"` (combining with non-active workflow / `"Revising last result"` captions) **without** resetting the live transcript, audio wave level, or elapsed recording timer, and Home shows `"Recording hands-free. Press the shortcut again to finish."`. Press the same shortcut again to stop and deliver; confirm pressing a different workflow shortcut or Revise is ignored while latched.
  - Invoke **Revise last result** from the menu bar dropdown while in Hybrid mode: confirm it starts latched immediately and that pressing the Revise shortcut once (or clicking **Finish revision**) stops and delivers.
  - Press Esc (and verify double-Esc confirmation past 30 seconds) and **Pause Shortcuts** while latched in Hybrid mode: confirm cancellation leaves the clipboard untouched.
- In **Dictation > Shortcuts**, test **Also use a modifier key** across **Off**, **Fn**, **Right ⌘**, and **Right ⌥** with both **Accessibility** and **Input Monitoring** denied/off (verify zero new macOS permission prompts appear). Confirm the context-sensitive disclosure tip switches cleanly between the Fn Keyboard Settings tip and the Right ⌘ / Right ⌥ tip (mentioning 300 ms hold, double-tap hands-free, chords, and third-party/AltGr keyboards).
- With **Fn** selected in **Hybrid** mode: confirm Fn keeps hold + double-tap-latch semantics (single tap is silently discarded and never single-tap-latches; holding ≥300 ms delivers; double-tap latches and double-tap stops).
- With **Right ⌘** selected in **Holding** or **Hybrid** mode:
  - Use normal shortcuts with Right ⌘ (`Right ⌘+C`, `Right ⌘+V`, `Right ⌘+Tab`, `Right ⌘+click`, and `Right ⌘` held while scrolling with trackpad momentum): confirm zero cue flash, zero orange mic dot blink, zero audio ducking, and normal macOS/app shortcut execution; confirm trackpad scroll momentum coasting while holding Right ⌘ alone does **not** cancel an active dictation.
  - Hold **Left ⌘** alone for >1 second: confirm Syrup ignores it completely.
  - Hold **Right ⌘** alone for ≥300 ms: confirm recording starts once the indicator appears (with start cue playing immediately if enabled), releasing finishes and delivers, and releasing before 300 ms does nothing.
  - Double-tap **Right ⌘** cleanly from idle: confirm recording latches hands-free (`"Double-tap Right ⌘ to finish"` in cue and Home) and stops on the next double-tap (ignoring single taps, holds, and chords while latched).
  - Make a **Selected text** workflow active, hold **Right ⌘** alone for >1 second: confirm it does **not** trigger the selection workflow; double-tap **Right ⌘** deliberately and confirm the selection workflow runs once cleanly without latching.
- With **Right ⌥** selected:
  - Press `Right ⌥ + \`` (default Dictate shortcut) and `Right ⌥ + ⇧ + \`` (default Revise shortcut) in Holding, Pressing twice, and Hybrid modes: confirm Carbon shortcuts take priority cleanly without a stuck or conflicting Right ⌥ run.
  - Repeat left/right isolation with **Left ⌥**, chords, hold qualification, and double-tap latch.
  - On a third-party or ISO keyboard that merges Right ⌘ with Left ⌘ or maps AltGr to Control+Option, verify the limitation matches the Settings disclosure note.
- In **Pressing twice** mode with **Right ⌘** or **Right ⌥**: start a dictation with the Carbon Dictate shortcut, then tap Right ⌘ / Right ⌥ once: confirm the stray tap does **not** stop the Carbon-started recording. Start a dictation by double-tapping Right ⌘ / Right ⌥, then tap once to stop and confirm it stops and delivers.
- Switching **Also use a modifier key** (or turning it **Off**) while holding the key or during a modifier-started recording: confirm an already-held key does not misfire on enable/switch, and disabling or switching away cancels a capturing modifier-owned recording while sparing release tails and Carbon-started runs.
- In **General > Configuration**, verify exporting with Holding/Pressing twice + Off/Fn writes `"schemaVersion": 1` (omitting `modifierTrigger`, 31 preferences) while exporting with Hybrid or Right ⌘ / Right ⌥ writes `"schemaVersion": 2` (including `modifierTrigger`, 32 preferences), and confirm importing round-trips both cleanly.

## Pre-recording keyboard workflow switcher HUD

- In **Dictation > Shortcuts**, verify **Switch default workflow** starts unbound. Assign a shortcut (e.g., `⌥⇧W`) and confirm it triggers from another app (such as TextEdit or Safari) without activating Syrup or moving the active app's focus, and without triggering any new TCC / Accessibility / Input Monitoring prompts.
- Open the switcher HUD via the shortcut and via **Switch workflow…** in the menu bar dropdown:
  - Navigate with `↑` / `↓`, `Tab` / `⇧Tab`, and `Ctrl-P` / `Ctrl-N` (confirming wrap-around and that the checkmark stays on the current default while the highlight moves), confirm with `Return` or keypad `Enter`, and press `1`–`9` (including top-row digits and keypad digits, plus AZERTY if applicable) to select directly. Confirm the default workflow updates, its dictation locale warms up, and **no** dictation starts.
  - Test `Esc`, clicking outside the HUD, switching apps (`⌘Tab`), switching Spaces, and pressing the switcher shortcut a second time: confirm the HUD dismisses cleanly without changing the default workflow. Confirm pressing `⌘Q` while the HUD is open does **not** quit Syrup.
- Configure a per-app route for a frontmost app (e.g., Safari → Summarize), then open the switcher HUD while that app is frontmost: confirm the informational banner reads `"Dictate in this app stays on <Workflow>. This changes the default."` and that picking another workflow changes the global default without altering the app route.
- While the switcher HUD is open, start a dictation (via Carbon shortcut or Right ⌘ / Right ⌥ hold): confirm the HUD dismisses immediately before the run begins. While a dictation, revision, or Paste Last is active, press the **Switch default workflow** shortcut (including during a Right ⌘ / Right ⌥ hold): confirm the HUD does **not** open and the active recording is **not** cancelled.

## Optional interactive recording cue

- In **Dictation > While you speak**, verify **Show Finish and Cancel on the recording wave** defaults **Off**, is indented beneath **Show the recording wave**, disables when **Show the recording wave** is off, and shows the caption `"On this Mac. Cancel discards immediately, even on long recordings."`. Export configuration in **General > Configuration** and confirm `interactiveRecordingCue` is excluded from the exported JSON.
- With **Show Finish and Cancel on the recording wave** **Off**, start a dictation and click around and across the floating recording wave: confirm the cue remains 100% click-through with zero child window.
- Turn **Show Finish and Cancel on the recording wave** **On** (keeping Accessibility and Input Monitoring off to verify zero new permission prompts):
  - Start a voice dictation in another app (e.g., TextEdit or Notes): confirm the wave margins outside the two compact trailing buttons remain click-through, and clicking **Finish** (checkmark) works on a **single first-mouse click** without activating Syrup or stealing focus from the target editor. Confirm a quick (<300 ms) Finish click still delivers (skipping short-hold discard) and clicking Finish during a release tail cuts the tail short immediately.
  - Double-click the **Finish** button rapidly while recording: confirm Finish vanishes immediately on the first click while **Cancel** stays fixed in its rightmost slot (turning the former Finish spot click-through), so the second click never cancels the in-flight transcription/transformation.
  - Start a dictation and hold past 30 seconds, then click **Cancel** (×) once: confirm it discards immediately (bypassing keyboard double-Esc confirmation) without touching the clipboard. Also test **Cancel** during transcription and transformation (including on a **Selected text** workflow, which shows Cancel only) and verify dragging off a button before releasing leaves the run intact.
  - Hold **Right ⌘** (or **Right ⌥**) to record, keep holding it, and click **Finish** or **Cancel** on the cue: confirm clicking the cue does **not** trigger a modifier-chord cancel, Finish delivers cleanly while the key is still held, and releasing the key afterward does not misfire. Also confirm clicking **outside** the cue while holding Right ⌘ still cancels as a normal `⌘+click` chord, and pressing `Right ⌘ + C` still cancels.
  - Turn **VoiceOver** on during an interactive recording and processing run: confirm VoiceOver can navigate to `"Finish recording and deliver"` and `"Cancel and discard recording"` / `"Cancel processing"` independently of the wave/transcript label.

## Automation (Shortcuts, `syrup://` deep links, and `syrup` CLI)

- **Shortcuts, Spotlight, and Focus filter:**
  - Open Apple Shortcuts and verify Syrup's actions appear: **Start Dictation**, **Stop Dictation**, **Toggle Dictation**, **Cancel Dictation**, **Switch Workflow**, **Set Shortcuts Paused**, and **Transform Text**, with no action that reads last results or selected text. Confirm none of them bring Syrup to the foreground (`supportedModes == .background`).
  - Run **Start Dictation** (with no workflow selected while a per-app route exists for the frontmost app) and verify it uses the active workflow (not the app route) and can be stopped with either **Stop Dictation** or the primary Dictate hotkey. Verify starting a Selected-text or selection-context workflow fails cleanly without reading Accessibility.
  - Run **Transform Text** on a voice workflow and a selected-text workflow: confirm the transformed text is returned to Shortcuts while the clipboard, History, `lastResult`, Usage Stats, and recording cue stay untouched, and verify a Transcribe workflow returns a clear error.
  - Configure a macOS Focus with **Syrup** Focus filter set to **Pause shortcuts**: enter Focus while manually unpaused (confirm shortcuts pause), pause manually during Focus, then exit Focus and confirm the manual pause stays active.
  - Check Spotlight / Siri suggestions and confirm only the parameterless dictation shortcuts appear — user workflow names are never donated.
- **Opt-in `syrup://` deep links:**
  - In **General > Automation**, verify **Allow syrup:// links** and **Let links start dictation** default **Off**, and that **Let links start dictation** is indented and disabled while the master toggle is off. Confirm exporting portable configuration excludes `allowDeepLinks`, `allowDeepLinksToStartDictation`, and `allowCommandLine`.
  - With **Allow syrup:// links** off, run `open "syrup://settings"` and `open "syrup://start"` in Terminal: confirm Syrup takes no action and shows no notification spam.
  - Enable **Allow syrup:// links** (keeping **Let links start dictation** off): test `open "syrup://settings"`, `open "syrup://workflow?name=<Workflow>"`, `open "syrup://pause"`, and `open "syrup://resume"`; confirm `open "syrup://start"` is dropped silently. While manually paused, confirm `open "syrup://resume"` does **not** unpause shortcuts.
  - Start a recording with your physical hotkey, then trigger `syrup://stop`, `syrup://cancel`, `syrup://pause`, and `syrup://workflow?name=...`: confirm the active physical-hotkey dictation is completely unaffected.
  - Enable **Let links start dictation** (with global auto-paste on and Accessibility granted): trigger `open "syrup://start"`, speak, and trigger `open "syrup://stop"` — confirm the macOS microphone indicator appears and the result copies to the clipboard without auto-pasting. Test cold-launching Syrup via `open "syrup://settings"` while Syrup is quit.
- **Opt-in `syrup` CLI (`Contents/Helpers/syrup`):**
  - In **General > Automation**, verify **Allow the syrup command** defaults **Off**, copy the helper path with **Copy Path**, and inspect **Copy Install Command** (`mkdir -p "$HOME/.local/bin" && ln -s '<path>' "$HOME/.local/bin/syrup"` — no `sudo`, non-overwriting). If testing a downloaded build under `/AppTranslocation/`, confirm the install command is replaced by the translocation notice.
  - With the toggle off, run `syrup status` and verify exit code `3` and no socket file at `~/Library/Application Support/Syrup/Control/control.sock`.
  - Turn **Allow the syrup command** on, verify `~/Library/Application Support/Syrup/Control` is mode `0700` and `control.sock` is mode `0600`, and test `syrup --version`, `syrup status`, `syrup --json status`, `syrup workflows`, `syrup switch <name>`, `syrup start`/`syrup stop`, `syrup pause`/`syrup resume`, `echo "hello" | syrup transform -n`, and `syrup settings`. Verify a Release build rejects `--socket`.
  - Cancel a long `syrup transform` with `Ctrl-C` and verify the in-flight transformation cancels promptly. Run one that takes longer than 2 minutes and verify it still prints its result. Turn **Allow the syrup command** off (and also quit Syrup while on) and confirm `control.sock` is unlinked immediately.

## Audio and microphone controls (A2, A4, A5)

- **Other audio while recording (A5):**
  - Play music and test **Dictation > While you speak > Other audio** across **Keep playing**, **Lower**, and **Mute**. Verify normal completion, Esc cancel, a failed run, and force-quit + relaunch under each mode.
  - Under **Mute**, confirm macOS shows its mute state (without changing the user's volume level), confirm Syrup's start sound is muted while the completion sound plays after unmute, and test unmuting or pressing volume keys mid-recording (confirming the user's unmute/volume change survives restore).
  - Test on an already-muted Mac (confirm Syrup never unmutes it after recording), on a device with no settable mute control such as HDMI (confirming volume-0 fallback or clean no-op), and on a per-channel output device if available.
  - Configure a voice workflow's **Input > Other audio** override (**Mute** over global **Keep playing**, and **Keep playing** over global **Lower**); confirm editing the global mode or workflow override mid-recording leaves the active run unchanged and restores once, and verify **Selected text** workflows hide the row and never alter system audio.
- **Raise microphone volume while recording (A4):**
  - Enable **Dictation > Microphone > Raise microphone volume while recording** and lower the active microphone's input volume in System Settings > Sound. Dictate on the built-in mic, a USB mic with settable gain, a fixed-gain/non-settable USB or virtual mic, and a Bluetooth headset; confirm settable mics jump to 100% after capture starts without adding start latency and restore on stop, `< 300 ms` hold discard, Esc cancel, failure, and force-quit + relaunch.
  - Move the macOS input volume slider mid-recording and confirm the user's chosen level survives restore. Confirm whether `VirtualMainVolume` is settable in input scope on each tested hardware device.
- **Starred priority and excluded microphones (A2):**
  - In **Dictation > Microphone > Microphones**, star two microphones, reorder them with Move up/down, verify the Input picker changes from **System default** to **Starred, then system default** with `★ ` prefixes, unplug the #1 starred mic and confirm dictation falls through to #2 while #1 stays listed as **Not connected**, then replug #1 and confirm it regains priority.
  - Exclude the macOS system default microphone and confirm dictation routes to a non-excluded fallback without recording from the excluded device. Exclude the currently selected manual microphone and confirm the selection resets to automatic.
  - Exclude every connected microphone: confirm the menu bar shows **All microphones excluded** and triggering dictation fails immediately with `"Every available microphone is excluded. Include one in Dictation settings."`.
  - Test closed-clamshell dictation with a starred external microphone, verify Menu Bar and Settings stay synchronized across hot-plug events, and navigate the Microphones list with VoiceOver to verify priority, connection status, and per-device button labels.
- **Portable configuration compatibility (K1 schema 3):**
  - Export configuration with global **Keep playing** / **Lower** and no workflow audio overrides (confirm schema 1 or 2, clean import into older builds), then export with global **Mute** or a workflow audio override (confirm schema 3, 33 preference keys, refused as newer version by older builds, and clean round-trip on this build). Confirm `raiseMicrophoneVolumeWhileRecording` and `microphonePreferencesV1` (and hardware UIDs) never appear in exported JSON.

## Few-shot examples, prompt inspection, and category routing (C5, C7, D3)

- **Structured few-shot examples on custom workflows (C5):**
  - In **Workflows**, select or create a **Custom instruction** workflow and confirm the **Examples** section appears beneath **Output** (and is hidden on Translate, Polish, and Transcribe workflows).
  - Add several **Spoken input** / **Expected output** pairs plus one incomplete draft (only one field filled), confirm the incomplete-rows caption appears, duplicate the workflow (confirm examples copy over), and run a dictation: confirm the model follows the valid examples while skipping the incomplete row, and verify zero example text appears in Console logs.
  - Add up to 20 examples and confirm **Add Example** disables at the cap; switch the workflow action to **Translate** or **Polish** and confirm examples clear cleanly.
  - Trigger a provider failure on a custom workflow with examples, edit your glossary, and **Retry**: confirm the retried prompt includes both the saved examples and the updated glossary.
- **Inspect & copy composed prompt in History detail (C7):**
  - Complete Translate, Polish, Custom (with examples), Revision, Voice + selected text, Selected text, Transcribe-only, and failed AI runs, then expand each row in **History** and **Home > Recent**.
  - Confirm **Prompt sent** appears collapsed by default on every AI-transformed row (including failures) and is absent on Transcribe-only rows. Expand it and confirm selectable monospaced text matches the exact composed prompt, click **Copy prompt** (and right-click **Copy Prompt**), and verify the prompt lands on the clipboard without pasting or appending a history entry.
  - On Voice + selected text and Selected text rows, confirm **Prompt sent** displays `"Captured selection context was omitted and is never saved."` and neither the UI nor `Application Support/Syrup/History/history.json` (with Persist history on) contains the highlighted selection text.
- **App-category automatic workflow routing (D3):**
  - In **Workflows > When it runs**, toggle **Mail**, **Messaging**, **Coding**, **Terminal**, **Browsers**, and **Notes & Docs** across workflows with Accessibility/Input Monitoring off (verifying zero new macOS permission prompts). Confirm routed categories appear as compact badges in the Workflows sidebar, and confirm a category routed to another workflow shows `"Currently routed to <Workflow> — turning on moves it here"` and reassigns cleanly when toggled on.
  - Route **Coding** to Workflow A and add Xcode (`com.apple.dt.Xcode`) as an individual app on Workflow B: dictate in Xcode (confirm Workflow B runs), in VS Code or Cursor (confirm Workflow A runs), and in an unmatched app (confirm the active default workflow runs). Open the **Workflow Switcher HUD** while in a category-routed app and confirm the route note names the category-routed workflow.
  - Delete a workflow with routed categories and confirm the confirmation mentions apps and categories and its category routes clear cleanly.
- **Portable configuration compatibility (K1 schema 4):**
  - Export with empty examples and empty category routing (confirm schema 1, 2, or 3 with no `examples` or `categoryRouting` keys in JSON). Add custom workflow examples or a category route, export again, confirm `"schemaVersion": 4`, and import onto a fresh settings store to verify full round-trip persistence.

## Direct typing, Dictate & Send, rebindable Cancel, and left-click menu bar mode (F6, F7, G4, G6)

- **Type instead of pasting (`F6`):**
  - In **Delivery > The result**, confirm **Type instead of pasting** defaults **Off**, disables when no workflow pastes, and shows `"Types characters directly instead of pressing ⌘V. Always skips password fields."`. Export configuration in **General > Configuration** and verify `typeInsteadOfPaste` is excluded.
  - Enable **Paste into the active app** and **Type instead of pasting**, grant Accessibility, focus a normal editor (e.g., TextEdit or Notes), and run a dictation (including accented Portuguese characters and multiline text): confirm characters type directly without pressing `⌘V`, the clipboard still receives the complete result, and toggling the switch mid-recording takes effect only on the next run.
  - Focus a macOS password / Secure Event Input field with **Type instead of pasting** on: confirm zero characters are typed into the password field, the clipboard receives the result, and the secure-input notice appears.
- **Dedicated Dictate & Send shortcut (`F7`):**
  - In **Dictation > Shortcuts**, verify **Dictate & Send** starts unassigned with its safety caption explaining it pastes into the same active app and presses Return (requires auto-paste + Accessibility). Assign a shortcut (e.g., `⌥⌃↩`) and test it across **Holding**, **Pressing twice**, and **Hybrid** modes in a chat app (e.g., Messages or Slack): confirm the text pastes (or types when `F6`/streaming is on) and sends with a single unshifted Return.
  - Turn **Stay in the original editor** (`pinDeliveryTarget`) **Off**, start **Dictate & Send** in App A, then switch to App B before release/delivery: confirm Return is **never** sent to App B even when pinning is off.
  - Run **Dictate & Send** with auto-paste off (or on a Copy-only workflow), without Accessibility trust, or into a Secure Event Input field: confirm Return is **never** sent. Run the regular **Dictate** shortcut and confirm it never presses Return.
- **Rebindable Cancel shortcut (`G4`):**
  - In **Dictation > Shortcuts**, verify **Cancel** defaults to **Esc** (`Default: Esc` beside the recorder). Confirm default behavior cancels active runs on `Esc` (and arms the >30 s double-Esc confirmation with `"Esc twice to cancel"` / `"Press Esc again to cancel"`).
  - Bind **Cancel** to a custom shortcut (e.g., `⌘.`), then start a dictation while Vim or Terminal is frontmost: press `Esc` and confirm `Esc` passes straight through to Vim/Terminal without cancelling Syrup! Confirm the recording cue shows `"⌘. to cancel"`, past 30 s shows `"⌘. twice to cancel"`, pressing `⌘.` once past 30 s shows `"Press ⌘. again to cancel"`, and pressing `⌘.` again within 4 s cancels cleanly. Confirm `⌘.` works normally in other apps whenever Syrup is idle or paused.
  - Clear the **Cancel** recorder (`×`) and confirm it immediately returns to `Default: Esc` and restores scoped `Esc` cancellation.
- **Optional left-click menu bar icon to record (`G6`):**
  - In **Dictation > Shortcuts**, verify **Click menu bar icon to record** defaults **Off** and is excluded from portable configuration export.
  - Toggle **Click menu bar icon to record** **On** and **Off** several times: confirm there is **never** a duplicate Syrup icon in the menu bar, and verify **Open Syrup…** / reopening the app, microphone hot-plug monitoring, history pruning, idle speech-model unloading, and **Quit** cleanup continue working seamlessly.
  - With **Click menu bar icon to record** **On** (including after quitting and cold-launching Syrup while it is **On**):
    - Left-click the menu bar icon from another app (e.g., TextEdit): confirm Syrup does not steal focus, starts recording (updating the status item icon reactively), and left-clicking again stops recording and delivers the result (even when global hotkey mode is **Holding**).
    - Right-click (and Control-click) the menu bar icon: confirm the full native menu opens (Status, Workflow, Switch workflow…, Transcribe File…, Microphone, active workflow pickers, Pause Shortcuts, Copy/Paste/Revise, Recent, Show History…, Add Glossary Term…, Open Syrup…, Check for Updates…, Quit), and verify left-click still records after closing the menu.
    - Pause Shortcuts from the right-click menu, then left-click the menu bar icon: confirm left-click is ignored while paused.

## Read-only in-memory audio & video file transcription (`H5`)

Use disposable, non-private media samples, approved local models, and an isolated app/profile. Record outcomes and aggregate timings only — never record filenames, paths, URLs, transcripts, prompts, or results.

- **Menu Bar picker & workflow policy (both standard `MenuBarExtra` and left-click `NSStatusItem` modes):**
  - Open **Transcribe File…**, verify Syrup activates the open panel in `LSUIElement` mode with active workflow, 60-minute limit, copy-only delivery, omitted selection context (when applicable), and provider class disclosure (zero credentials or endpoint URLs), then press Cancel and confirm state (including any existing error) stays unchanged.
  - Switch to a Selected-text workflow and click **Transcribe File…**: confirm Syrup explains `"Choose a Voice workflow from the Workflow menu first."` before opening any panel.
  - Transcribe one example of each supported format (`.mp3`, `.wav`/`.wave`, `.m4a`, `.aac`, `.flac`, `.aif`/`.aiff`/`.aifc`, `.caf`, `.mp4`, `.mov`). Confirm the active workflow wins over any Finder app/category route, optional selection context is omitted, and a local **Transcribe** workflow succeeds even with Microphone and Accessibility denied.
  - Enable **Pause Shortcuts** and verify both **Transcribe File…** and Finder **Open With** still work cleanly, and can be cancelled via **Cancel file transcription** in the menu bar and the interactive cue Cancel button.
- **Finder Open With, drag-drop, and LaunchServices safety:**
  - Use Finder **Open With → Syrup** both while Syrup is quit (cold launch) and while running, plus dragging one file onto `Syrup.app`: confirm transcription starts directly copy-only with no extra confirmation dialog.
  - Select multiple files (or mixed media + `syrup://` links) and open with Syrup: confirm `"Choose one audio or video file at a time."` with unchanged clipboard. Trigger a second open while a file run is active: confirm the busy notification does not clobber the active run state.
  - Confirm Syrup appears once under Finder **Open With** as an alternate viewer without displacing existing default playback apps (QuickTime Player, Music, etc.), isolated test hosts never appear in **Open With**, and ordinary `syrup://` deep links keep their existing opt-in gating.
- **Edge cases & all speech engines:**
  - Test a multi-track movie (confirm first audio track only), a video-only clip (`"This file has no audio track."`), a silent file (`"Nothing heard"`), a corrupt file (`"Syrup couldn't decode the audio. Try another file or format."`), and a >60-minute / 4-hour movie (`"Choose a file up to 60 minutes long."` rejected before recognition). Confirm clipboard stays untouched on every error.
  - Verify start-to-end speech on longer files across Apple Speech, available batch downloaded models (Parakeet Ultra/Redux, Cohere Transcribe 2.0/2.0 Nano, Canary 180M Flash, SenseVoice Small, Paraformer Large), and both streaming engines (Nemotron Streaming 3.5, Parakeet Unified EN 0.6B), including a cold/unloaded model falling back to Apple with the once-per-launch notice. Record un-downloaded engines as unrun.
- **Memory bounds, read-only guarantee, and cancellation:**
  - Compare short and near-60-minute files with the same warmed engine: record elapsed time, peak resident memory above baseline, whether RSS stabilizes across windows, UI/menu bar responsiveness (including animated status item in left-click mode and Reduce Motion), and cancel-to-reader-close latency. Confirm zero temporary media files written, unchanged source bytes/timestamps, and no lingering file handle after Cancel or Quit.
  - During both transcription and transformation, verify Dictate / Dictate & Send hotkeys are ignored (do not cancel the file run), while Esc / custom Cancel shortcut, interactive cue Cancel (no Finish button), and menu bar **Cancel file transcription** cancel immediately (single press even after 30 seconds) with zero late clipboard writes, pastes, Return keys, or sounds, and normal microphone dictation works immediately afterward.
- **Delivery, History, Retry safety, Usage Stats, and privacy:**
  - With global **Paste into the active app**, **Type instead of pasting**, **Streaming delivery**, **Match the sentence at the cursor**, **Raise microphone volume**, and **Other audio: Mute** all enabled, confirm file transcription writes the clipboard once copy-only with zero audio-hardware changes, zero editor reads/pastes, and zero **Usage Stats** increments or Finder attribution.
  - Verify History off/on across relaunch (`duration` omitted, no path/filename stored). Force a transformation failure on a file run, then trigger **Retry** from both the failure notification and the menu bar while another editor is focused: confirm Retry stays strictly copy-only and never pastes into the focused app.
  - Inspect Console diagnostics (`org.syrup.SyrupApp`) and confirm complete absence of file paths, filenames, URLs, transcripts, prompts, or results. Remove only test-created fixtures afterward.

## Launcher integrations (Raycast & Alfred, `J2`)

Run `python3 -I script/test_integrations.py` first to verify manifest/plist schemas, CLI subcommand/flag parity, stdin piping, and `.alfredworkflow` packaging. Then check live launcher behavior against a running Syrup build with **Settings → General → Automation → Allow the syrup command** enabled:

- **CLI discovery & opt-out guidance:**
  - Test with `syrup` symlinked into `~/.local/bin/syrup` (via **Copy Install Command**), with `syrup` unlinked while installed in `/Applications/Syrup.app`, and with a custom path override (Raycast **Syrup CLI Path** preference / Alfred `SYRUP_CLI` variable).
  - Turn **Allow the syrup command** off (or quit Syrup) and invoke both Raycast commands and Alfred `syrup` / `syrup-wf`: confirm clean, actionable guidance pointing to **Settings → General → Automation** with zero crashes or raw tracebacks.
- **Raycast extension (`integrations/raycast/`):**
  - Import via `cd integrations/raycast && npm install && npm run dev` (do not commit `node_modules/`).
  - Verify all 8 commands: **Toggle Dictation**, **Start Dictation**, **Stop Dictation**, **Cancel Dictation** (confirm clipboard stays untouched on cancel), **Switch Workflow** (Active badge, input/Transcribe/Reads Selection tags, switching active workflow, and `⌘⇧↩` / `⌘T` dictation start/toggle on eligible voice workflows), **Transform Text** (selected-text prefill and manual text entry, workflow dropdown excluding Transcribe-only workflows, **Copy to Clipboard** and **Paste into Active App** actions, and special shell characters / multiline text handled safely via stdin), **Toggle Pause Shortcuts** (pause/resume plus accurate message when a Focus filter holds pause), and **Open Settings**.
- **Alfred 5 workflow (`integrations/alfred/`):**
  - Build with `./integrations/alfred/build-workflow.sh` and import `Syrup.alfredworkflow` into Alfred 5.
  - Test `syrup` (quick actions + dynamic Pause/Resume + workflows) and `syrup-wf` (active `✓` marker, filtering by the start of several words in any order, `↩` switch, `⌘↩` start dictation, `⌥↩` toggle dictation, and disabled `⌘↩` on selection-reading workflows). In Alfred's workflow debugger, confirm each keyword runs its script once and typing on runs nothing more.
  - Test `syrup-transform` and Universal Action **Transform with Syrup** with multiline text and shell metacharacters (optionally with `SYRUP_TRANSFORM_WORKFLOW` set): confirm transformed text copies cleanly on success, and confirm a failed transform (e.g., Transcribe-only workflow or CLI disabled) notifies failure without modifying the clipboard.
- **Privacy & permissions:**
  - Confirm neither integration triggers any new TCC permission prompt on Syrup, no user text or workflow names appear in logs, and `syrup transform` does not append to Syrup History.
