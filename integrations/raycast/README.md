# Syrup for Raycast

Control [Syrup](../../README.md) from Raycast using Syrup's bundled local `syrup` command-line helper (`Syrup.app/Contents/Helpers/syrup`).

## Prerequisites

1. Install and launch **Syrup** (for example in `/Applications/Syrup.app`).
2. Open **Syrup Settings → General → Automation** and turn on **Allow the syrup command**.
3. *(Optional)* Click **Copy Install Command** in **General → Automation** to link `syrup` into `~/.local/bin/syrup`, or set **Syrup CLI Path** in this extension's preferences. If left blank, the extension automatically checks `PATH`, `~/.local/bin/syrup`, `/opt/homebrew/bin/syrup`, `/usr/local/bin/syrup`, and `/Applications/Syrup.app/Contents/Helpers/syrup`.

## Install in Raycast

```sh
cd integrations/raycast
npm install
npm run dev
```

Raycast imports the extension automatically while `npm run dev` runs and keeps it available afterward.

## Commands

| Command | CLI action | Description |
| --- | --- | --- |
| **Toggle Dictation** | `syrup --json toggle` | Start voice dictation, or stop recording and deliver if active. |
| **Start Dictation** | `syrup --json start` | Start voice dictation with the active workflow. |
| **Stop Dictation** | `syrup --json stop` | Stop recording and process the active dictation. |
| **Cancel Dictation** | `syrup --json cancel` | Cancel the active dictation without touching the clipboard. |
| **Switch Workflow** | `syrup --json workflows`, `switch`, `start --workflow`, `toggle --workflow` | Search workflows, view active status and input mode, switch the active workflow, or start/toggle dictation with a specific voice workflow. |
| **Transform Text** | `syrup --json transform [--workflow <id>] -` | Transform selected text or typed input over standard input, then inspect, copy, or paste the result. |
| **Toggle Pause Shortcuts** | `syrup --json status`, `pause`, `resume` | Pause or resume Syrup's global keyboard shortcuts. |
| **Open Settings** | `syrup --json settings` | Open the Syrup Settings window. |

## Privacy & permissions

- Requires **no new macOS permissions** on Syrup.
- Communicates only over Syrup's local same-user Unix domain socket via `execFile` with argument arrays (never shell string interpolation).
- **Transform Text** always pipes text over standard input (`stdin`) — never in command arguments — and never writes user text to logs, Syrup history, or Syrup's clipboard until you explicitly copy or paste from Raycast.
