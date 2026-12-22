#!/usr/bin/env python3
"""Alfred 5 Script Filter for Syrup (`syrup` and `syrup-wf` keywords).

Alfred runs this once per keyword and filters the items itself while the user types.
It lists an item when every typed word starts a word of the item's `match`.

Uses only Python 3 stdlib and communicates exclusively with Syrup's local
command-line helper via argv lists (never shell interpolation, never logging
user content or workflow names).
"""

import json
import pathlib
import re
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


def match_words(*texts):
    """The `match` text Alfred filters an item on: each word of `texts` once."""
    return " ".join(dict.fromkeys(" ".join(texts).split()))


def error_item(title, subtitle):
    # Alfred filters this item too, so it answers to the words of the actions it stands in for.
    actions = build_quick_action_items({}) + build_quick_action_items({"paused": True})
    return {
        "title": title,
        "subtitle": subtitle,
        "match": match_words(title, *(action["match"] for action in actions)),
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
            "match": "resume shortcuts unpause keyboard hotkeys pause",
            "valid": True,
        }
    else:
        pause_item = {
            "uid": "syrup-action-pause",
            "title": "Pause Shortcuts",
            "subtitle": "Pause Syrup's global keyboard shortcuts",
            "arg": "pause",
            "match": "pause shortcuts mute keyboard hotkeys",
            "valid": True,
        }

    return [
        {
            "uid": "syrup-action-toggle",
            "title": "Toggle Dictation",
            "subtitle": toggle_subtitle,
            "arg": "toggle",
            "match": "toggle dictation dictate record voice start stop",
            "valid": True,
        },
        {
            "uid": "syrup-action-start",
            "title": "Start Dictation",
            "subtitle": "Start voice dictation with the active workflow",
            "arg": "start",
            "match": "start dictation dictate record voice",
            "valid": True,
        },
        {
            "uid": "syrup-action-stop",
            "title": "Stop Dictation",
            "subtitle": "Stop recording and process the active dictation",
            "arg": "stop",
            "match": "stop dictation finish record",
            "valid": True,
        },
        {
            "uid": "syrup-action-cancel",
            "title": "Cancel Dictation",
            "subtitle": "Cancel active dictation without touching the clipboard",
            "arg": "cancel",
            "match": "cancel dictation abort discard",
            "valid": True,
        },
        pause_item,
        {
            "uid": "syrup-action-settings",
            "title": "Open Syrup Settings",
            "subtitle": "Open the Syrup Settings window",
            "arg": "settings",
            "match": "open syrup settings preferences config",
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

        # Only the start of a word matches, so a word behind punctuation ("Email/Slack") is listed again.
        keywords = [name, *re.findall(r"\w+", name), *tags, "switch workflow"]
        if can_dictate:
            keywords.append("start toggle dictation")

        items.append(
            {
                "uid": f"syrup-workflow-{wf_id}",
                "title": f"✓ {name}" if active else name,
                "subtitle": subtitle,
                "arg": f"switch:{wf_id}",
                "match": match_words(*keywords),
                "mods": mods,
                "valid": True,
            }
        )
    return items


def main(argv):
    workflows_only = argv == ["--mode", "workflows"]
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
    if not workflows_only:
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
    emit_items(items or [error_item("No Syrup workflows", "Add one in Syrup Settings → Workflows.")])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
