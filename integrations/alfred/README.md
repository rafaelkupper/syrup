# Syrup for Alfred 5

Control [Syrup](../../README.md) from Alfred 5 using Syrup's bundled local `syrup` command-line helper (`Syrup.app/Contents/Helpers/syrup`).

## Prerequisites

1. Install and launch **Syrup** (for example in `/Applications/Syrup.app`).
2. Open **Syrup Settings → General → Automation** and turn on **Allow the syrup command**.
3. *(Optional)* Click **Copy Install Command** in **General → Automation** to link `syrup` into `~/.local/bin/syrup`, or configure **Syrup CLI Path** (`SYRUP_CLI`) inside Alfred's workflow configuration. By default, `scripts/syrup-cli.sh` searches `SYRUP_CLI`, `PATH`, `~/.local/bin/syrup`, `/opt/homebrew/bin/syrup`, `/usr/local/bin/syrup`, and `/Applications/Syrup.app/Contents/Helpers/syrup`.

## Build & Install

```sh
./integrations/alfred/build-workflow.sh
open integrations/alfred/Syrup.alfredworkflow
```

You can also pass a custom output path, e.g. `./integrations/alfred/build-workflow.sh /tmp/Syrup.alfredworkflow`.

## Keywords & Actions

- **`syrup [query]`** — Lists quick actions (**Toggle Dictation**, **Start Dictation**, **Stop Dictation**, **Cancel Dictation**, dynamic **Pause/Resume Shortcuts**, **Open Syrup Settings**) alongside your Syrup workflows.
- **`syrup-wf [query]`** — Filters and switches Syrup workflows:
  - `Return` switches the active workflow (`syrup --json switch <id>`).
  - `⌘↩` starts dictation with that voice workflow (`syrup --json start --workflow <id>`).
  - `⌥↩` toggles dictation with that voice workflow (`syrup --json toggle --workflow <id>`).
- **`syrup-transform <text>`** and **Universal Action → Transform with Syrup** — Pipes text to `syrup --json transform [--workflow <id>] -` over standard input (never in `syrup` argv) and copies the result to the clipboard only when transformation succeeds. Configure `SYRUP_TRANSFORM_WORKFLOW` in workflow settings to target a specific workflow instead of the active one.

Alfred runs the list script once, when you type `syrup` or `syrup-wf`, and then filters the list itself as you type. An item stays listed while every word you type starts one of its words, in any order. The status shown with an action, such as **Recording now**, is from the moment you typed the keyword.

## Privacy & permissions

- Requires **no new macOS permissions** on Syrup.
- Uses Python 3 standard library only (`workflows-filter.py`) and POSIX shell scripts with argv-only execution (zero shell interpolation, zero user-content logging).
- Failed transformations leave the clipboard untouched.
