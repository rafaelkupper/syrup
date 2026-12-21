#!/usr/bin/env python3
"""Alfred 5 Script Filter for Syrup (`syrup` and `syrup-wf` keywords).

Uses only Python 3 stdlib and communicates exclusively with Syrup's local
command-line helper via argv lists (never shell interpolation, never logging
user content or workflow names).
"""

import json
import pathlib
import subprocess
import sys

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
CLI_WRAPPER = SCRIPT_DIR / "syrup-cli.sh"
CLI_TIMEOUT_SECONDS = 5

UNREACHABLE_SUBTITLE = (
    "Launch Syrup and enable Settings → General → Automation → Allow the syrup command."
)
MISSING_BINARY_SUBTITLE = (
    "Install Syrup in /Applications, link syrup in Settings → General → Automation, or set SYRUP_CLI."
)


def emit_items(items):
    sys.stdout.write(json.dumps({"items": items}, ensure_ascii=False) + "\n")


def error_item(title, subtitle):
    return {
        "title": title,
        "subtitle": subtitle,
        "valid": False,
    }


def resolve_binary():
    try:
        proc = subprocess.run(
            [str(CLI_WRAPPER), "--which"],
            capture_output=True,
            text=True,
            timeout=CLI_TIMEOUT_SECONDS,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None, error_item("Syrup CLI not found", MISSING_BINARY_SUBTITLE)

    if proc.returncode != 0:
        detail = proc.stderr.strip() or MISSING_BINARY_SUBTITLE
        return None, error_item("Syrup CLI not found", detail)

    binary = proc.stdout.strip()
    if not binary:
        return None, error_item("Syrup CLI not found", MISSING_BINARY_SUBTITLE)
    return binary, None


def run_syrup_json(binary, command_args):
    try:
        proc = subprocess.run(
            [binary, "--json", *command_args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=CLI_TIMEOUT_SECONDS,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None, error_item("Syrup did not respond in time", "Check that Syrup is running and try again.")
    except OSError:
        return None, error_item("Syrup CLI not found", MISSING_BINARY_SUBTITLE)

    payload = None
    raw_stdout = proc.stdout.strip()
    if raw_stdout:
        try:
            parsed = json.loads(raw_stdout)
            if isinstance(parsed, dict):
                payload = parsed
        except json.JSONDecodeError:
            payload = None

    if payload and payload.get("ok") is False:
        err = payload.get("error") if isinstance(payload.get("error"), dict) else {}
        code = str(err.get("code") or "")
        message = str(err.get("message") or "Syrup could not complete that request.")
        if code in {"unreachable", "disabled", "unavailable"} or proc.returncode == 3:
            return None, error_item("Syrup CLI is unavailable", UNREACHABLE_SUBTITLE)
        return None, error_item("Syrup error", message)

    if proc.returncode != 0:
        if proc.returncode == 3:
            return None, error_item("Syrup CLI is unavailable", UNREACHABLE_SUBTITLE)
        return None, error_item("Syrup error", "Syrup could not complete that request.")

    if not payload or payload.get("ok") is not True:
        return None, error_item("Unexpected Syrup response", "Update Syrup and try again.")

    return payload, None


def build_quick_action_items(status):
    phase = str(status.get("phase") or "idle")
    paused = bool(status.get("paused", False))
    pause_reasons = status.get("pauseReasons")
    if not isinstance(pause_reasons, list):
        pause_reasons = []
    active_name = str(status.get("activeWorkflowName") or "").strip()

    if phase == "recording":
        toggle_subtitle = "Recording now — press Return to stop and deliver"
    elif phase in {"transcribing", "translating"}:
        toggle_subtitle = f"Syrup is currently {phase}"
    elif paused:
        toggle_subtitle = "Shortcuts are currently paused"
    elif active_name:
        toggle_subtitle = f"Start voice dictation with {active_name}"
    else:
        toggle_subtitle = "Start voice dictation with the active workflow"

    if paused:
        if "focus" in pause_reasons:
            pause_subtitle = "Resume manual/link pauses (Focus filter is active)"
        else:
            pause_subtitle = "Resume Syrup's global keyboard shortcuts"
        pause_item = {
            "uid": "syrup-action-resume",
            "title": "Resume Shortcuts",
            "subtitle": pause_subtitle,
            "arg": "resume",
            "match": "resume unpause shortcuts hotkeys pause",
            "valid": True,
        }
    else:
        pause_item = {
            "uid": "syrup-action-pause",
            "title": "Pause Shortcuts",
            "subtitle": "Pause Syrup's global keyboard shortcuts",
            "arg": "pause",
            "match": "pause mute shortcuts hotkeys",
            "valid": True,
        }

    return [
        {
            "uid": "syrup-action-toggle",
            "title": "Toggle Dictation",
            "subtitle": toggle_subtitle,
            "arg": "toggle",
            "match": "toggle dictate record voice start stop",
            "valid": True,
        },
        {
            "uid": "syrup-action-start",
            "title": "Start Dictation",
            "subtitle": "Start voice dictation with the active workflow",
            "arg": "start",
            "match": "start dictate record voice",
            "valid": True,
        },
        {
            "uid": "syrup-action-stop",
            "title": "Stop Dictation",
            "subtitle": "Stop recording and process the active dictation",
            "arg": "stop",
            "match": "stop finish dictation record",
            "valid": True,
        },
        {
            "uid": "syrup-action-cancel",
            "title": "Cancel Dictation",
            "subtitle": "Cancel active dictation without touching the clipboard",
            "arg": "cancel",
            "match": "cancel abort discard dictation",
            "valid": True,
        },
        pause_item,
        {
            "uid": "syrup-action-settings",
            "title": "Open Syrup Settings",
            "subtitle": "Open the Syrup Settings window",
            "arg": "settings",
            "match": "settings preferences open config",
            "valid": True,
        },
    ]


def build_workflow_items(workflows):
    items = []
    for workflow in workflows:
        if not isinstance(workflow, dict):
            continue
        wf_id = str(workflow.get("id") or "").strip()
        name = str(workflow.get("name") or "").strip()
        if not wf_id or not name:
            continue

        wf_input = str(workflow.get("input") or "voice")
        active = bool(workflow.get("active", False))
        reads_selection = bool(workflow.get("readsSelection", False))
        transcribe_only = bool(workflow.get("transcribeOnly", False))

        input_label = "Voice" if wf_input == "voice" else "Selected text"
        tags = []
        if active:
            tags.append("Active")
        tags.append(input_label)
        if transcribe_only:
            tags.append("Transcribe")
        if reads_selection:
            tags.append("Reads selection")

        can_dictate = wf_input == "voice" and not reads_selection
        hint = "↩ Switch · ⌘↩ Start dictation · ⌥↩ Toggle" if can_dictate else "↩ Switch workflow"
        subtitle = f"{' · '.join(tags)} — {hint}"

        if can_dictate:
            mods = {
                "cmd": {
                    "valid": True,
                    "arg": f"start:{wf_id}",
                    "subtitle": f"Start dictation with {name}",
                },
                "alt": {
                    "valid": True,
                    "arg": f"toggle:{wf_id}",
                    "subtitle": f"Toggle dictation with {name}",
                },
            }
        else:
            mods = {
                "cmd": {
                    "valid": False,
                    "subtitle": "Workflows that read selected text cannot start dictation via CLI",
                },
            }

        match_tokens = [name, input_label, "workflow"]
        if active:
            match_tokens.append("active")
        if transcribe_only:
            match_tokens.append("transcribe")

        items.append(
            {
                "uid": f"syrup-workflow-{wf_id}",
                "title": f"✓ {name}" if active else name,
                "subtitle": subtitle,
                "arg": f"switch:{wf_id}",
                "match": " ".join(match_tokens),
                "mods": mods,
                "valid": True,
            }
        )
    return items


def filter_items(items, query):
    tokens = [tok for tok in query.strip().lower().split() if tok]
    if not tokens:
        return items
    matched = []
    for item in items:
        haystack = " ".join(
            [
                str(item.get("title") or ""),
                str(item.get("subtitle") or ""),
                str(item.get("match") or ""),
            ]
        ).lower()
        if all(token in haystack for token in tokens):
            matched.append(item)
    return matched


def parse_args(argv):
    mode = "all"
    query_parts = []
    idx = 0
    parsing_options = True
    while idx < len(argv):
        arg = argv[idx]
        if parsing_options and arg == "--":
            parsing_options = False
            idx += 1
            continue
        if parsing_options and arg == "--mode" and idx + 1 < len(argv):
            mode = argv[idx + 1]
            idx += 2
            continue
        parsing_options = False
        query_parts.append(arg)
        idx += 1
    if mode not in {"all", "workflows"}:
        mode = "all"
    return mode, " ".join(query_parts)


def main(argv):
    mode, query = parse_args(argv)
    binary, err = resolve_binary()
    if err is not None:
        emit_items([err])
        return 0

    workflows_payload, err = run_syrup_json(binary, ["workflows"])
    if err is not None:
        emit_items([err])
        return 0

    workflows = workflows_payload.get("workflows")
    if not isinstance(workflows, list):
        emit_items([error_item("Unexpected Syrup response", "Missing workflows payload.")])
        return 0

    items = []
    if mode == "all":
        status_payload, status_err = run_syrup_json(binary, ["status"])
        if status_err is not None:
            emit_items([status_err])
            return 0
        status = status_payload.get("status")
        if not isinstance(status, dict):
            emit_items([error_item("Unexpected Syrup response", "Missing status payload.")])
            return 0
        items.extend(build_quick_action_items(status))

    items.extend(build_workflow_items(workflows))
    filtered = filter_items(items, query)

    if not filtered:
        empty_title = (
            "No matching Syrup workflows" if mode == "workflows" else "No matching Syrup actions or workflows"
        )
        emit_items([error_item(empty_title, "Try another keyword or clear your query.")])
        return 0

    emit_items(filtered)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
