"""Automated validation and end-to-end tests for Raycast & Alfred launcher integrations."""

import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import tempfile
import textwrap
import unittest
import zipfile


REPO_ROOT = Path(__file__).resolve().parent.parent
RAYCAST_DIR = REPO_ROOT / "integrations" / "raycast"
ALFRED_DIR = REPO_ROOT / "integrations" / "alfred"
SWIFT_ARGS_FILE = REPO_ROOT / "Sources" / "Control" / "SyrupToolArguments.swift"


def parse_swift_cli_contract():
    """Extract the real subcommands and flags accepted by SyrupToolArguments.swift."""
    source = SWIFT_ARGS_FILE.read_text(encoding="utf-8")

    # Top-level flags in parse(_:allowSocketOverride:)
    parse_match = re.search(
        r"static func parse\b.*?(?=private static func parseCommand)",
        source,
        re.DOTALL,
    )
    if not parse_match:
        raise AssertionError("Could not locate parse(_:) in SyrupToolArguments.swift")
    top_flags = set(re.findall(r'"(--?[A-Za-z][A-Za-z0-9-]*)"', parse_match.group(0)))
    # --socket is Debug-only and must never be used by packaged integrations.
    top_flags.discard("--socket")

    # Commands in parseCommand(_:...)
    cmd_match = re.search(
        r"private static func parseCommand\b.*?(?=private static func noArgumentCommand)",
        source,
        re.DOTALL,
    )
    if not cmd_match:
        raise AssertionError("Could not locate parseCommand(_:) in SyrupToolArguments.swift")
    commands = set(re.findall(r'case\s+"([a-z][a-z0-9-]*)"\s*:', cmd_match.group(0)))

    # Subcommand options across helper parsers.
    helper_section = source[cmd_match.end():]
    sub_flags = set(re.findall(r'"(--?[A-Za-z][A-Za-z0-9-]*|--|-)"', helper_section))

    return {
        "top_flags": top_flags,
        "commands": commands,
        "sub_flags": sub_flags,
    }


def create_fake_syrup_stub(directory: Path) -> tuple[Path, Path, Path]:
    """Create an executable fake `syrup` CLI stub plus state and invocation-log files."""
    stub_path = directory / "syrup"
    state_path = directory / "stub_state.json"
    log_path = directory / "stub_calls.jsonl"

    stub_script = textwrap.dedent(
        """\
        #!/usr/bin/env python3
        import json
        import os
        import sys
        from pathlib import Path

        state = json.loads(Path(os.environ["STUB_STATE_FILE"]).read_text(encoding="utf-8"))
        argv = sys.argv[1:]
        stdin_text = sys.stdin.read() if not sys.stdin.isatty() else ""

        with Path(os.environ["STUB_LOG_FILE"]).open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"argv": argv, "stdin": stdin_text}) + "\\n")

        def emit(payload, exit_code=0):
            sys.stdout.write(json.dumps(payload, sort_keys=True) + "\\n")
            sys.exit(exit_code)

        # Enforce SyrupToolArguments.swift ordering: --json must precede <command>.
        json_mode = False
        idx = 0
        while idx < len(argv) and argv[idx].startswith("-"):
            if argv[idx] == "--json":
                json_mode = True
                idx += 1
            else:
                emit({"ok": False, "error": {"code": "usage", "message": f"Unknown option: {argv[idx]}"}}, 2)

        if idx >= len(argv):
            emit({"ok": False, "error": {"code": "usage", "message": "Missing command."}}, 2)

        cmd = argv[idx]
        rest = argv[idx + 1:]

        if "--json" in rest:
            emit({"ok": False, "error": {"code": "usage", "message": f"`{cmd}` does not accept --json after command."}}, 2)

        if state.get("fail_error"):
            err = state["fail_error"]
            emit({"ok": False, "error": {"code": err["code"], "message": err["message"]}}, err.get("exit_code", 3))

        if cmd == "workflows":
            if rest:
                emit({"ok": False, "error": {"code": "usage", "message": "`workflows` takes no args."}}, 2)
            emit({"ok": True, "workflows": state["workflows"]}, 0)

        if cmd == "status":
            if rest:
                emit({"ok": False, "error": {"code": "usage", "message": "`status` takes no args."}}, 2)
            emit({"ok": True, "status": state["status"]}, 0)

        if cmd == "switch":
            if len(rest) != 1:
                emit({"ok": False, "error": {"code": "usage", "message": "Usage: syrup switch <id>"}}, 2)
            for wf in state["workflows"]:
                if wf["id"] == rest[0] or wf["name"] == rest[0]:
                    emit({"ok": True, "workflow": wf}, 0)
            emit({"ok": False, "error": {"code": "workflow_not_found", "message": "That workflow was not found."}}, 4)

        if cmd in {"start", "toggle"}:
            if rest and not (len(rest) == 2 and rest[0] == "--workflow" and rest[1].strip()):
                emit({"ok": False, "error": {"code": "usage", "message": f"Invalid args for {cmd}."}}, 2)
            emit({"ok": True}, 0)

        if cmd in {"stop", "cancel", "pause", "resume", "settings"}:
            if rest:
                emit({"ok": False, "error": {"code": "usage", "message": f"`{cmd}` takes no args."}}, 2)
            emit({"ok": True}, 0)

        if cmd == "transform":
            workflow = None
            pos = []
            i = 0
            while i < len(rest):
                if rest[i] == "--workflow" and i + 1 < len(rest):
                    workflow = rest[i + 1]
                    i += 2
                elif rest[i] in {"-n", "--no-newline"}:
                    i += 1
                else:
                    pos.append(rest[i])
                    i += 1
            if pos != ["-"]:
                emit({"ok": False, "error": {"code": "usage", "message": "Expected `-` stdin marker."}}, 2)
            prefix = f"[{workflow}] " if workflow else ""
            transformed = state.get("transform_override")
            if transformed is None:
                transformed = prefix + stdin_text.upper()
            emit({"ok": True, "text": transformed}, 0)

        emit({"ok": False, "error": {"code": "usage", "message": f"Unknown command: {cmd}"}}, 2)
        """
    )

    stub_path.write_text(stub_script, encoding="utf-8")
    stub_path.chmod(0o755)
    return stub_path, state_path, log_path


DEFAULT_WORKFLOWS = [
    {
        "id": "11111111-1111-4111-8111-111111111111",
        "name": "Translate to English",
        "input": "voice",
        "active": True,
        "readsSelection": False,
        "transcribeOnly": False,
    },
    {
        "id": "22222222-2222-4222-8222-222222222222",
        "name": "Polish Notes",
        "input": "voice",
        "active": False,
        "readsSelection": False,
        "transcribeOnly": False,
    },
    {
        "id": "33333333-3333-4333-8333-333333333333",
        "name": "Quick Transcribe",
        "input": "voice",
        "active": False,
        "readsSelection": False,
        "transcribeOnly": True,
    },
    {
        "id": "44444444-4444-4444-8444-444444444444",
        "name": "Summarize Selection",
        "input": "selection",
        "active": False,
        "readsSelection": True,
        "transcribeOnly": False,
    },
]

DEFAULT_STATUS = {
    "phase": "idle",
    "paused": False,
    "pauseReasons": [],
    "activeWorkflowID": "11111111-1111-4111-8111-111111111111",
    "activeWorkflowName": "Translate to English",
}


def titles_alfred_lists(items: list[dict], query: str) -> list[str]:
    """The titles Alfred keeps for `query` in match mode 2, "Word matching - Any order".

    This follows Alfred's documentation, since Alfred itself does not run here: every typed word has to
    start a word of the item's `match`, in any order and any case. `match` replaces the title.
    """
    typed = query.lower().split()
    return [
        item["title"]
        for item in items
        if all(any(word.startswith(part) for word in item["match"].lower().split()) for part in typed)
    ]


class RaycastIntegrationTests(unittest.TestCase):
    def test_package_manifest_schema_commands_and_files(self):
        manifest_path = RAYCAST_DIR / "package.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

        self.assertEqual(manifest["$schema"], "https://www.raycast.com/schemas/extension.json")
        self.assertEqual(manifest["name"], "syrup")
        self.assertEqual(manifest["title"], "Syrup")
        self.assertIn("macOS", manifest["platforms"])

        icon_path = RAYCAST_DIR / "assets" / manifest["icon"]
        self.assertTrue(icon_path.is_file(), f"Missing Raycast icon: {icon_path}")
        self.assertGreater(icon_path.stat().st_size, 0)

        pref_names = {pref["name"] for pref in manifest.get("preferences", [])}
        self.assertIn("syrupBinaryPath", pref_names)

        expected_commands = {
            "toggle-dictation": "no-view",
            "start-dictation": "no-view",
            "stop-dictation": "no-view",
            "cancel-dictation": "no-view",
            "switch-workflow": "view",
            "transform-text": "view",
            "toggle-pause": "no-view",
            "open-settings": "no-view",
        }
        declared = {}
        for cmd in manifest["commands"]:
            name = cmd["name"]
            declared[name] = cmd["mode"]
            self.assertTrue(cmd["title"].strip())
            self.assertTrue(cmd["description"].strip())
            ts_path = RAYCAST_DIR / "src" / f"{name}.ts"
            tsx_path = RAYCAST_DIR / "src" / f"{name}.tsx"
            self.assertTrue(
                ts_path.is_file() or tsx_path.is_file(),
                f"Declared Raycast command '{name}' is missing src/{name}.ts(x)",
            )
            self.assertFalse(
                ts_path.is_file() and tsx_path.is_file(),
                f"Duplicate .ts and .tsx files for Raycast command '{name}'",
            )
        self.assertEqual(declared, expected_commands)

        # TypeScript config, README, and .gitignore checks.
        tsconfig = json.loads((RAYCAST_DIR / "tsconfig.json").read_text(encoding="utf-8"))
        self.assertTrue(tsconfig["compilerOptions"]["strict"])

        readme = (RAYCAST_DIR / "README.md").read_text(encoding="utf-8")
        self.assertIn("npm install", readme)
        self.assertIn("npm run dev", readme)
        self.assertIn("General → Automation", readme)

        gitignore = (RAYCAST_DIR / ".gitignore").read_text(encoding="utf-8")
        self.assertIn("node_modules/", gitignore)
        self.assertFalse((RAYCAST_DIR / "node_modules").exists())

    def test_no_shell_interpolation_and_no_console_logging_in_raycast_sources(self):
        src_dir = RAYCAST_DIR / "src"
        source_files = sorted(list(src_dir.rglob("*.ts")) + list(src_dir.rglob("*.tsx")))
        self.assertGreaterEqual(len(source_files), 9)

        forbidden_patterns = [
            (r"\bexec\s*\(", "shell-interpolating exec() call"),
            (r"\bexecSync\s*\(", "shell-interpolating execSync() call"),
            (r"\bchild_process\.exec\b", "child_process.exec reference"),
            (r"shell\s*:\s*true", "shell: true option"),
            (r"\bconsole\.(log|error|warn|debug|info)\s*\(", "console logging"),
        ]
        for path in source_files:
            content = path.read_text(encoding="utf-8")
            for pattern, label in forbidden_patterns:
                self.assertIsNone(
                    re.search(pattern, content),
                    f"Forbidden {label} found in {path.relative_to(REPO_ROOT)}",
                )

        syrup_lib = (src_dir / "lib" / "syrup.ts").read_text(encoding="utf-8")
        self.assertRegex(syrup_lib, r"\bexecFile\s*\(")
        self.assertIn("/opt/homebrew/bin/syrup", syrup_lib)
        self.assertIn("/usr/local/bin/syrup", syrup_lib)
        self.assertIn("/Applications/Syrup.app/Contents/Helpers/syrup", syrup_lib)
        self.assertIn("stdinText", syrup_lib)
        self.assertIn("child.stdin.end(options.stdinText", syrup_lib)

    def test_raycast_cli_subcommands_and_flags_match_swift_parser(self):
        contract = parse_swift_cli_contract()
        self.assertGreaterEqual(len(contract["commands"]), 11)
        self.assertIn("--json", contract["top_flags"])
        self.assertIn("--workflow", contract["sub_flags"])

        syrup_lib = (RAYCAST_DIR / "src" / "lib" / "syrup.ts").read_text(encoding="utf-8")
        self.assertIn('const argv = ["--json", ...commandArgs];', syrup_lib)

        invoked_arrays = re.findall(r"\[([^\]]+)\]", syrup_lib)
        found_commands = set()
        found_flags = set()

        for call in re.finditer(r"runSyrupJSON\s*\(([^)]+)\)", syrup_lib):
            expr = call.group(1)
            literals = re.findall(r'"([^"]+)"', expr)
            if literals:
                found_commands.add(literals[0])
                for item in literals[1:]:
                    if item.startswith("-"):
                        found_flags.add(item)

        # Also inspect helper `const args = ...` array literals for start/toggle/transform.
        for match in re.finditer(
            r'const args = [^;]*\["([^"]+)"(?:,\s*"([^"]+)")?[^\]]*\][^;]*;',
            syrup_lib,
        ):
            literals = re.findall(r'"([^"]+)"', match.group(0))
            for lit in literals:
                if lit.startswith("-"):
                    found_flags.add(lit)
                elif lit in contract["commands"]:
                    found_commands.add(lit)

        self.assertEqual(
            found_commands,
            {
                "status",
                "workflows",
                "switch",
                "start",
                "stop",
                "toggle",
                "cancel",
                "pause",
                "resume",
                "settings",
                "transform",
            },
        )
        for cmd in found_commands:
            self.assertIn(cmd, contract["commands"], f"Subcommand '{cmd}' missing in SyrupToolArguments.swift")
        for flag in found_flags:
            self.assertIn(
                flag,
                contract["sub_flags"] | contract["top_flags"],
                f"Flag '{flag}' missing in SyrupToolArguments.swift",
            )
        self.assertIn("-", found_flags)
        self.assertNotIn("--socket", found_flags)
        # Ensure we never pass --json after a subcommand anywhere in Raycast sources.
        self.assertTrue(invoked_arrays)
        self.assertIsNone(re.search(r'"(status|workflows|switch|start|stop|toggle|cancel|pause|resume|settings|transform)"\s*,\s*"--json"', syrup_lib))


class AlfredIntegrationTests(unittest.TestCase):
    def test_info_plist_valid_uids_connections_and_scripts(self):
        plist_path = ALFRED_DIR / "info.plist"
        plist = plistlib.loads(plist_path.read_bytes())

        self.assertEqual(plist["bundleid"], "org.syrup.SyrupApp.alfred")
        self.assertEqual(plist["name"], "Syrup")
        self.assertIn("SYRUP_CLI", plist["variables"])
        self.assertIn("SYRUP_CLI", plist["variablesdontexport"])
        self.assertTrue((ALFRED_DIR / "icon.png").is_file())

        objects = plist["objects"]
        self.assertGreaterEqual(len(objects), 10)
        object_by_uid = {}
        condition_uids_by_object = {}

        for obj in objects:
            uid = obj["uid"]
            self.assertTrue(uid)
            self.assertNotIn(uid, object_by_uid, f"Duplicate Alfred object UID: {uid}")
            object_by_uid[uid] = obj

            config = obj.get("config", {})
            if obj["type"] == "alfred.workflow.utility.conditional":
                condition_uids_by_object[uid] = {
                    cond["uid"] for cond in config.get("conditions", []) if "uid" in cond
                }

            if obj["type"] in {
                "alfred.workflow.input.scriptfilter",
                "alfred.workflow.action.script",
            }:
                # Always pass input via argv (scriptargtype == 1), never shell-interpolated {query}.
                self.assertEqual(config.get("scriptargtype"), 1)
                script_body = config.get("script", "")
                self.assertNotIn("{query}", script_body)
                for rel_script in re.findall(r"\./(scripts/[A-Za-z0-9._-]+)", script_body):
                    script_file = ALFRED_DIR / rel_script
                    self.assertTrue(script_file.is_file(), f"Missing Alfred script: {rel_script}")
                    self.assertTrue(
                        os.access(script_file, os.X_OK),
                        f"Alfred script is not executable: {rel_script}",
                    )

        for src_uid, edges in plist["connections"].items():
            self.assertIn(src_uid, object_by_uid, f"Connection source UID missing: {src_uid}")
            for edge in edges:
                dst_uid = edge["destinationuid"]
                self.assertIn(dst_uid, object_by_uid, f"Connection destination UID missing: {dst_uid}")
                if "sourceoutputuid" in edge:
                    self.assertIn(
                        edge["sourceoutputuid"],
                        condition_uids_by_object.get(src_uid, set()),
                        f"Invalid sourceoutputuid on {src_uid}",
                    )

        for ui_uid in plist["uidata"]:
            self.assertIn(ui_uid, object_by_uid, f"uidata references unknown UID: {ui_uid}")

        keywords = {
            obj["config"].get("keyword")
            for obj in objects
            if obj["type"] in {"alfred.workflow.input.scriptfilter", "alfred.workflow.input.keyword"}
        }
        self.assertEqual(keywords, {"syrup", "syrup-wf", "syrup-transform"})

    def test_script_filters_run_once_and_leave_filtering_to_alfred(self):
        plist = plistlib.loads((ALFRED_DIR / "info.plist").read_bytes())
        filters = {
            obj["config"]["keyword"]: obj["config"]
            for obj in plist["objects"]
            if obj["type"] == "alfred.workflow.input.scriptfilter"
        }
        self.assertEqual(set(filters), {"syrup", "syrup-wf"})
        for keyword, config in filters.items():
            with self.subTest(keyword=keyword):
                self.assertIs(config["alfredfiltersresults"], True)
                self.assertEqual(config["alfredfiltersresultsmatchmode"], 2)
                # The script runs once, so a query reaching it would hide every other item until the
                # keyword is typed again.
                self.assertNotIn("$1", config["script"])

    def test_alfred_cli_subcommands_match_swift_parser(self):
        contract = parse_swift_cli_contract()
        filter_src = (ALFRED_DIR / "scripts" / "workflows-filter.py").read_text(encoding="utf-8")
        action_src = (ALFRED_DIR / "scripts" / "run-action.sh").read_text(encoding="utf-8")

        self.assertIn('[binary, "--json", *command_args]', filter_src)
        self.assertIn('[binary, "--json", *command_args]', action_src)
        self.assertIn('args = [binary, "--json", "transform"]', action_src)

        for cmd in re.findall(r'run_syrup_json\(binary,\s*\["([a-z-]+)"\]\)', filter_src):
            self.assertIn(cmd, contract["commands"])

        for cmd in re.findall(r'run_control_action\s+"[^"]+"\s+([a-z-]+)', action_src):
            self.assertIn(cmd, contract["commands"])

    def _run_filter(self, env, *args):
        return subprocess.run(
            ["python3", "-I", str(ALFRED_DIR / "scripts" / "workflows-filter.py"), *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def _run_action(self, env, *args, stdin_text=None):
        return subprocess.run(
            [str(ALFRED_DIR / "scripts" / "run-action.sh"), *args],
            input=stdin_text,
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def _base_env(self, stub_path: Path | None, state_path: Path, log_path: Path, use_path=False):
        env = {
            "HOME": str(state_path.parent),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "STUB_STATE_FILE": str(state_path),
            "STUB_LOG_FILE": str(log_path),
        }
        # Preserve python3 location if outside /usr/bin (e.g. asdf/homebrew shims).
        py_dir = str(Path(os.path.realpath(os.sys.executable)).parent)
        env["PATH"] = f"{py_dir}:{env['PATH']}"
        if stub_path is not None:
            if use_path:
                env["PATH"] = f"{stub_path.parent}:{env['PATH']}"
            else:
                env["SYRUP_CLI"] = str(stub_path)
        return env

    def test_workflows_filter_lists_every_item_with_the_words_that_find_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": DEFAULT_STATUS}),
                encoding="utf-8",
            )
            env = self._base_env(stub, state_file, log_file, use_path=False)

            # 1) --mode workflows lists all workflows with active marker & modifier rules.
            res = self._run_filter(env, "--mode", "workflows")
            self.assertEqual(res.returncode, 0, res.stderr)
            data = json.loads(res.stdout)
            items = data["items"]
            self.assertEqual(len(items), 4)

            translate = items[0]
            self.assertEqual(translate["title"], "✓ Translate to English")
            self.assertIn("Active", translate["subtitle"])
            self.assertEqual(translate["arg"], f"switch:{DEFAULT_WORKFLOWS[0]['id']}")
            self.assertTrue(translate["mods"]["cmd"]["valid"])
            self.assertEqual(translate["mods"]["cmd"]["arg"], f"start:{DEFAULT_WORKFLOWS[0]['id']}")
            self.assertEqual(translate["mods"]["alt"]["arg"], f"toggle:{DEFAULT_WORKFLOWS[0]['id']}")

            selection_wf = items[3]
            self.assertEqual(selection_wf["title"], "Summarize Selection")
            self.assertFalse(selection_wf["mods"]["cmd"]["valid"])

            # 2) Workflows are found by name, in any word order, and by what their subtitle says.
            self.assertEqual(titles_alfred_lists(items, "polish"), ["Polish Notes"])
            self.assertEqual(titles_alfred_lists(items, "NOTES pol"), ["Polish Notes"])
            self.assertEqual(titles_alfred_lists(items, "active"), ["✓ Translate to English"])
            self.assertEqual(titles_alfred_lists(items, "selected text"), ["Summarize Selection"])
            self.assertEqual(titles_alfred_lists(items, "start polish"), ["Polish Notes"])
            self.assertEqual(titles_alfred_lists(items, "start summarize"), [])
            self.assertEqual(titles_alfred_lists(items, "nomatchxyz"), [])

            # 3) --mode all includes quick commands + workflows and resolves via PATH too.
            path_env = self._base_env(stub, state_file, log_file, use_path=True)
            all_res = self._run_filter(path_env, "--mode", "all")
            self.assertEqual(all_res.returncode, 0, all_res.stderr)
            all_items = json.loads(all_res.stdout)["items"]
            args = [item["arg"] for item in all_items]
            for expected in ("toggle", "start", "stop", "cancel", "pause", "settings"):
                self.assertIn(expected, args)
            self.assertIn(f"switch:{DEFAULT_WORKFLOWS[0]['id']}", args)

            # `match` replaces the title, so it has to hold the title's own words.
            for item in all_items:
                self.assertIn(item["title"], titles_alfred_lists(all_items, item["title"].removeprefix("✓ ")))
            self.assertEqual(
                titles_alfred_lists(all_items, "dictation")[:4],
                ["Toggle Dictation", "Start Dictation", "Stop Dictation", "Cancel Dictation"],
            )
            self.assertEqual(titles_alfred_lists(all_items, "pref"), ["Open Syrup Settings"])

            # Verify every stub invocation put --json before the subcommand.
            calls = [json.loads(line) for line in log_file.read_text(encoding="utf-8").splitlines()]
            self.assertTrue(calls)
            for call in calls:
                self.assertEqual(call["argv"][0], "--json")

    def test_workflows_filter_finds_words_behind_punctuation_and_reports_an_empty_list(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)
            env = self._base_env(stub, state_file, log_file)

            slack = dict(DEFAULT_WORKFLOWS[1], name="Email/Slack (work)")
            state_file.write_text(json.dumps({"workflows": [slack], "status": DEFAULT_STATUS}), encoding="utf-8")
            res = self._run_filter(env, "--mode", "workflows")
            self.assertEqual(res.returncode, 0, res.stderr)
            items = json.loads(res.stdout)["items"]
            for query in ("email/slack", "slack", "work", "(work"):
                self.assertEqual(titles_alfred_lists(items, query), ["Email/Slack (work)"], query)

            state_file.write_text(json.dumps({"workflows": [], "status": DEFAULT_STATUS}), encoding="utf-8")
            empty = self._run_filter(env, "--mode", "workflows")
            self.assertEqual(empty.returncode, 0, empty.stderr)
            empty_items = json.loads(empty.stdout)["items"]
            self.assertEqual([item["title"] for item in empty_items], ["No Syrup workflows"])
            self.assertFalse(empty_items[0]["valid"])

    def test_workflows_filter_pause_resume_reflects_live_status(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)

            # Paused manually -> Resume Shortcuts.
            paused_status = dict(DEFAULT_STATUS, paused=True, pauseReasons=["manual"])
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": paused_status}),
                encoding="utf-8",
            )
            env = self._base_env(stub, state_file, log_file)
            res = self._run_filter(env, "--mode", "all")
            self.assertEqual(res.returncode, 0)
            items = json.loads(res.stdout)["items"]
            self.assertEqual(titles_alfred_lists(items, "resume"), ["Resume Shortcuts"])
            self.assertEqual(titles_alfred_lists(items, "pause"), ["Resume Shortcuts"])
            resume = next(item for item in items if item["title"] == "Resume Shortcuts")
            self.assertEqual(resume["arg"], "resume")

            # Paused by Focus -> subtitle notes Focus filter.
            focus_status = dict(DEFAULT_STATUS, paused=True, pauseReasons=["focus"])
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": focus_status}),
                encoding="utf-8",
            )
            res_focus = self._run_filter(env, "--mode", "all")
            self.assertEqual(res_focus.returncode, 0)
            focus_items = json.loads(res_focus.stdout)["items"]
            focus_resume = next(item for item in focus_items if item["arg"] == "resume")
            self.assertIn("Focus", focus_resume["subtitle"])

    def test_workflows_filter_cli_disabled_and_missing_binary_return_guidance_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)

            for code in ("disabled", "unreachable"):
                state_file.write_text(
                    json.dumps(
                        {
                            "workflows": [],
                            "status": DEFAULT_STATUS,
                            "fail_error": {
                                "code": code,
                                "message": "CLI disabled.",
                                "exit_code": 3,
                            },
                        }
                    ),
                    encoding="utf-8",
                )
                env = self._base_env(stub, state_file, log_file)
                res = self._run_filter(env, "--mode", "all")
                self.assertEqual(res.returncode, 0, res.stderr)
                items = json.loads(res.stdout)["items"]
                self.assertEqual(len(items), 1)
                self.assertFalse(items[0]["valid"])
                self.assertIn("General → Automation", items[0]["subtitle"])
                # The guidance stays listed while someone types the action they came for.
                for query in ("toggle dictation", "start", "pause", "resume short", "settings"):
                    self.assertEqual(titles_alfred_lists(items, query), [items[0]["title"]], query)

            # Missing binary via invalid SYRUP_CLI returns non-crashing guidance JSON.
            missing_env = self._base_env(root / "nonexistent-syrup", state_file, log_file)
            res_missing = self._run_filter(missing_env, "--mode", "all")
            self.assertEqual(res_missing.returncode, 0, res_missing.stderr)
            missing_items = json.loads(res_missing.stdout)["items"]
            self.assertEqual(len(missing_items), 1)
            self.assertFalse(missing_items[0]["valid"])
            self.assertIn("SYRUP_CLI", missing_items[0]["subtitle"])

    def test_run_action_executes_control_commands_and_handles_errors(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": DEFAULT_STATUS}),
                encoding="utf-8",
            )
            env = self._base_env(stub, state_file, log_file)

            wf_id = DEFAULT_WORKFLOWS[1]["id"]
            cases = [
                ("toggle", ["--json", "toggle"]),
                ("start", ["--json", "start"]),
                ("stop", ["--json", "stop"]),
                ("cancel", ["--json", "cancel"]),
                ("pause", ["--json", "pause"]),
                ("resume", ["--json", "resume"]),
                ("settings", ["--json", "settings"]),
                (f"switch:{wf_id}", ["--json", "switch", wf_id]),
                (f"start:{wf_id}", ["--json", "start", "--workflow", wf_id]),
                (f"toggle:{wf_id}", ["--json", "toggle", "--workflow", wf_id]),
            ]
            for action_arg, expected_argv in cases:
                with self.subTest(action=action_arg):
                    if log_file.exists():
                        log_file.unlink()
                    res = self._run_action(env, action_arg)
                    self.assertEqual(res.returncode, 0, res.stderr)
                    self.assertTrue(res.stdout.strip())
                    recorded = json.loads(log_file.read_text(encoding="utf-8").strip())
                    self.assertEqual(recorded["argv"], expected_argv)

            # Error path writes empty stdout and non-zero exit code.
            state_file.write_text(
                json.dumps(
                    {
                        "workflows": DEFAULT_WORKFLOWS,
                        "status": DEFAULT_STATUS,
                        "fail_error": {
                            "code": "disabled",
                            "message": "Turned off.",
                            "exit_code": 3,
                        },
                    }
                ),
                encoding="utf-8",
            )
            err_res = self._run_action(env, "toggle")
            self.assertEqual(err_res.returncode, 3)
            self.assertEqual(err_res.stdout, "")
            self.assertIn("General → Automation", err_res.stderr)

            bad_res = self._run_action(env, "not-an-action")
            self.assertEqual(bad_res.returncode, 2)
            self.assertEqual(bad_res.stdout, "")

    def test_run_action_transform_pipes_text_over_stdin_never_argv(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stub, state_file, log_file = create_fake_syrup_stub(root)
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": DEFAULT_STATUS}),
                encoding="utf-8",
            )
            env = self._base_env(stub, state_file, log_file)

            tricky_input = "-n $(echo should-not-run); 'single' \"double\" `tick`\nline two"
            wf_id = DEFAULT_WORKFLOWS[1]["id"]

            # 1) Plain `transform` reading stdin.
            res1 = self._run_action(env, "transform", stdin_text=tricky_input)
            self.assertEqual(res1.returncode, 0, res1.stderr)
            self.assertEqual(res1.stdout, tricky_input.upper())
            call1 = json.loads(log_file.read_text(encoding="utf-8").splitlines()[-1])
            self.assertEqual(call1["argv"], ["--json", "transform", "-"])
            self.assertEqual(call1["stdin"], tricky_input)

            # 2) `transform:<id>` reading stdin.
            res2 = self._run_action(env, f"transform:{wf_id}", stdin_text=tricky_input)
            self.assertEqual(res2.returncode, 0, res2.stderr)
            self.assertEqual(res2.stdout, f"[{wf_id}] {tricky_input.upper()}")
            call2 = json.loads(log_file.read_text(encoding="utf-8").splitlines()[-1])
            self.assertEqual(call2["argv"], ["--json", "transform", "--workflow", wf_id, "-"])
            self.assertEqual(call2["stdin"], tricky_input)

            # 2b) `transform --workflow <id>` reading stdin.
            res2b = self._run_action(env, "transform", "--workflow", wf_id, stdin_text=tricky_input)
            self.assertEqual(res2b.returncode, 0, res2b.stderr)
            self.assertEqual(res2b.stdout, f"[{wf_id}] {tricky_input.upper()}")
            call2b = json.loads(log_file.read_text(encoding="utf-8").splitlines()[-1])
            self.assertEqual(call2b["argv"], ["--json", "transform", "--workflow", wf_id, "-"])
            self.assertEqual(call2b["stdin"], tricky_input)

            # 3) `transform-arg` (Alfred Universal Action / keyword) still pipes via stdin!
            env_with_wf = dict(env, SYRUP_TRANSFORM_WORKFLOW=wf_id)
            res3 = self._run_action(env_with_wf, "transform-arg", tricky_input)
            self.assertEqual(res3.returncode, 0, res3.stderr)
            self.assertEqual(res3.stdout, f"[{wf_id}] {tricky_input.upper()}")
            call3 = json.loads(log_file.read_text(encoding="utf-8").splitlines()[-1])
            self.assertEqual(call3["argv"], ["--json", "transform", "--workflow", wf_id, "-"])
            self.assertEqual(call3["stdin"], tricky_input)
            self.assertNotIn(tricky_input, " ".join(call3["argv"]))

            # 4) Transform failure must produce empty stdout (never clobber clipboard!).
            state_file.write_text(
                json.dumps(
                    {
                        "workflows": DEFAULT_WORKFLOWS,
                        "status": DEFAULT_STATUS,
                        "fail_error": {
                            "code": "no_text_transformation",
                            "message": "Transcribe workflows do not transform text.",
                            "exit_code": 1,
                        },
                    }
                ),
                encoding="utf-8",
            )
            fail_res = self._run_action(env, "transform", stdin_text="hello")
            self.assertEqual(fail_res.returncode, 1)
            self.assertEqual(fail_res.stdout, "")
            self.assertIn("Transcribe workflows do not transform text.", fail_res.stderr)

    def test_syrup_cli_wrapper_resolution_home_expansion_and_spaces(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            spaced_dir = root / "my bin dir"
            spaced_dir.mkdir()
            stub, state_file, log_file = create_fake_syrup_stub(spaced_dir)
            state_file.write_text(
                json.dumps({"workflows": DEFAULT_WORKFLOWS, "status": DEFAULT_STATUS}),
                encoding="utf-8",
            )

            # 1) SYRUP_CLI with leading ~/ and spaces in path.
            env = self._base_env(None, state_file, log_file)
            env["HOME"] = str(root)
            env["SYRUP_CLI"] = "~/my bin dir/syrup"
            which_res = subprocess.run(
                [str(ALFRED_DIR / "scripts" / "syrup-cli.sh"), "--which"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(which_res.returncode, 0, which_res.stderr)
            self.assertEqual(Path(which_res.stdout.strip()).resolve(), stub.resolve())

            # 2) Direct pass-through execution via syrup-cli.sh.
            exec_res = subprocess.run(
                [str(ALFRED_DIR / "scripts" / "syrup-cli.sh"), "--json", "status"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(exec_res.returncode, 0, exec_res.stderr)
            self.assertTrue(json.loads(exec_res.stdout)["ok"])

            # 3) Fallback to ~/.local/bin/syrup when SYRUP_CLI is unset and syrup is not on PATH.
            local_bin = root / ".local" / "bin"
            local_bin.mkdir(parents=True)
            local_stub = local_bin / "syrup"
            local_stub.symlink_to(stub)
            fallback_env = self._base_env(None, state_file, log_file)
            fallback_env["HOME"] = str(root)
            fallback_res = subprocess.run(
                [str(ALFRED_DIR / "scripts" / "syrup-cli.sh"), "--which"],
                capture_output=True,
                text=True,
                env=fallback_env,
                check=False,
            )
            self.assertEqual(fallback_res.returncode, 0, fallback_res.stderr)
            self.assertEqual(fallback_res.stdout.strip(), str(local_stub))

    def test_build_workflow_creates_clean_executable_archive_in_temp_dir(self):
        with tempfile.TemporaryDirectory() as tmp:
            output_zip = Path(tmp) / "Syrup.alfredworkflow"
            res = subprocess.run(
                [str(ALFRED_DIR / "build-workflow.sh"), str(output_zip)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertTrue(output_zip.is_file())
            self.assertFalse((ALFRED_DIR / "Syrup.alfredworkflow").exists())

            with zipfile.ZipFile(output_zip, "r") as archive:
                self.assertIsNone(archive.testzip())
                names = set(archive.namelist())
                expected = {
                    "info.plist",
                    "icon.png",
                    "scripts/syrup-cli.sh",
                    "scripts/workflows-filter.py",
                    "scripts/run-action.sh",
                }
                self.assertEqual(names, expected)

                # Bundled info.plist must parse cleanly.
                bundled_plist = plistlib.loads(archive.read("info.plist"))
                self.assertEqual(bundled_plist["bundleid"], "org.syrup.SyrupApp.alfred")

                # Every script must carry executable permissions inside the zip.
                for script_name in (
                    "scripts/syrup-cli.sh",
                    "scripts/workflows-filter.py",
                    "scripts/run-action.sh",
                ):
                    info = archive.getinfo(script_name)
                    unix_mode = info.external_attr >> 16
                    self.assertTrue(
                        unix_mode & stat.S_IXUSR,
                        f"{script_name} is missing owner-execute permission in archive (mode {oct(unix_mode)})",
                    )


if __name__ == "__main__":
    unittest.main()
