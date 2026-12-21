#!/bin/sh
# Executes Syrup control actions and stdin-piped text transforms for Alfred 5.
# Never passes user text in `syrup` argv and never logs user content.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
CLI_WRAPPER="$SCRIPT_DIR/syrup-cli.sh"

if [ "$#" -lt 1 ]; then
    printf '%s\n' "Usage: run-action.sh <action> [args...]" >&2
    exit 2
fi

SYRUP_BIN=$("$CLI_WRAPPER" --which)

run_control_action() {
    success_message=$1
    shift
    python3 -I -c '
import json
import subprocess
import sys

binary = sys.argv[1]
success_message = sys.argv[2]
command_args = sys.argv[3:]

proc = subprocess.run(
    [binary, "--json", *command_args],
    stdin=subprocess.DEVNULL,
    capture_output=True,
    text=True,
    check=False,
)

payload = None
raw = proc.stdout.strip()
if raw:
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            payload = parsed
    except json.JSONDecodeError:
        payload = None

if proc.returncode == 0 and payload and payload.get("ok") is True:
    sys.stdout.write(success_message + "\n")
    sys.exit(0)

err = payload.get("error") if isinstance(payload, dict) and isinstance(payload.get("error"), dict) else {}
code = str(err.get("code") or "")
if proc.returncode == 3 or code in {"unreachable", "disabled", "unavailable"}:
    message = "Syrup is not running or command-line access is turned off in Settings → General → Automation."
else:
    message = str(err.get("message") or proc.stderr.strip() or "Syrup could not complete that action.")

sys.stderr.write(message + "\n")
sys.exit(proc.returncode if proc.returncode != 0 else 1)
' "$SYRUP_BIN" "$success_message" "$@"
}

run_transform_stdin() {
    workflow_ref=$1
    python3 -I -c '
import json
import os
import subprocess
import sys

binary = sys.argv[1]
workflow_ref = sys.argv[2].strip()

args = [binary, "--json", "transform"]
if workflow_ref:
    args.extend(["--workflow", workflow_ref])
args.append("-")

input_bytes = sys.stdin.buffer.read()
proc = subprocess.run(
    args,
    input=input_bytes,
    capture_output=True,
    check=False,
)

payload = None
raw = proc.stdout.decode("utf-8", errors="replace").strip()
if raw:
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            payload = parsed
    except json.JSONDecodeError:
        payload = None

if proc.returncode == 0 and payload and payload.get("ok") is True and isinstance(payload.get("text"), str):
    result_text = payload["text"]
    if os.environ.get("SYRUP_COPY_TO_CLIPBOARD") == "1":
        subprocess.run(
            ["/usr/bin/pbcopy"],
            input=result_text.encode("utf-8"),
            check=True,
        )
    sys.stdout.write(result_text)
    sys.exit(0)

err = payload.get("error") if isinstance(payload, dict) and isinstance(payload.get("error"), dict) else {}
code = str(err.get("code") or "")
if proc.returncode == 3 or code in {"unreachable", "disabled", "unavailable"}:
    message = "Syrup is not running or command-line access is turned off in Settings → General → Automation."
else:
    stderr_text = proc.stderr.decode("utf-8", errors="replace").strip()
    message = str(err.get("message") or stderr_text or "Syrup could not transform that text.")

sys.stderr.write(message + "\n")
sys.exit(proc.returncode if proc.returncode != 0 else 1)
' "$SYRUP_BIN" "$workflow_ref"
}

action=$1
shift

case "$action" in
    toggle)
        run_control_action "Toggled Syrup dictation" toggle
        ;;
    start)
        run_control_action "Started Syrup dictation" start
        ;;
    stop)
        run_control_action "Stopped Syrup dictation" stop
        ;;
    cancel)
        run_control_action "Canceled Syrup dictation" cancel
        ;;
    pause)
        run_control_action "Paused Syrup shortcuts" pause
        ;;
    resume)
        run_control_action "Resumed Syrup shortcuts" resume
        ;;
    settings)
        run_control_action "Opened Syrup Settings" settings
        ;;
    switch:*)
        workflow_id=${action#switch:}
        if [ -z "$workflow_id" ]; then
            printf '%s\n' "Missing workflow identifier for switch." >&2
            exit 2
        fi
        run_control_action "Switched active Syrup workflow" switch "$workflow_id"
        ;;
    start:*)
        workflow_id=${action#start:}
        if [ -z "$workflow_id" ]; then
            printf '%s\n' "Missing workflow identifier for start." >&2
            exit 2
        fi
        run_control_action "Started Syrup dictation" start --workflow "$workflow_id"
        ;;
    toggle:*)
        workflow_id=${action#toggle:}
        if [ -z "$workflow_id" ]; then
            printf '%s\n' "Missing workflow identifier for toggle." >&2
            exit 2
        fi
        run_control_action "Toggled Syrup dictation" toggle --workflow "$workflow_id"
        ;;
    transform)
        workflow_ref=${SYRUP_TRANSFORM_WORKFLOW:-}
        if [ "$#" -eq 2 ] && [ "$1" = "--workflow" ]; then
            workflow_ref=$2
        elif [ "$#" -ne 0 ]; then
            printf '%s\n' "Usage: run-action.sh transform [--workflow <name-or-uuid>] < input.txt" >&2
            exit 2
        fi
        run_transform_stdin "$workflow_ref"
        ;;
    transform:*)
        workflow_ref=${action#transform:}
        if [ -z "$workflow_ref" ]; then
            printf '%s\n' "Missing workflow identifier for transform." >&2
            exit 2
        fi
        run_transform_stdin "$workflow_ref"
        ;;
    transform-arg)
        if [ "$#" -lt 1 ]; then
            printf '%s\n' "Enter text to transform." >&2
            exit 2
        fi
        workflow_ref=${SYRUP_TRANSFORM_WORKFLOW:-}
        printf '%s' "$1" | run_transform_stdin "$workflow_ref"
        ;;
    *)
        printf '%s\n' "Unknown Syrup workflow action." >&2
        exit 2
        ;;
esac
