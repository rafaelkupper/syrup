#!/bin/sh
# Packages the Syrup Alfred 5 workflow into a distributable .alfredworkflow zip archive.
# Usage: build-workflow.sh [output-path]
set -eu

WORKFLOW_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

if [ "$#" -gt 1 ]; then
    printf '%s\n' "Usage: build-workflow.sh [output-path]" >&2
    exit 2
fi

if [ "$#" -eq 1 ]; then
    case "$1" in
        /*)
            OUTPUT_PATH=$1
            ;;
        *)
            OUTPUT_PATH=$(pwd)/$1
            ;;
    esac
else
    OUTPUT_PATH="$WORKFLOW_DIR/Syrup.alfredworkflow"
fi

OUTPUT_DIR=$(dirname -- "$OUTPUT_PATH")
mkdir -p "$OUTPUT_DIR"

STAGE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/syrup-alfred-build.XXXXXX")
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p "$STAGE_DIR/scripts"
cp "$WORKFLOW_DIR/info.plist" "$STAGE_DIR/info.plist"
cp "$WORKFLOW_DIR/icon.png" "$STAGE_DIR/icon.png"
cp "$WORKFLOW_DIR/scripts/syrup-cli.sh" "$STAGE_DIR/scripts/syrup-cli.sh"
cp "$WORKFLOW_DIR/scripts/workflows-filter.py" "$STAGE_DIR/scripts/workflows-filter.py"
cp "$WORKFLOW_DIR/scripts/run-action.sh" "$STAGE_DIR/scripts/run-action.sh"

chmod 0755 \
    "$STAGE_DIR/scripts/syrup-cli.sh" \
    "$STAGE_DIR/scripts/workflows-filter.py" \
    "$STAGE_DIR/scripts/run-action.sh"

rm -f "$OUTPUT_PATH"
(
    cd "$STAGE_DIR"
    /usr/bin/zip -q -X -r "$OUTPUT_PATH" \
        info.plist \
        icon.png \
        scripts/syrup-cli.sh \
        scripts/workflows-filter.py \
        scripts/run-action.sh
)

printf '%s\n' "$OUTPUT_PATH"
