#!/bin/sh
# Resolves Syrup's bundled `syrup` CLI helper and forwards arguments via exec.
# Never interpolates user text into a shell string and never logs user content.
set -eu

expand_home() {
    case "$1" in
        "~")
            printf '%s\n' "${HOME:-}"
            ;;
        "~/"*)
            printf '%s/%s\n' "${HOME:-}" "${1#"~/"}"
            ;;
        *)
            printf '%s\n' "$1"
            ;;
    esac
}

is_executable_file() {
    [ -n "$1" ] && [ -f "$1" ] && [ -x "$1" ]
}

resolve_syrup_cli() {
    if [ -n "${SYRUP_CLI:-}" ]; then
        configured=$(expand_home "$SYRUP_CLI")
        if is_executable_file "$configured"; then
            printf '%s\n' "$configured"
            return 0
        fi
        printf '%s\n' "Configured SYRUP_CLI path was not found or is not executable. Update SYRUP_CLI in workflow configuration." >&2
        return 127
    fi

    if from_path=$(command -v syrup 2>/dev/null); then
        if is_executable_file "$from_path"; then
            printf '%s\n' "$from_path"
            return 0
        fi
    fi

    for candidate in \
        "${HOME:-}/.local/bin/syrup" \
        "/opt/homebrew/bin/syrup" \
        "/usr/local/bin/syrup" \
        "/Applications/Syrup.app/Contents/Helpers/syrup" \
        "${HOME:-}/Applications/Syrup.app/Contents/Helpers/syrup"
    do
        if is_executable_file "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    printf '%s\n' "Syrup CLI not found. Install Syrup in /Applications, link syrup in Settings → General → Automation, or set SYRUP_CLI." >&2
    return 127
}

if [ "${1:-}" = "--which" ]; then
    resolve_syrup_cli
    exit $?
fi

if [ "$#" -eq 0 ]; then
    printf '%s\n' "Usage: syrup-cli.sh [--which | <syrup arguments...>]" >&2
    exit 2
fi

syrup_bin=$(resolve_syrup_cli)
exec "$syrup_bin" "$@"
