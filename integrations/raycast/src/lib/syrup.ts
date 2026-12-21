import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { getPreferenceValues, showHUD, showToast, Toast } from "@raycast/api";

export interface SyrupPreferences {
  syrupBinaryPath?: string;
}

export type SyrupPhase = "idle" | "recording" | "transcribing" | "translating" | "error";
export type SyrupWorkflowInput = "voice" | "selection";

export interface SyrupStatus {
  phase: SyrupPhase;
  paused: boolean;
  pauseReasons: string[];
  activeWorkflowID: string;
  activeWorkflowName: string;
}

export interface SyrupWorkflow {
  id: string;
  name: string;
  input: SyrupWorkflowInput;
  active: boolean;
  readsSelection: boolean;
  transcribeOnly: boolean;
}

interface ControlErrorPayload {
  code?: string;
  message?: string;
}

interface ControlResponsePayload {
  ok?: boolean;
  status?: SyrupStatus;
  workflows?: SyrupWorkflow[];
  workflow?: SyrupWorkflow;
  text?: string;
  error?: ControlErrorPayload;
}

export const MAXIMUM_TRANSFORM_CHARACTERS = 20_000;

const DEFAULT_TIMEOUT_MS = 10_000;
const TRANSFORM_TIMEOUT_MS = 65_000;
const MAX_OUTPUT_BYTES = 4 * 1024 * 1024;

const UNREACHABLE_GUIDANCE =
  "Open Syrup and enable Settings → General → Automation → Allow the syrup command.";

export class SyrupCLIError extends Error {
  readonly code: string;
  readonly isUnreachable: boolean;

  constructor(code: string, message: string, isUnreachable = false) {
    super(message);
    this.name = "SyrupCLIError";
    this.code = code;
    this.isUnreachable = isUnreachable;
  }
}

function expandHome(filePath: string): string {
  if (filePath === "~") {
    return os.homedir();
  }
  if (filePath.startsWith("~/")) {
    return path.join(os.homedir(), filePath.slice(2));
  }
  return filePath;
}

function isExecutableFile(candidate: string): boolean {
  try {
    const stat = fs.statSync(candidate);
    if (!stat.isFile()) {
      return false;
    }
    fs.accessSync(candidate, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

export function resolveSyrupBinary(): string {
  const preferences = getPreferenceValues<SyrupPreferences>();
  const configured = preferences.syrupBinaryPath?.trim();

  if (configured) {
    const expanded = expandHome(configured);
    if (isExecutableFile(expanded)) {
      return expanded;
    }
    throw new SyrupCLIError(
      "binary_not_found",
      "Configured Syrup CLI path was not found or is not executable. Update Syrup CLI Path in extension preferences.",
      true,
    );
  }

  const candidates: string[] = [];
  const pathEnv = process.env.PATH ?? "";
  for (const directory of pathEnv.split(path.delimiter)) {
    const trimmed = directory.trim();
    if (trimmed) {
      candidates.push(path.join(trimmed, "syrup"));
    }
  }

  const home = os.homedir();
  candidates.push(
    path.join(home, ".local", "bin", "syrup"),
    "/opt/homebrew/bin/syrup",
    "/usr/local/bin/syrup",
    "/Applications/Syrup.app/Contents/Helpers/syrup",
    path.join(home, "Applications", "Syrup.app", "Contents", "Helpers", "syrup"),
  );

  for (const candidate of candidates) {
    if (isExecutableFile(candidate)) {
      return candidate;
    }
  }

  throw new SyrupCLIError(
    "binary_not_found",
    "Syrup CLI not found. Install Syrup in /Applications, link the helper from Syrup Settings → General → Automation, or set Syrup CLI Path in extension preferences.",
    true,
  );
}

function parseResponseJSON(stdout: string): ControlResponsePayload | null {
  const trimmed = stdout.trim();
  if (!trimmed) {
    return null;
  }
  try {
    const parsed: unknown = JSON.parse(trimmed);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as ControlResponsePayload;
    }
    return null;
  } catch {
    return null;
  }
}

function mapFailurePayload(payload: ControlResponsePayload | null, exitCode?: number): SyrupCLIError {
  const code = payload?.error?.code ?? (exitCode === 3 ? "unreachable" : "protocol_error");
  if (code === "unreachable" || code === "disabled" || code === "unavailable" || exitCode === 3) {
    return new SyrupCLIError(code, UNREACHABLE_GUIDANCE, true);
  }
  const message = payload?.error?.message?.trim() || "Syrup could not complete that request.";
  return new SyrupCLIError(code, message, false);
}

function runSyrupJSON(
  commandArgs: readonly string[],
  options?: { stdinText?: string; timeoutMs?: number },
): Promise<ControlResponsePayload> {
  const binary = resolveSyrupBinary();
  const argv = ["--json", ...commandArgs];
  const timeoutMs = options?.timeoutMs ?? DEFAULT_TIMEOUT_MS;

  return new Promise((resolve, reject) => {
    const child = execFile(
      binary,
      argv,
      {
        encoding: "utf8",
        maxBuffer: MAX_OUTPUT_BYTES,
        timeout: timeoutMs,
      },
      (error, stdout) => {
        const payload = parseResponseJSON(stdout);
        const numericExit = typeof error?.code === "number" ? error.code : undefined;

        if (payload && payload.ok === false) {
          reject(mapFailurePayload(payload, numericExit));
          return;
        }

        if (error) {
          if (error.code === "ENOENT") {
            reject(
              new SyrupCLIError(
                "binary_not_found",
                "Syrup CLI executable could not be started. Check Syrup CLI Path in extension preferences.",
                true,
              ),
            );
            return;
          }
          if (error.killed || error.code === "ETIMEDOUT") {
            reject(new SyrupCLIError("timed_out", "Syrup did not respond in time.", false));
            return;
          }
          reject(mapFailurePayload(payload, numericExit));
          return;
        }

        if (!payload || payload.ok !== true) {
          reject(new SyrupCLIError("protocol_error", "Received an unexpected response from the syrup CLI.", false));
          return;
        }

        resolve(payload);
      },
    );

    if (child.stdin) {
      child.stdin.on("error", () => {
        // Ignore EPIPE when the CLI exits early (for example when Syrup is not running).
      });
      if (options?.stdinText !== undefined) {
        child.stdin.end(options.stdinText, "utf8");
      } else {
        child.stdin.end();
      }
    }
  });
}

export async function getStatus(): Promise<SyrupStatus> {
  const response = await runSyrupJSON(["status"]);
  if (!response.status) {
    throw new SyrupCLIError("protocol_error", "Syrup did not return a status payload.");
  }
  return response.status;
}

export async function listWorkflows(): Promise<SyrupWorkflow[]> {
  const response = await runSyrupJSON(["workflows"]);
  if (!Array.isArray(response.workflows)) {
    throw new SyrupCLIError("protocol_error", "Syrup did not return a workflows list.");
  }
  return response.workflows;
}

export async function switchWorkflow(workflowID: string): Promise<SyrupWorkflow> {
  const response = await runSyrupJSON(["switch", workflowID]);
  if (!response.workflow) {
    throw new SyrupCLIError("protocol_error", "Syrup did not return the selected workflow.");
  }
  return response.workflow;
}

export async function startDictation(workflowID?: string): Promise<void> {
  const args = workflowID ? ["start", "--workflow", workflowID] : ["start"];
  await runSyrupJSON(args);
}

export async function stopDictation(): Promise<void> {
  await runSyrupJSON(["stop"]);
}

export async function toggleDictation(workflowID?: string): Promise<void> {
  const args = workflowID ? ["toggle", "--workflow", workflowID] : ["toggle"];
  await runSyrupJSON(args);
}

export async function cancelDictation(): Promise<void> {
  await runSyrupJSON(["cancel"]);
}

export async function pauseShortcuts(): Promise<void> {
  await runSyrupJSON(["pause"]);
}

export async function resumeShortcuts(): Promise<void> {
  await runSyrupJSON(["resume"]);
}

export async function openSettings(): Promise<void> {
  await runSyrupJSON(["settings"]);
}

export async function transformText(text: string, workflowID?: string): Promise<string> {
  const trimmed = text.trim();
  if (!trimmed) {
    throw new SyrupCLIError("empty_text", "Enter text to transform.");
  }
  if (trimmed.length > MAXIMUM_TRANSFORM_CHARACTERS) {
    throw new SyrupCLIError(
      "text_too_long",
      `Text must be ${MAXIMUM_TRANSFORM_CHARACTERS.toLocaleString("en-US")} characters or fewer.`,
    );
  }
  const args = workflowID ? ["transform", "--workflow", workflowID, "-"] : ["transform", "-"];
  const response = await runSyrupJSON(args, {
    stdinText: text,
    timeoutMs: TRANSFORM_TIMEOUT_MS,
  });
  if (typeof response.text !== "string") {
    throw new SyrupCLIError("protocol_error", "Syrup did not return transformed text.");
  }
  return response.text;
}

export function describeSyrupError(error: unknown, fallbackTitle: string): { title: string; message: string } {
  if (error instanceof SyrupCLIError) {
    if (error.code === "binary_not_found") {
      return { title: "Syrup CLI Not Found", message: error.message };
    }
    if (error.isUnreachable) {
      return { title: "Syrup CLI Unavailable", message: error.message };
    }
    return { title: fallbackTitle, message: error.message };
  }
  return { title: fallbackTitle, message: "An unexpected error occurred while running the syrup CLI." };
}

export async function showSyrupErrorToast(error: unknown, fallbackTitle: string): Promise<void> {
  const { title, message } = describeSyrupError(error, fallbackTitle);
  await showToast({
    style: Toast.Style.Failure,
    title,
    message,
  });
}

export async function showSyrupErrorHUD(error: unknown, fallbackTitle: string): Promise<void> {
  const { title, message } = describeSyrupError(error, fallbackTitle);
  await showHUD(`${title}: ${message}`);
}
