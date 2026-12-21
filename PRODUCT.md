# Syrup — Product Definition

## One-liner

Press a key, speak, and get the text you needed on your clipboard — transcribed, translated, polished, summarized, or shaped by a one-shot workflow.

## Problem

Writing from speech is slow when the desired output is not the raw transcript. You may need a translation, a polished same-language rewrite, a concise reply, a summary, or a prompt for another tool. Existing dictation tools transcribe what you say verbatim; they do not transform it into the final text you meant to use.

## Core loop

1. User presses a global workflow hotkey (hold-to-talk, toggle, or hybrid, configurable).
2. Voice workflows record and transcribe on-device; Selected text workflows capture the current selection and skip the microphone entirely.
3. Translate, Polish, and custom workflows send the finalized transcript or selected text to the chosen provider. Transcribe workflows skip transformation and optionally clean up fillers and spoken formatting locally. Voice transformation workflows may optionally attach the trigger-time selection as reference context.
4. The result lands on the clipboard and can optionally be pasted into the active app. With streaming delivery enabled, capable providers type into the pinned target as text arrives while the clipboard still updates once with the complete final result. The recording indicator also previews generated text without auto-paste. A subtle sound/icon change confirms it is ready.

Releasing the key, or pressing it again in toggle mode (or after latching in hybrid mode), stops at once if the microphone was already quiet. Otherwise the microphone stays open until it hears quiet or 200 ms pass, so a word still being spoken at release is kept. In hold mode, a tap shorter than 300 ms is ignored without a sound, notification, or history entry. In hybrid mode, releasing a tap shorter than 300 ms latches hands-free recording until you press the same shortcut again, while holding for 300 ms or longer finishes on release; starting a revision from the menu in hybrid mode starts latched immediately so you can finish from the menu or the revise shortcut. A provider setup error that appears before a short hold tap ends is still shown, because the next dictation would fail the same way.

For Voice workflows, total target latency after releasing the key is **under ~3 seconds** for a couple of sentences. Selected text workflows start transformation on the trigger press, so release-to-result latency does not apply.

## Revise last result

The separate revise shortcut records one spoken adjustment, such as “shorter” or “more formal,” and applies it to the newest successful result. It uses the active workflow's dictation locale and provider choice, then replaces the last result only after the revision succeeds.

A revision operates **only on the last result**, takes **one spoken instruction per press**, and carries **no accumulated conversation** — each press is still speak → text. Revising a revision is allowed (it operates on whatever the last result now is); nothing else is remembered.

**Revision privacy:** Syrup sends the captured previous result and the current revision instruction to the selected transformation provider. If that provider is cloud-backed, both leave the Mac. Syrup does not send unrelated history or content, and it never logs the previous result or revision instruction.

## First run

A fresh install opens a short welcome window: Welcome, Permissions, Recipe, Flavor, and Taste. A fresh install means no saved settings at launch, so anyone updating skips it. Quitting midway shows it again at the next launch; closing it or choosing Skip setup ends it. **Show Welcome Again** in General reopens it at any time, showing what is already configured.

Recipe starts from this Mac's language and creates the first workflow. Choosing **The same language** makes it a Transcribe workflow, which uses no AI provider, so Flavor is skipped. Flavor selects Apple On-Device on a fresh install when Apple Intelligence is ready. Allowing Accessibility turns on pasting. While Taste is open and Syrup is in front, results stay on its page and on the clipboard rather than being pasted.

## What it is / isn't

**Is:** a macOS menu bar utility. No dock icon. One icon, configurable global hotkeys, and one window for Home and settings that opens only when asked. The window has toolbar tabs: Home, History, Workflows, Dictation, Delivery, Models, Glossary, Privacy, and General.

**Isn't:** a text editor, a chat app, a meeting transcriber, a multi-turn assistant, or a Windows/Linux app. Workflows are strictly one-shot: one press, one input, an optional transformation, and one delivery.

## Configuration surface

| Setting | Options | Default |
|---|---|---|
| Trigger hotkey | Any key combo; hold-to-talk, press-to-toggle, or hybrid (tap to toggle hands-free, or hold to talk) | ⌥ + ` (hold) |
| Dictate & Send | Optional global shortcut (uses the configured Hold, Toggle, or Hybrid mode) that pastes into the active app and presses a single unshifted Return only when delivery actually pasted/typed into the same trigger-time app PID with Accessibility trusted and Secure Event Input inactive | Unbound |
| Revise hotkey | Any key combo; uses the global hold-to-talk, press-to-toggle, or hybrid mode | ⌥ + ⇧ + ` |
| Cancel shortcut | Optional custom shortcut in Dictation > Shortcuts; when unset, scoped `Esc` cancels active runs (with >30 s double-press confirmation). Setting a custom shortcut skips the global `Esc` monitor so `Esc` stays free for Vim/terminals/other apps, and updates the recording cue hint; clearing returns to `Esc` | Esc (unbound) |
| Click menu bar icon to record | Machine-local Dictation > Shortcuts toggle: replaces the standard menu bar dropdown trigger with an AppKit status item where left-click starts/stops recording (respecting Pause and active processing) and right-click (or Control-click) opens the menu | Off |
| Switch default workflow | Optional global shortcut (and **Switch workflow…** in the menu bar) that opens a non-activating keyboard HUD (`↑`/`↓`, `Tab`/`⇧Tab`, `Ctrl-P`/`Ctrl-N`, `1`–`9`, `Return`, `Esc`, or click) to pick the default workflow before dictating without changing focus or starting a run | Unbound |
| Modifier key | Also dictate with a standalone modifier key: Off, Fn, Right ⌘, or Right ⌥. With Holding or Hybrid, hold Fn (or double-tap to latch and double-tap to stop); hold Right ⌘ or Right ⌥ for 300 ms until the indicator appears, or double-tap for hands-free (selected-text workflows require a deliberate double-tap on Right ⌘ or Right ⌥). With Pressing twice, double-tap to start and tap once to stop (Right ⌘ and Right ⌥ only stop runs they started). Carbon shortcuts take priority over held modifiers, and zero extra permissions are needed. Keyboards whose firmware keeps Fn to itself, merges Right ⌘ with Left ⌘, or maps AltGr to Control+Option may not support that modifier | Off |
| Interactive recording cue | Machine-local Dictation > While you speak toggle (**Show Finish and Cancel on the recording wave**): adds first-mouse Finish and Cancel buttons directly to the floating wave without activating Syrup or stealing focus; Finish stops and delivers immediately, and Cancel discards immediately even past 30 seconds | Off |
| Microphone | System default (or **Starred, then system default** when microphones are starred) or a specific macOS input device, switchable in Dictation settings and the menu bar dropdown with live hot-plug updates. Machine-local **Microphones** list in Dictation supports starring in priority order (first connected starred mic wins when on automatic selection; disconnected stars keep their rank and last-seen name) and excluding microphones (excluded mics are never used by any path; if every connected microphone is excluded, dictation fails loudly and the menu bar notes **All microphones excluded**) | The built-in microphone on a Mac that has one, otherwise System default |
| Raise microphone volume while recording | Machine-local Dictation > Microphone toggle: raises the active recording microphone's input volume to 100% asynchronously after capture starts, then restores it on stop, cancel, failure, quit, or next launch after a crash; leaves user mid-recording edits and non-settable devices alone | Off |
| Enhance quiet audio and trim silence | Machine-local Dictation > Microphone toggle: boosts quiet speech (up to 8× / +18 dB under a 0.98 peak ceiling) and trims outer silence (250 ms margins) in memory for batch downloaded speech models; Apple speech and live-text models stay unchanged | Off |
| Target language | Any language (free text + common presets) | English |
| Tone | Translate and Polish workflows: Neutral, Professional, Casual, Friendly, Concise + custom prompt | Neutral |
| Polish intensity | Polish workflows: Light, Standard, or Heavy same-language cleanup | Standard |
| Dictation language | Picker over the locales supported by on-device transcription (42 on macOS 26, incl. Português (Brasil) `pt-BR`); switchable in the menu bar dropdown for any Voice workflow | Português (Brasil) `pt-BR` |
| Speech model | Per Voice workflow: Apple, or an opt-in download: Parakeet Ultra (25 languages, 632 MB), Parakeet Redux (25 languages, 220 MB), Cohere Transcribe 2.0 Nano (14 languages, 510 MB), Cohere Transcribe 2.0 (14 languages, 4.0 GB), Nemotron Streaming 3.5 (28 languages, 640 MB), Parakeet Unified EN 0.6B (English, 595 MB), Canary 180M Flash (English, German, Spanish, French, 256 MB), SenseVoice Small (Chinese, Cantonese, English, Japanese, Korean, 230 MB), or Paraformer Large (Chinese and English, 620 MB) | Apple |
| Unload idle speech models after | Machine-local Models setting: Never, After 5 minutes, After 15 minutes, After 30 minutes, or After 1 hour. Frees memory while keeping downloads on disk | Never |
| Handle self-corrections | Translate and Polish voice runs: "at 3, no wait, 4" becomes "at 4", and hesitation sounds are dropped. Not with Apple On-Device | Off |
| Follow formatting commands | Translate and Polish voice runs: new line, new paragraph, make a list, numbered list, in quotes, open quote and close quote, period, comma, question mark, exclamation mark, in English and Portuguese. Not with Apple On-Device | Off |
| Keep usage stats | Word counts, speaking time, and app names for Home, on this Mac only | On |
| Translation provider | OpenAI-compatible endpoint (base URL, model, API key), named OpenAI-compatible provider profiles (per-workflow server, model, and API key), Apple On-Device, Codex CLI (path, model from the account's list), or Claude Code when installed (path, model, account folder) | OpenAI-compatible |
| Workflows | Voice or Selected text input; Translate, Polish, Mail, Note, Write for Me, Reply Draft, Summarize, Prompt Writer, Transcribe, Summarize Selection, Translate Selection, Edit Selection by Voice, or custom one-shot instruction (with up to 20 optional spoken-input → expected-output few-shot examples); per-workflow provider or profile override; per-workflow delivery override (Default, Paste, Copy only); per-workflow Other audio override on voice workflows (Default, Keep playing, Lower, Mute); drag to reorder | Translate (Voice) |
| Per-app & category routing | Choose a workflow automatically for individual apps or curated app categories (Mail, Messaging, Coding, Terminal, Browsers, Notes & Docs) with the primary shortcut; exact app routes take priority over categories | No routes |
| Personal glossary | Exact spellings with optional Sounds like hints, global replacements across all voice workflows, and JSON/CSV bulk import & export | Empty |
| Auto-paste | Global default for workflows set to Default: copy-only or paste result into the active app after clipboard write; individual workflows can override to Paste or Copy only | Off |
| Type instead of pasting | Machine-local Delivery toggle: when auto-paste runs, types characters directly via layout-independent Unicode events instead of pressing `⌘V`, while still writing to the clipboard and always skipping Secure Event Input / password fields | Off |
| Streaming delivery | Type capable-provider output into the active app as it arrives; applies to runs that paste | Off |
| Match the sentence at the cursor | Fit the clipboard to the sentence at the cursor: lowercase mid-sentence, no final period before more text; needs Accessibility | Off |
| Start writing during a pause | Start the transformation during a quiet hold, with Apple speech and a provider on this Mac | Off |
| History | Recent dictations in memory (up to 20); optional local persistence with configurable capacity (20, 50, 100, 200, 500, or 1,000) and retention window (Forever, 1, 7, 30, 90, or 365 days), searchable History tab, expandable rows with read-only **Prompt sent** inspection/copy on AI runs, per-item delete, and workflow reprocessing | In-memory only (persisted defaults: 500 results, Forever) |
| Ask clipboard managers to skip Syrup copies | Marks Syrup's clipboard writes with `org.nspasteboard.TransientType` so compatible clipboard managers skip history; you can still paste | Off |
| Feedback | Optional start/stop recording cues (off by default), completion sound choice or No sound (independently mutable), and a shared sound volume slider; error notifications follow macOS notification permission | Completion sound on (Chime), start/stop cues off, volume 100% |
| Maximum recording duration | 1 second to 1 hour (non-linear detent slider) | 120 seconds |
| Other audio while recording | Global Dictation > While you speak picker (**Keep playing**, **Lower** to 30%, or **Mute** via system mute with volume-0 fallback; Mute silences Syrup's start sound too) plus per-workflow override on voice workflows | Keep playing |
| Launch at login | macOS login item toggle | Off |
| Portable configuration | Export and import non-secret settings, workflows, glossary, replacements, and provider profiles as JSON from General | — |
| Automation | Native macOS Shortcuts/AppIntents & Focus filter (always available); opt-in machine-local **General > Automation** toggles for `syrup://` deep links, link-started dictation (copy-only), and the bundled `syrup` command-line helper (`Contents/Helpers/syrup`) | Deep links off, link dictation off, CLI off |

The Translate workflow uses target-language and tone presets. The Polish workflow cleans up text in its original language without translating, using an intensity level (Light, Standard, or Heavy) and tone presets. Custom workflows use a user-authored instruction, up to 20 optional structured few-shot example pairs (**Spoken input** → **Expected output**, skipping incomplete drafts), and an optional system-owned output contract: "Output only the result: no preamble, explanation, or quotes."

## Spoken edits and usage stats

Translate and Polish voice runs can add two separate instructions to the default prompt, each with its own setting in a Translate or Polish workflow's Output section. The two settings apply to every Translate and Polish workflow whose provider can do them. Self-corrections keep only what the speaker settled on. Formatting commands apply line breaks, paragraphs, lists, and quotation marks, and the command words do not appear in the result. When the words are the subject of the sentence, as in "add a new paragraph to the contract", Translate translates them normally and Polish keeps them as ordinary text in the speaker's language. The model decides which case applies, so results depend on the model. Custom instructions, Transcribe, Revise, and selected text never receive these instructions.

They are advanced features, segmented by model:

- **Apple On-Device:** off, and the toggles are disabled with the cue "Apple's on-device model can't do these reliably, so they're off." On 2026-11-09 it handled plain translation in 12 of 12 runs but resolved self-corrections in 12 of 21 and line breaks or paragraphs in none of 12, and once invented a sentence. The stored settings stay as they were for workflows on other providers.
- **OpenAI-compatible:** opt-in, off by default, with a warning that they need a capable model and the recommendation "We recommend gpt-oss-120b on Cerebras." With that model configured, the editor says so instead. In the same test, `gpt-oss-120b` and `qwen-3.8-27b` on Cerebras both passed 17 of 18 formatting runs and 19 of 21 self-correction runs; Qwen twice turned "quarta-feira" into Thursday, so the recommendation stays `gpt-oss-120b`.
- **Codex CLI and Claude Code:** opt-in, with no warning.

Quotation marks the speaker asked for with "in quotes" or "entre aspas" reach the result. Syrup still removes quotation marks a model wraps around a whole result unasked.

A dictation that combines several commands is less reliable than one command at a time: on 2026-11-10 `gpt-oss-120b` got 9 of 20 such runs fully right, against 138 of 140 for single features. A fragment left hanging before a command, as in "e é... ponto final", is usually kept as words.

The evidence is in `docs/verification/2026-11-09-model-comparison/` and `docs/verification/2026-11-10-spoken-edits-round2/`.

Home shows words per minute, lifetime words, fixes, an estimate of time saved against typing at 40 words per minute, a Sunday-to-Saturday activity grid with current and longest streak, and top apps. Words per minute uses up to the last 100 dictations under 400 seconds and leaves out quiet stretches where it can. Fixes count glossary replacements and filler words Syrup removes itself, not what a provider cleans up. Revisions, selected-text runs, retries, and failed or cancelled runs do not count. Stats hold numbers and app bundle identifiers, never transcript or result text. They stay in `Application Support/Syrup/usage-stats.json` at 0600, are never sent anywhere, and can be turned off or deleted under Privacy.

## Workflows

The primary shortcut uses the workflow assigned to the frontmost app, or failing that the workflow assigned to its curated app category (**Mail**, **Messaging**, **Coding**, **Terminal**, **Browsers**, or **Notes & Docs**), or the active workflow when neither matches. Exact per-app routes always take priority over category routes. Dedicated workflow shortcuts and Revise ignore routing. Configure individual app and category assignments in Workflows, under **When it runs** (routed categories also appear as compact badges in the Workflows sidebar). Assigning an app or category already routed elsewhere moves its assignment. Category routing uses only the frontmost app's bundle identifier (zero new permissions, no browser URL reading or AppleEvents); app identity stays on this Mac and is excluded from requests, logs, notifications, and history. Usage stats keep a per-app word count locally and can be turned off.

Each workflow, including Transcribe, can choose its own **Delivery** under **Output** and at the end of the workflow sentence on Home and in the editor: **Default** follows Delivery > **Paste into the active app**, **Paste** pastes even when the global switch is off, and **Copy only** never pastes even when the global switch is on. Delivery is frozen when a run starts; Revise and Retry follow the active workflow's delivery setting, onboarding's Taste page still holds paste while Syrup is in front, and **Paste last result** remains governed by the global **Paste into the active app** switch. Home and Delivery show the Accessibility warning whenever any workflow resolves to paste and Accessibility is missing, and Delivery's paste sub-options stay enabled while at least one workflow pastes.

The `+` menu in Workflows offers 12 built-in templates: **Translate**, **Polish**, **Mail**, **Note**, **Write for Me**, **Reply Draft**, **Summarize**, **Prompt Writer**, **Transcribe**, **Summarize Selection**, **Translate Selection**, and **Edit Selection by Voice**. Newly created **Polish** workflows use the first-class Polish action (defaulting to Standard intensity and Neutral tone); existing saved custom workflows named Polish are left untouched. Drag rows in the Workflows list to reorder them; reordering persists without changing the active workflow, app routing, delivery overrides, or dedicated shortcuts.

Models lists every speech model with accuracy and speed bars, language and live-text badges, the workflows that use it, and Download, Load (when downloaded but unloaded), and Delete. Below the model list, **Downloaded speech models > Unload idle speech models after** (machine-local, default Never) can unload idle downloaded models from memory after 5, 15, 30, or 60 minutes without deleting their files on disk. Active recordings and decodes never unload mid-run, passive refreshes and opening the workflow editor do not reload an idle-unloaded model, dictating while unloaded uses Apple speech immediately while reloading the model in the background, and switching the timeout back to Never reloads bound models. Nemotron Streaming 3.5 and Parakeet Unified EN show their own words as you speak; Apple runs alongside them as the fallback. The bars come from synthetic clips, and real voices may differ. On those clips Parakeet Unified EN was the most accurate English streaming option, Nemotron was weaker than Apple on short Portuguese clips and stronger on long ones, and Canary was small and quick but less accurate than Parakeet in English. Apple stays the default. Canary can translate into English, but Syrup uses it only to transcribe; translation stays with your provider.

Each Voice workflow, Transcribe included, chooses its speech model under Input > Speech model. Apple is the default and needs no download. Parakeet Ultra and Parakeet Redux run on this Mac for the 25 European languages they support, Portuguese and English among them, and need a Mac with Apple silicon. On 200 real Brazilian Portuguese recordings, Ultra got 4.2% of words wrong, Redux 5.3%, and Apple 6.8%. Redux is the smaller download, 220 MB against Ultra's 632 MB, but its first load takes several minutes and it finishes long dictations more slowly. A model downloads from Hugging Face only after you choose Download, and no audio or text is sent. Ultra replaced Parakeet v3, which 0.9 offered: workflows that chose v3 use Ultra, and Ultra downloads at the first launch. A v3 download is deleted only once Ultra is on disk; if Ultra's download fails, v3 stays and the next launch tries again. Choosing Cancel or Delete on Ultra deletes v3 too, so Ultra stops downloading at each launch; it stays available under Models. Any model download can be cancelled with Cancel beside its progress bar, and Delete during a download cancels it and removes what arrived. A cancelled download keeps what it fetched so Download again finishes faster; while that is on disk and the model shows as not downloaded, Delete Partial Download beside Download removes it. While you speak, Apple still shows the live transcript, and the delivered text comes from Parakeet. Parakeet transcribes a dictation of up to a minute in one pass after you release the key, and splits longer dictations only at pauses. With **Dictation > Microphone > Enhance quiet audio and trim silence** enabled (machine-local, off by default), batch downloaded models (Parakeet Ultra/Redux, Cohere Transcribe 2.0/2.0 Nano, Canary 180M Flash, SenseVoice Small, and Paraformer Large) gate on the raw signal, trim outer silence with 250 ms margins while preserving internal pauses, and apply bounded static gain in memory before decoding; Apple speech, streaming models, and live audio meters stay unchanged. Until the model is downloaded and loaded, the workflow uses Apple and says so once per launch. If Parakeet fails or hears nothing on a dictation, Syrup delivers Apple's transcript instead. If both fail, recording stops at once and shows Apple's error. A press with only room noise ends as "Nothing heard", as it does with Apple.

Choose + > Transcribe in Workflows, or select Transcribe under Output > Action. This voice-only workflow needs no API key or provider connection and always delivers the complete transcript atomically. Its single cleanup toggle removes English or Portuguese hesitations and expands spoken line breaks, paragraphs, and quotes with local rules. Other languages retain their text. It does not use an LLM or a glossary prompt. Persist history still applies. Transcription results support Revise through the configured provider; Retry and transcript fallback do not apply.

## Context-aware workflows

- A Voice workflow can opt in to attach the text selected when its hotkey is pressed as reference context for that run. Built-in templates cover **Reply Draft** and **Edit Selection by Voice**.
- A Selected text workflow transforms the current selection directly, without recording or transcription. Built-in templates cover **Summarize Selection** and **Translate Selection**, both of which default to **Copy only** when newly created so they do not overwrite highlighted text unless you explicitly choose Paste or Default. Already-saved workflows keep their existing delivery setting.

Selection access is opt-in per workflow, never global or default. Captured text is trimmed and capped, sent only to that run's provider, and never logged or stored in history or settings. Contextual history records exclude the selection and disable Retry because the original run cannot be reproduced faithfully. Selection capture uses macOS Accessibility directly; Syrup never synthesizes Command-C or temporarily replaces the clipboard. Changing the source app or field during selection capture aborts Selected text input or omits optional voice context with a notice. The workflow editor recommends Apple On-Device for context-bearing workflows but does not force a provider.

Dictation language is explicit, not auto-detected: on-device transcription runs one language model at a time, and a fixed locale is what makes recognition accurate. Selecting a new language triggers a one-time on-device model download (with progress shown in Settings); after that it works fully offline. The dictation language is also switchable from the menu bar dropdown for users who dictate in more than one language.

## User stories (v1)

- As a non-native English speaker, I dictate a Slack reply in Portuguese and paste it in English with a professional tone.
- As the same user, I switch tone to "Casual" from the menu bar dropdown without opening settings.
- As a privacy-conscious user, I point the LLM endpoint at my local Ollama/LM Studio server and nothing leaves my machine.
- As a privacy-conscious user, I choose Apple On-Device and keep both transcription and transformation offline. It rewrites my own words on sensitive topics instead of refusing them.
- As a ChatGPT/Codex subscriber, I switch translation to the local Codex CLI and avoid managing a separate API key.
- As a Claude subscriber with Claude Code installed, I pick it as the writing provider the same way, with no API key.
- As a power user, I bind a second hotkey to a Polish workflow that cleans my dictated Portuguese without translating it.
- As a user replying to an email, I attach the selected message to a Voice workflow and dictate the reply I want without storing the message in Syrup history.
- As a user working from existing text, I run Summarize Selection without activating the microphone.
- As a user recovering from a failed endpoint, I retry a recent dictation without speaking again and keep the original provider unless I explicitly choose another.
- As a user whose clipboard write failed, I choose Copy result again to recover the completed output without repeating dictation or generation.
- As a user mid-dictation, I can cancel (Esc) and nothing is written to the clipboard.
- As a user refining the latest output, I speak one adjustment and revise it without starting a conversation.

Auto-paste and direct typing default to the editor focused when the run began, including its field identity. Changing fields, tabs, or apps keeps the complete result on the clipboard. Disable "Keep delivery in the original editor" to deliberately move focus during a run.

Live transcript display is independent of recognition accuracy. The default uses accurate recognition; "Prefer faster recognition" explicitly trades context for speed. Clear History and persistence opt-out report deletion failures instead of claiming success. Turning Keep history across restarts on keeps results from that moment: results made while it was off stay in memory only, until Syrup quits.

Streaming delivery is the narrow exception to cancellation leaving no visible trace: cancel stops generation and typing immediately, writes no clipboard or history record, and leaves any already-typed prefix in the target app. Synthesizing deletes would be destructive and unreliable across arbitrary editors.

## Feedback & states

The menu bar icon reflects the pipeline state: idle → recording (filled/red tint) → processing (spinner/pulse) → success flash. Errors (no mic permission, endpoint unreachable, empty transcript) show a non-intrusive notification with the reason. While a run is in progress, the Mac does not idle-sleep and macOS does not nap Syrup.

Recording start and stop cues are opt-in in Delivery settings (off by default) alongside the completion sound picker and a shared sound volume slider (default 100%). In hold mode, the start cue waits 300 ms so short accidental taps stay silent; toggle mode, hybrid mode, and pre-qualified Right ⌘ / Right ⌥ holds play it immediately when recording begins. Stopping normally plays the stop cue after capture finishes and any lowered system audio begins restoring; cancelling, failing, or quitting never plays it.

To prevent losing long dictations to an accidental tap, pressing Esc after 30 seconds of active recording arms a 4-second confirmation window instead of cancelling immediately: the cue switches to "Press Esc again to cancel" (keeping the live transcript), the menu bar icon changes to `escape`, and a second Esc within 4 seconds cancels. Recordings under 30 seconds, release tails, transcription, and transformation still cancel on a single Esc, and Pause Shortcuts cancels unconditionally. When **Dictation > While you speak > Show Finish and Cancel on the recording wave** is enabled (machine-local, off by default), the floating wave keeps its click-through margins while exposing compact Finish and Cancel buttons on its trailing edge: clicking Finish stops and delivers immediately (skipping short-hold discard and release tails, and disappearing as soon as capture stops so a double-click cannot hit Cancel), and clicking Cancel discards immediately even past 30 seconds until delivery commits.

## Menu bar dropdown (quick controls)

- Active workflow, **Switch workflow…** (opens the keyboard workflow switcher HUD while idle), **Transcribe File…** (transcribes a local audio or video file through the active voice workflow, and **Cancel file transcription** while a file run is active), global Microphone picker (with live hot-plug updates), inline Dictation language picker for any Voice workflow, inline Target picker for Translate workflows, inline Intensity picker for Polish workflows, and inline Tone picker for Translate and Polish workflows (preserving saved custom tone drafts when switching presets)
- Show History… and Add Glossary Term… quick capture (with eligible short single-line clipboard text pre-filled in the Glossary tab)
- Last result with re-copy/revise actions, plus recent history (click to re-copy or retry failures)
- Pause/resume hotkey listening
- Open Syrup…, Quit

## Non-goals for v1 (candidates for later)

- Local LLM bundled in-app
- Multi-turn conversations or follow-up context between workflow runs

## Success criteria

- Cold start to ready < 1s; hotkey always responsive while app runs.
- Round-trip (release key → clipboard) < 3s for typical utterances on a good connection; opt-in streaming delivery should make first visible text arrive earlier for capable providers.
- Works fully offline for transcription; Apple On-Device can also transform offline when Apple Intelligence is available. Other provider failures degrade gracefully with clear errors, history, retry, and transcript fallback. Retry keeps the recorded provider; older records require an explicit provider choice. Known truncated or filtered responses are failures, even if some streamed text is already visible. Atomic-only endpoints can still complete when output preview is enabled.

## App updates

Updates are inactive in source builds until a publisher supplies both the update feed and public key. The update controls remain visible, but checking is unavailable without that configuration.

Choose **Check for Updates…** in the menu, or enable automatic checks in the General tab. Checks and installation wait for dictation to finish. Scheduled reminders temporarily show Syrup in the Dock with an Update badge. Update checks do not send system profiles.

## Replacements and workflow corrections

Voice workflows apply deterministic word and phrase replacements in one non-cascading pass before transformation or Transcribe cleanup, in priority order:

1. **Workflow Corrections** — per-workflow **Heard** → **Replace with** pairs in the workflow editor.
2. **Global Replacements** — **Heard** → **Replace with** pairs in **Glossary > Replacements** (up to 500 rules), applied across every voice workflow.
3. **Glossary Sounds like** — for **Transcribe** workflows and downloaded speech models (which ignore Apple's speech vocabulary hints), Syrup also turns the first 100 glossary terms' non-everyday **Sounds like** hints into local replacements (up to 500 rules). Everyday dictionary words are skipped unless they are a space- or hyphen-split form of the term itself (such as “type script” → “TypeScript”). Apple Speech with an AI provider keeps **Sounds like** hints prompt-side only.

Matching ignores case and respects word boundaries, including unspaced scripts. A hyphen is a boundary. An apostrophe is a boundary before a possessive `s`, so replacements can precede possessives while leaving contractions such as "don't" intact. Longer overlapping phrases win, with priority order breaking ties. Output is literal and cannot trigger another replacement. Selected-text workflows do not apply corrections. Personal glossary terms and global replacements can be bulk imported from JSON or CSV (comma, semicolon, or tab separated, with or without headers) and exported together as JSON from the Glossary tab; all glossary and replacement data stays in local settings and is never logged.

## Paste last result

Use **Paste last result** beside **Copy last result**, or bind its shortcut in the Dictation tab. Both Copy Last and Paste Last prefer the newest successful result over a failed revision's preserved base. If history has evicted all successes, they retain the preserved revision fallback. With automatic paste on, Paste Last copies that result and delivers it through the same paste or direct-typing strategy as dictation; Accessibility remains required for delivery, and without trust the result still reaches the clipboard and the existing notice explains the permission. With no text field focused, the result is copied and Syrup says so. Whenever Paste Last copies without pasting, the menu bar shows the copied checkmark, every time, since the Accessibility notice appears only once per launch. With automatic paste off, Paste Last only copies, like Copy Last, because Syrup uses Accessibility only for the opt-in delivery features. Active runs ignore the action.

## History, search, and reprocessing

Home shows a compact preview of the 5 newest results with a link to open the dedicated **History** tab (also reachable from the toolbar and **Show History…** in the menu bar). History groups entries by day (**Today**, **Yesterday**, and earlier dates) and filters live with multi-token search across output, raw transcript, and workflow name (case-, diacritic-, and width-insensitive). Search queries stay in memory only and are never saved or logged.

Each history row expands via its disclosure chevron to show full, selectable output and raw transcript text with independent **Copy Output** (or **Copy Previous Result** for failed revisions) and **Copy Transcript** actions, workflow/timestamp/provider metadata (`on this Mac` for Transcribe-only runs), and per-item **Delete** with inline confirmation. AI-transformed rows (Translate, Polish, Custom, Revision, and contextual runs, including failures; omitted for Transcribe-only runs) also include a collapsible **Prompt sent** disclosure showing the exact composed prompt sent to the provider in selectable monospaced text alongside a **Copy prompt** button; for context-bearing and selected-text runs, captured selection text is strictly excluded and a short note clarifies that captured selection context was omitted and is never saved. Eligible rows (Translate, Polish, Custom, and Transcribe-only runs; excluded for revisions and context-bearing or selected-text runs) also offer **Run again with workflow…** to reprocess the stored transcript through any eligible voice transformation workflow using current glossary and provider settings. Both **Run again with workflow…** and Settings-initiated **Retry** are always copy-only so they never paste into Syrup's own window, preserve the original record, skip local re-correction and voice usage-stat counting, and keep results derived from pre-opt-in in-memory records off disk.

When **Keep history across restarts** is enabled in Privacy, **Maximum results** (20 to 1,000, default 500) and **Keep for** (Forever, 1, 7, 30, 90, or 365 days; default Forever) control local retention. Tightening either limit asks for confirmation with the exact count of records that would be removed before pruning. Turning persistence off deletes the file and returns to the 20-result in-memory cap.

## Spoken symbols in Transcribe

Transcribe offers a separate **Replace spoken symbols** toggle, off by default, including in the built-in template. The toggle lists the English and Portuguese words that it always replaces, even in ordinary sentences. Enable it only when that replacement is intended. **Clean up fillers and spoken formatting** retains its previous behavior and works independently of symbols. Translate, Polish, and custom workflows have no symbols option.

## Smart spacing

The Delivery tab offers **Add a space after a word**, off by default and available with automatic paste. Delivery reads only the unit immediately before an insertion caret using existing Accessibility permission. A word character adds one space to pasted or typed output; the clipboard keeps the exact result. Selected ranges, unreadable fields, secure input, and timeouts deliver without a space. Emoji variation selectors, keycap marks, and decomposed accents use the same unspaced fallback because the one-unit read cannot identify their base character. Precomposed accented letters qualify for spacing. Streaming adds the prefix once, before its first text. No caret content is saved or logged.

## Bluetooth microphone avoidance

**Avoid Bluetooth microphones** is on by default. When automatic selection lands on a Bluetooth or Bluetooth LE system default (and no starred microphone is connected), Syrup uses the built-in microphone, then the first other non-excluded real non-Bluetooth input, then the Bluetooth device if no alternative exists. The built-in microphone is skipped while the lid is closed, and excluded microphones are never chosen by any path. An explicitly saved or starred Bluetooth microphone is kept. Turn the option off to follow macOS's default unchanged (still skipping excluded microphones).

## Match the sentence at the cursor

The Delivery tab offers **Match the sentence at the cursor**, off by default. When the cursor is in the middle of a sentence, the result starts with a lowercase word, and when text follows the cursor its final period is dropped. Names, glossary terms, acronyms, "I", and abbreviations keep their capitals and periods. The fitted text is what goes on the clipboard, so it applies whether Syrup pastes or you press Command-V yourself, and it works with automatic paste off. History keeps the original result; Copy Last copies it unchanged, and Paste Last fits it again for where you paste. Syrup reads up to 64 characters before the cursor and 16 after it, in the editor it pastes into or the app in front, using Accessibility; without Accessibility the option is turned off and can't be changed, and a note links to Privacy; your choice is kept for when Accessibility is allowed. It sits at the top of the result settings, apart from the paste options, because it doesn't depend on paste. With only smart spacing on, it still reads one character. Fields Syrup can't read get the result unchanged. No cursor content is saved or logged.

## Start writing during a pause

Models offers **Start writing during a pause**, off by default. When you go quiet for 300 ms while still recording, Syrup transcribes what it has heard so far and starts the transformation in the background. At release it uses that result only when the final transcript is identical; otherwise it runs as usual, so the delivered text never depends on the early start. It applies to voice dictation with Apple speech and a provider that keeps text on this Mac: Apple On-Device, or an OpenAI-compatible server on localhost or a loopback address. Cloud endpoints, Codex CLI, and Claude Code never start early, because that would send an unfinished transcript off the Mac. Revise, Transcribe, selected text, and downloaded speech models work as before. When no voice workflow can use it, the toggle is turned off and can't be changed, and a note says it only works with Apple On-Device models or a server on this Mac, and names a workflow whose speech model is in the way. Your choice is kept for when a workflow qualifies again. Otherwise a note names the workflows it reaches and says why the others don't. The audio copy it needs stays in memory, holds at most 90 seconds, and is discarded when recording ends.

## Check how dictation hears your terms

In Glossary, a term's check button or **Check All** has a system voice say each term in up to three of your workflows' dictation languages, and on-device dictation writes down what it hears. Each row shows the result, and suggestions appear under the table, where you can add one to the term's Sounds like list or dismiss it. Forms made only of everyday words ask first, because as hints they can make the AI rewrite ordinary sentences (Transcribe and downloaded speech models skip everyday words and replace other forms directly). A check needs an installed voice, the language's speech model, and Speech Recognition access, and says how to get whichever is missing; it never downloads or asks for permission on its own. Checks stop when a dictation starts. Results stay in memory, audio is never saved, nothing leaves the Mac, and nothing is kept until you add a suggestion. A system voice isn't your voice, so suggestions are hints to review.

## Named OpenAI-compatible provider profiles

In **Models > Provider profiles** (always visible regardless of the default writing provider), you can add named OpenAI-compatible endpoints (up to 100) from one-click starter presets (**Groq**, **Cerebras**, **OpenRouter**, **Google Gemini**, **Ollama**, **LM Studio**) or a custom server, each with its own name, base URL, model, saved API key, and connection test. Any non-Transcribe workflow can choose a named profile in its AI provider picker (and failed history entries can retry using any current named profile or the default OpenAI-compatible server).

Named profiles never inherit Debug `.env` overrides, keep their API keys isolated in separate 0600 files in Syrup's local secret store, and fail closed if a referenced profile is missing rather than silently falling back to the default server. Deleting a profile confirms the count of affected workflows, removes its saved API key first, and returns affected workflows to the default OpenAI-compatible server.

## Portable configuration export and import

In **General > Configuration**, **Export Configuration…** saves a portable JSON file (`syrup-configuration.json`) containing your workflows (including app and category routing, custom few-shot examples, delivery overrides, background audio overrides, and workflow corrections), personal glossary, global replacements, non-secret provider profiles, and portable preferences (31 preferences under schema version 1 when using Holding/Pressing twice with Off or Fn and Keep playing/Lower without workflow audio overrides, examples, or category routes; 32 preferences including `modifierTrigger` under schema version 2 when using Hybrid mode or Right ⌘ / Right ⌥; 33 preferences including both `modifierTrigger` and `backgroundAudioMode` under schema version 3 when using global Mute or any per-workflow background audio override; or schema version 4 when custom workflow few-shot examples or app-category routes are present). API keys, history, usage stats, privacy opt-ins, keyboard shortcuts, CLI binary paths, microphone selection, starred/excluded microphone preferences (`microphonePreferencesV1`), automatic microphone volume raising (`raiseMicrophoneVolumeWhileRecording`), idle speech-model unload timeout, batch audio enhancement, direct keystroke typing (`typeInsteadOfPaste`), left-click menu bar recording (`menuBarLeftClickRecords`), and the interactive recording cue setting are never exported and never modified on import.

**Import Configuration…** validates the file off the main thread (up to 4 MB, rejecting glossary exports with a redirect to the Glossary tab, rejecting newer-version files, and refusing to replace settings saved by a newer build), blocks credential redirection if an import would change the server URL of an endpoint that already has a saved API key (or collide with an existing orphaned secret file), asks for confirmation with exact counts, and is disabled while a dictation is active.

## Automation (Shortcuts, `syrup://` links, and `syrup` CLI)

Syrup exposes three automation surfaces built on one shared policy boundary without requiring any new macOS permission:

- **Native macOS Shortcuts, Spotlight, and Focus filter:** Syrup provides background AppIntents to start, stop, toggle, or cancel dictation, switch workflows, pause/resume global shortcuts, configure a Focus filter that pauses shortcuts while active (without clearing a manual pause when Focus ends), and run **Transform Text** on explicit text input using any non-Transcribe workflow without touching the clipboard, Accessibility, history, `lastResult`, usage stats, or recording cue. Parameterless dictation shortcuts are donated to Spotlight/Shortcuts without ever donating user workflow names, and no intent reads past results or selected text.
- **Opt-in `syrup://` deep links (General > Automation):** Off by default and machine-local. Enabling **Allow syrup:// links** permits strict allowlisted links (`workflow?id=`/`name=`, `stop`, `cancel`, `pause`, `resume`, `settings`) while protecting active shortcut-started dictations (`syrup://stop` and `syrup://cancel` act only on link-started runs; `syrup://pause` and `syrup://workflow` refuse active runs; `syrup://resume` removes only a link pause). Enabling the separate **Let links start dictation** toggle additionally allows `syrup://start` and `syrup://toggle`, always delivering copy-only with zero Accessibility reads. Gated or invalid links are dropped silently with content-free diagnostics only.
- **Opt-in `syrup` CLI (`Contents/Helpers/syrup`):** Off by default and machine-local. Enabling **Allow the syrup command** starts a same-UID Unix domain socket at `~/Library/Application Support/Syrup/Control/control.sock` (`0700` directory, `0600` socket) and unlinks it immediately on opt-out or quit. Supported commands are `status`, `workflows`, `switch`, `start`, `stop`, `toggle`, `cancel`, `pause`, `resume`, `transform` (supporting `--workflow`, `-n`/`--no-newline`, positional text, or stdin), `settings`, `--help`, and `--version`, with `--json` sorted-key output and deterministic exit codes (`0`–`6`). **General > Automation** shows the helper path with **Copy Path** and a non-overwriting **Copy Install Command** (`ln -s` into `~/.local/bin/syrup`, replaced by a notice if running from App Translocation).

## Audio & video file transcription

Choose **Transcribe File…** in either menu bar mode or use Finder **Open With → Syrup** (or drop a single file on the app bundle) to transcribe a local audio or video file up to **60 minutes** long through the active Voice workflow:

- **Supported formats:** `.mp3`, `.wav`/`.wave`, `.m4a`, `.aac`, `.flac`, `.aif`/`.aiff`/`.aifc`, `.caf`, `.mp4`, and `.mov` (registered as `Viewer` with `LSHandlerRank = Alternate` so Syrup never replaces existing default media players). For multi-track movies, Syrup decodes only the first audio track in memory and never writes temporary media or alters the source file.
- **Workflow & delivery:** Always uses the active workflow directly (ignoring per-app/category routing and omitting optional selection context). Selected-text workflows prompt you to choose a Voice workflow first. Delivery is strictly **copy-only** (never touches the microphone, Accessibility, editor focus, caret fit, streaming typist, auto-paste, or Return), and retrying a failed file record from History or a notification stays copy-only too.
- **Pause & cancellation:** **Transcribe File…** and Finder **Open With** work even while **Pause Shortcuts** is enabled. While a file run is active, primary Dictate / Dictate & Send hotkeys are ignored so an accidental tap never cancels a long transcription; cancel immediately via Esc / your custom Cancel shortcut (when unpaused), the floating cue's Cancel button, or **Cancel file transcription** in the menu bar.
- **Privacy & stats:** The open panel discloses the active workflow, 60-minute limit, copy-only delivery, any omitted selection context, and the provider class (or on-Mac execution for Transcribe) without showing credentials or endpoint URLs. Finder **Open With** starts directly copy-only. File paths, filenames, and URLs are never logged or saved in History or notifications. File transcriptions intentionally skip Usage Stats so imported recordings never skew personal speaking WPM, daily word counts, or attribute Finder.
