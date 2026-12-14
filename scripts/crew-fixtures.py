#!/usr/bin/env python3
"""Records what the pinned Crew helper does, as golden fixtures for the native Crew port.

    scripts/crew-fixtures.py [--helper PATH] [--check]

Builds the helper with scripts/build-crew.sh unless --helper names one, then runs each
scenario offline: a disposable Git repository under /private/tmp/wooloo-tests and
scripts/crew-contract/fake_hc.py in place of herdr-core, so no agent starts. Replies, the
`hc` calls, the files written and the helper's diagnostics land in
woolooTests/Fixtures/Crew/<scenario>/, with paths, random ids and times replaced by
placeholders. --check compares a fresh run with the saved fixtures and fails on any
difference: the contract tests against the current helper.
"""

import argparse
import difflib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "woolooTests" / "Fixtures" / "Crew"
FAKE_HC = ROOT / "scripts" / "crew-contract" / "fake_hc.py"
SANDBOX = Path("/private/tmp/wooloo-tests")

BASE_MANIFEST = """\
version = 1
# Kept by every edit.
common_prompt = '''
The status board is {{STATUS}} (format in {{SCHEMA}}); only fx-lead writes it.
'''
start_message = "Confirm your role in one line and wait for instructions from fx-lead."

[workspace]
label = "fx"

[board]
tab = "fx-status"
writer = "fx-lead"

[claude]
effort = "high"

[[roles]]
name = "fx-lead"
prompt = '''You are {{NAME}}, the lead, in {{REPO}}.'''

[[roles]]
name = "fx-dev"
prompt = '''You are {{NAME}}, a developer.'''
extra = true

[roles.claude]
model = "sonnet"
fallback_model = "haiku"

[roles.codex]
model = "kept-for-later"
"""

WORKTREE_MANIFEST = """\
version = 1

[workspace]
label = "wt"

[board]
tab = "wt-status"
writer = "wt-lead"

[worktrees]
dir = ".worktrees"
base = "origin/main"

[[roles]]
name = "wt-lead"
prompt = "Lead {{NAME}}."

[[roles]]
name = "wt-dev"
prompt = "Dev {{NAME}} in its worktree."
worktree = true
"""

# (name, manifest) pairs the helper rejects, or opens read only; the diagnostics are the fixture.
REJECTED = {
    "unknown-key": BASE_MANIFEST.replace("[claude]\n", "[claude]\ncolour = \"blue\"\n"),
    "missing-writer": BASE_MANIFEST.replace('writer = "fx-lead"', 'writer = "fx-nobody"'),
    "bad-name": BASE_MANIFEST.replace('name = "fx-dev"', 'name = "FX Dev"'),
    "duplicate-role": BASE_MANIFEST.replace('name = "fx-dev"', 'name = "fx-lead"'),
    "bad-effort": BASE_MANIFEST.replace('effort = "high"', 'effort = "extreme"'),
    "unknown-placeholder": BASE_MANIFEST.replace("{{REPO}}", "{{REPOSITORY}}"),
    "long-start-message": BASE_MANIFEST.replace("Confirm your role", "x" * 210),
    "board-tab-is-role": BASE_MANIFEST.replace('tab = "fx-status"', 'tab = "fx-dev"'),
    "worktrees-without-base": WORKTREE_MANIFEST.replace('base = "origin/main"\n', ""),
    "not-toml": "version = 1\n[[roles]\nname = \"x\"\n",
    "read-only-codex-role": BASE_MANIFEST.replace("extra = true\n", "extra = true\nkind = \"codex\"\n"),
    # TOML errors, with the reader's message and position.
    "duplicate-key": BASE_MANIFEST.replace('label = "fx"\n', 'label = "fx"\nlabel = "fy"\n'),
    "duplicate-table": BASE_MANIFEST + "\n[workspace]\nlabel = \"again\"\n",
    "unclosed-string": BASE_MANIFEST.replace('label = "fx"', 'label = "fx'),
    "bad-escape": BASE_MANIFEST.replace("Confirm your role", "Confirm\\q your role"),
    "bare-value": BASE_MANIFEST.replace('label = "fx"', "label = fx"),
    "missing-value": BASE_MANIFEST.replace('label = "fx"', "label ="),
    "unclosed-inline-table": BASE_MANIFEST.replace('[claude]\neffort = "high"', 'claude = { effort = "high"'),
    "table-redefines-dotted": BASE_MANIFEST.replace("[claude]\n", "claude.model = \"opus\"\n[claude]\n"),
    "array-of-tables-conflict": "roles = []\n" + BASE_MANIFEST,
    # Values of the wrong type or shape.
    "version-string": BASE_MANIFEST.replace("version = 1", 'version = "1"'),
    "unsupported-version": BASE_MANIFEST.replace("version = 1", "version = 2"),
    "unknown-kind": BASE_MANIFEST.replace("extra = true\n", "extra = true\nkind = \"gemini\"\n"),
    "extra-not-boolean": BASE_MANIFEST.replace("extra = true", 'extra = "yes"'),
    "role-without-prompt": BASE_MANIFEST.replace("prompt = '''You are {{NAME}}, a developer.'''\n", ""),
    "roles-as-table": BASE_MANIFEST.split("[[roles]]")[0] + "[roles]\nname = \"fx-lead\"\n",
    # Validation.
    "unknown-keys-everywhere": BASE_MANIFEST.replace("version = 1", "version = 1\ntheme = \"dark\"")
    .replace("[roles.claude]\n", "[roles.claude]\ntemperature = 1\n") + "\n[memory]\nbackend = \"sqlite\"\n",
    "start-message-newline": BASE_MANIFEST.replace("Confirm your role in one line", "Confirm\\nyour role"),
    "start-message-dash": BASE_MANIFEST.replace("Confirm your role", "--confirm your role"),
    "wiki-placeholder-in-json": BASE_MANIFEST.replace("{{REPO}}", "{{MEMORY}}"),
    "extra-name-too-long": BASE_MANIFEST.replace("fx-dev", "fx-" + "d" * 27),
    "extra-instance-clash": BASE_MANIFEST + "\n[[roles]]\nname = \"fx-dev-2\"\nprompt = \"Second.\"\n",
    "worktree-without-table": BASE_MANIFEST.replace("extra = true\n", "extra = true\nworktree = true\n"),
    "board-file-outside": BASE_MANIFEST.replace('writer = "fx-lead"', 'writer = "fx-lead"\nfile = "../status.json"'),
    "bad-fallback-model": BASE_MANIFEST.replace('fallback_model = "haiku"', 'fallback_model = "haiku,"'),
    "codex-workers-without-tree": BASE_MANIFEST + "\n[[codex_workers]]\nname = \"dev\"\n",
    "several-problems": BASE_MANIFEST.replace("version = 1", "version = 3")
    .replace('writer = "fx-lead"', 'writer = "fx-boss"'),
    "read-only-wiki-memory": BASE_MANIFEST.replace("[workspace]", "[memory]\nmode = \"wiki\"\n\n[workspace]"),
    "read-only-codex-tree": "codex_tree = true\nkind = \"codex\"\n" + BASE_MANIFEST.split("[[roles]]")[0]
    + "[[roles]]\nname = \"fx-lead\"\nprompt = \"Coordinate.\"\n\n[[codex_workers]]\nname = \"dev\"\nmodel = \"gpt-5\"\n",
    # Nesting past toml's recursion limit is an error, not a stack overflow.
    "deep-array": BASE_MANIFEST.replace("version = 1\n", "version = 1\njunk = " + "[" * 5000 + "\n"),
    "deep-inline-table": BASE_MANIFEST.replace("version = 1\n", "version = 1\njunk = " + "{ a = " * 100 + "1" + " }" * 100 + "\n"),
    "deep-dotted-key": BASE_MANIFEST.replace("version = 1\n", "version = 1\n" + "a." * 100 + "b = 1\n"),
    # Bytes, not characters: a combining mark after "/" or "-" hides neither.
    "board-file-combining-parent": BASE_MANIFEST.replace('writer = "fx-lead"', 'writer = "fx-lead"\nfile = "../\\u0301x"'),
    "board-file-combining-root": BASE_MANIFEST.replace('writer = "fx-lead"', 'writer = "fx-lead"\nfile = "/\\u0301x"'),
    "model-combining-dash": BASE_MANIFEST.replace('model = "sonnet"', 'model = "-\\u0301-dangerously-skip-permissions"'),
    "start-message-combining-dash": BASE_MANIFEST.replace("Confirm your role", "-\\u0301Confirm your role"),
    # A kind written as a table names its variant with an empty table or array, nothing else.
    "kind-nonempty-table": BASE_MANIFEST.replace("version = 1\n", 'version = 1\nkind = { claude = { model = "x" } }\n'),
    "kind-nonempty-array": BASE_MANIFEST.replace("version = 1\n", "version = 1\nkind = { claude = [1] }\n"),
    "kind-scalar-variant": BASE_MANIFEST.replace("version = 1\n", "version = 1\nkind = { claude = 1 }\n"),
}

TOML_FORMS_MANIFEST = """\
﻿# Every TOML form a crew.toml can use, as herdr-crew reads it.
"version" = 0x1
kind = 'claude' # the project's default agent
common_prompt = \"\"\"
Line one \\
    continues. Tab:\\t, quote:\\", unicode: \\u00e9 \\U0001F600, escape: \\e, hex: \\x41.
Board in {{STATUS}}.\"\"\"
start_message = 'Confirm «your» role, then wait.'
workspace = { label = "forms" }
board.tab = "forms-status"
board.writer = "forms-lead"
board.file = "./.herdr/board.json"
claude = {
  model = "opus",   # TOML 1.1: newlines and a trailing comma
  effort = "max",
}

[codex]
additional_dirs = [
  "/tmp/shared", # comment
  'relative/dir',
]
search = "cached"

[agy]
sandbox = false

[[roles]]
name = 'forms-lead'
prompt = '''
You are {{NAME}} in {{REPO}}; peers: {{PEERS}}; run {{LAUNCHER}}.'''
start_message = ""

[[roles]]
"name" = "forms-dev"
prompt = "Dev {{NAME}}."
extra = true
claude.effort = "low"
"""

INLINE_ROLES_MANIFEST = """\
version = 1
workspace = { label = "inl" }
board = { tab = "inl-status", writer = "inl-a" }
roles = [
  { name = "inl-a", prompt = "A {{NAME}}." },
  { name = "inl-b", prompt = "B {{NAME}}.", claude = { model = "haiku" } },
]
"""

# (name, manifest) pairs the helper accepts: every TOML form a crew.toml can use, and every option.
ACCEPTED = {
    "base": BASE_MANIFEST,
    "worktrees": WORKTREE_MANIFEST,
    "toml-forms": TOML_FORMS_MANIFEST,
    "inline-roles": INLINE_ROLES_MANIFEST,
    "claude-options": BASE_MANIFEST.replace(
        '[claude]\neffort = "high"', '[claude]\nmodel = "opus"\neffort = "xhigh"\nfallback_model = "sonnet, haiku"')
    + '\n[[roles]]\nname = "fx-reviewer"\nprompt = "Review."\nstart_message = "Hola, ¿listo?"\n\n'
    + '[roles.claude]\neffort = "max"\n',
    "pi-and-agy-roles": BASE_MANIFEST.replace("extra = true\n", "extra = true\nkind = \"pi\"\n")
    .replace("[roles.codex]", "[roles.pi]\nprovider = \"anthropic\"\nmodel = \"sonnet\"\nthinking = \"high\"\n\n[roles.codex]")
    + '\n[[roles]]\nname = "fx-agy"\nprompt = "Agy."\nkind = "agy"\n\n[roles.agy]\nmodel = "gemini-3"\neffort = "low"\nmode = "auto"\n',
    "agy-tree": "experimental_agy_tree = true\nkind = \"agy\"\n" + BASE_MANIFEST.split("[[roles]]")[0]
    + "[[roles]]\nname = \"fx-lead\"\nprompt = \"Coordinate.\"\n",
    "wiki-memory": BASE_MANIFEST.replace("[workspace]", "[memory]\nmode = \"wiki\"\n\n[workspace]")
    .replace("{{REPO}}", "{{REPO}}, memory {{MEMORY}} ({{MEMORY_SCHEMA}})"),
    "kind-empty-table": BASE_MANIFEST.replace("version = 1\n", "version = 1\nkind = { claude = {} }\n"),
    "kind-empty-array": BASE_MANIFEST.replace("version = 1\n", "version = 1\nkind = { claude = [] }\n"),
}

VALID_BOARD = {
    "$schema": "status.schema.json",
    "version": 1,
    "updatedAt": "2026-12-14T10:00:00Z",
    "updatedBy": "fx-lead",
    "sessions": [
        {"role": "fx-dev", "state": "working", "now": "Implement the parser", "next": ["Tests"],
         "updatedAt": "2026-12-14T10:00:00Z"},
    ],
    "owner": {"urgent": ["Choose the base branch"], "beforeMain": [], "optional": []},
    "recent": [{"at": "2026-12-14T09:00:00Z", "text": "fx-dev started"}],
}


class Scenario:
    """One disposable repository, fake core state and helper invocation log."""

    def __init__(self, helper: Path, name: str, out: Path):
        self.helper, self.name, self.out = helper, name, out / name
        self.work = Path(tempfile.mkdtemp(prefix=f"crew-{name}-", dir=SANDBOX))
        self.repo = self.work / "repo"
        self.state = self.work / "core"
        self.state.mkdir()
        (self.state / "hc-online").touch()
        self.home = self.work / "home"
        (self.home / "state" / "herdr-core").mkdir(parents=True)
        self.counter = 0
        self.out.mkdir(parents=True)

    def git(self, *args, cwd=None):
        subprocess.run(["git", *args], cwd=cwd or self.repo, check=True, capture_output=True,
                       env=self.env(git=True))

    def env(self, git=False, **extra):
        env = {
            "HOME": str(self.home),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "SHELL": "/bin/zsh",
            "LANG": "C",
            "TZ": "UTC",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_AUTHOR_NAME": "Crew Fixture",
            "GIT_AUTHOR_EMAIL": "crew@example.invalid",
            "GIT_COMMITTER_NAME": "Crew Fixture",
            "GIT_COMMITTER_EMAIL": "crew@example.invalid",
        }
        if not git:
            env.update({
                "CREW_TEST_STATE": str(self.state),
                "CREW_HC_BIN": str(FAKE_HC),
                "HC_SESSION": "crew-fixtures",
                "CREW_HERDR_APP_BIN": "/usr/bin/false",
                "XDG_STATE_HOME": str(self.home / "state"),
            })
        env.update({k: v for k, v in extra.items() if v is not None})
        return env

    def init_repo(self, manifest: str, remote=False):
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        (self.repo / "README.md").write_text("fixture\n")
        self.git("add", "README.md")
        self.git("commit", "-q", "-m", "init")
        if remote:
            bare = self.work / "origin.git"
            subprocess.run(["git", "init", "-q", "--bare", str(bare)], check=True, env=self.env(git=True))
            self.git("remote", "add", "origin", str(bare))
            self.git("push", "-q", "origin", "main")
            self.git("fetch", "-q", "origin")
        if manifest is not None:
            (self.repo / ".herdr").mkdir()
            (self.repo / ".herdr" / "crew.toml").write_text(manifest)

    def request(self, operation, **fields):
        body = {"version": 1, "operation": operation, "root": str(self.repo), "space": "space-1",
                "terminals": []}
        body.update(fields)
        return body

    def terminals(self):
        """The live terminals as the app passes them to a preview: the fake core's records."""
        try:
            state = json.loads((self.state / "hc.json").read_text())
        except FileNotFoundError:
            return []
        return [t for t in state["terminals"] if t["state"] == "live"]

    def call(self, label, args, stdin="", env=None, cwd=None):
        self.counter += 1
        proc = subprocess.run([str(self.helper), *args], input=stdin, text=True, capture_output=True,
                              cwd=cwd or self.repo, env=env or self.env(), timeout=120)
        record = {"args": args, "exit": proc.returncode, "stderr": proc.stderr}
        try:
            record["stdout"] = json.loads(proc.stdout)
        except json.JSONDecodeError:
            record["stdout"] = proc.stdout
        if stdin:
            try:
                record["stdin"] = json.loads(stdin)
            except json.JSONDecodeError:
                record["stdin"] = stdin
        self.write(f"{self.counter:02d}-{label}.json", record)
        return record

    def v1(self, label, operation, env=None, **fields):
        request = self.request(operation, **fields)
        return self.call(label, ["wooloo-v1"], json.dumps(request), env=env)

    def write(self, name, value):
        path = self.out / name
        if isinstance(value, (dict, list)):
            path.write_text(json.dumps(value, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
        else:
            path.write_text(value)

    def snapshot_files(self, label):
        """The files the helper wrote, under files-<label>/, relative to the repository."""
        target = self.out / f"files-{label}"
        for path in sorted(self.repo.rglob("*")):
            rel = path.relative_to(self.repo)
            if not path.is_file() or rel.parts[0] == ".git" and rel.name not in (
                    "herdr-crew-sessions.json", "herdr-crew-send.json"):
                continue
            if rel.parts[0] == ".git" and rel.parts[1:2] == ("worktrees",):
                continue
            dest = target / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(path.read_bytes())

    def calls(self, label):
        log = self.state / "hc-calls.jsonl"
        if log.exists():
            self.write(f"hc-calls-{label}.jsonl", log.read_text())
            log.unlink()

    def close(self):
        normalize(self.out, {str(self.repo.resolve()): "{ROOT}", str(self.repo): "{ROOT}",
                             str(self.work.resolve()): "{WORK}", str(self.work): "{WORK}",
                             str(self.helper): "{HELPER}", str(FAKE_HC): "{HC}"})
        shutil.rmtree(self.work, ignore_errors=True)


def normalize(directory: Path, paths: dict):
    """Replaces machine paths, random ids and times so that runs compare equal."""
    files = sorted(p for p in directory.rglob("*") if p.is_file())
    texts = {p: p.read_text() for p in files}
    ids = {}

    def stable(kind):
        def sub(match):
            value = match.group(0)
            if value not in ids:
                ids[value] = f"{{{kind}{sum(1 for k in ids.values() if k.startswith('{' + kind)) + 1}}}"
            return ids[value]
        return sub

    patterns = [
        ("UUID", re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b")),
        ("CREW", re.compile(r"\bcrew-[0-9a-f]{16}\b")),
        ("HEX", re.compile(r"\b[0-9a-f]{16}\b")),
        ("TAB", re.compile(r"(?<=-)[0-9a-f]{8}\b")),
        ("MESSAGE", re.compile(r'(?:(?<="messageId": ")|(?<=crew message )|(?<=\[end ))[0-9a-f]{8}\b')),
    ]
    time = re.compile(r"\b20\d\d-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)")
    epoch = re.compile(r'("(?:at|sent|time|ms|until)"\s*:\s*)1\d{9,12}\b')
    for path in files:
        text = texts[path]
        for old in sorted(paths, key=len, reverse=True):
            text = text.replace(old, paths[old])
        for kind, pattern in patterns:
            text = pattern.sub(stable(kind), text)
        text = time.sub("{TIME}", text)
        text = epoch.sub(r"\1{EPOCH}", text)
        path.write_text(text)


def scenario_inspect(helper, out):
    s = Scenario(helper, "inspect", out)
    s.init_repo(BASE_MANIFEST)
    s.v1("inspect", "inspect")
    s.v1("board-missing", "board")
    (s.repo / ".herdr" / "status.json").write_text(json.dumps(VALID_BOARD, indent=2))
    s.v1("board-valid", "board")
    invalid = dict(VALID_BOARD, sessions=[{"role": "fx-nobody", "state": "lost"}])
    (s.repo / ".herdr" / "status.json").write_text(json.dumps(invalid))
    s.v1("board-invalid", "board")
    (s.repo / ".herdr" / "status.json").write_text("{not json")
    s.v1("board-unparsable", "board")
    s.close()


def scenario_new(helper, out):
    s = Scenario(helper, "new", out)
    s.init_repo(None)
    s.v1("inspect", "inspect")
    s.close()


def scenario_rejected(helper, out):
    s = Scenario(helper, "rejected", out)
    s.init_repo(None)
    (s.repo / ".herdr").mkdir()
    for name, manifest in REJECTED.items():
        (s.repo / ".herdr" / "crew.toml").write_text(manifest)
        s.write(f"{name}.toml", manifest)
        s.v1(name, "inspect")
    s.close()


def scenario_manifests(helper, out):
    s = Scenario(helper, "manifests", out)
    s.init_repo(None)
    (s.repo / ".herdr").mkdir()
    for name, manifest in ACCEPTED.items():
        (s.repo / ".herdr" / "crew.toml").write_text(manifest)
        s.write(f"{name}.toml", manifest)
        if s.v1(name, "inspect")["exit"] != 0:
            raise SystemExit(f"the helper rejects the accepted manifest {name}")
    s.close()


def scenario_start(helper, out):
    """Plan, start, repeat, lose one agent and recover it, then message between roles."""
    s = Scenario(helper, "start", out)
    s.init_repo(BASE_MANIFEST)
    env = s.env()
    plan = s.v1("plan", "plan")
    s.v1("start", "start", env=env, preview=plan["stdout"].get("preview"))
    s.calls("start")
    s.snapshot_files("start")
    live = s.terminals()
    s.write("terminals-after-start.json", live)
    again = s.v1("plan-again", "plan", terminals=live)
    s.v1("start-again", "start", env=env, preview=again["stdout"].get("preview"))
    s.calls("start-again")
    # The developer's Claude exits: its shell comes back to the front.
    state = json.loads((s.state / "hc.json").read_text())
    dev = next(t for t in state["terminals"] if t["labels"].get("crew.tab") == "fx-dev")
    dev["foreground"] = {"pid": dev["pid"], "argv": dev["argv"], "name": "zsh"}
    dev["status"] = None
    (s.state / "hc.json").write_text(json.dumps(state, indent=1))
    lost = s.v1("plan-lost", "plan", terminals=s.terminals())
    s.v1("start-recover", "start", env=env, preview=lost["stdout"].get("preview"))
    s.calls("start-recover")
    s.write("terminals-after-recover.json", s.terminals())
    # Messaging, from the lead's terminal.
    state = json.loads((s.state / "hc.json").read_text())
    lead = next(t for t in state["terminals"] if t["labels"].get("crew.tab") == "fx-lead")
    sender = s.env(HC_TERMINAL_ID=lead["address"], WOOLOO_CREW_INSTANCE=lead["labels"]["crew.core"])
    peer = s.call("peer", ["--root", str(s.repo), "wooloo-peer", "fx-dev"], env=sender)
    token = peer["stdout"].get("recipient", {}).get("token", "") if isinstance(peer["stdout"], dict) else ""
    s.call("send", ["--root", str(s.repo), "wooloo-send", "fx-dev", token],
           stdin="Please review the parser in src/parser.swift.\n", env=sender)
    s.call("send-repeat", ["--root", str(s.repo), "wooloo-send", "fx-dev", token],
           stdin="Please review the parser in src/parser.swift.\n", env=sender)
    s.call("peer-unknown", ["--root", str(s.repo), "wooloo-peer", "fx-nobody"], env=sender)
    s.call("peer-unbound", ["--root", str(s.repo), "wooloo-peer", "fx-dev"],
           env=s.env(HC_TERMINAL_ID=lead["address"]))
    s.calls("messaging")
    s.snapshot_files("end")
    s.close()


def scenario_worktree(helper, out):
    s = Scenario(helper, "worktree", out)
    s.init_repo(WORKTREE_MANIFEST, remote=True)
    plan = s.v1("plan", "plan")
    s.v1("start", "start", preview=plan["stdout"].get("preview"))
    s.calls("start")
    s.write("terminals-after-start.json", s.terminals())
    worktree = s.repo / ".worktrees" / "wt-dev"
    s.write("worktree.txt", "exists\n" if (worktree / "README.md").exists() else "missing\n")
    s.v1("inspect-from-worktree", "inspect", root=str(worktree))
    s.close()


def scenario_save(helper, out):
    s = Scenario(helper, "save", out)
    s.init_repo(BASE_MANIFEST)
    inspect = s.v1("inspect", "inspect")
    revision = inspect["stdout"]["revision"]
    draft = {"writer": "fx-lead", "roles": [
        {"original": "fx-dev", "name": "fx-builder", "prompt": "You build {{NAME}}."},
        {"original": "fx-lead", "name": "fx-lead", "prompt": "You are {{NAME}}, the lead."},
        {"name": "fx-reviewer", "prompt": "Review what fx-builder delivers."},
    ]}
    s.v1("save", "save", revision=revision, draft=draft)
    s.write("crew-after-save.toml", (s.repo / ".herdr" / "crew.toml").read_text())
    s.v1("save-stale", "save", revision=revision, draft=draft)
    fresh = Scenario(helper, "save-new", out)
    fresh.init_repo(None)
    fresh.v1("save", "save", revision=None, draft={"writer": "lead", "roles": [
        {"name": "lead", "prompt": "Coordinate the crew."}]})
    fresh.write("crew-after-save.toml", (fresh.repo / ".herdr" / "crew.toml").read_text())
    fresh.close()
    s.close()


def scenario_skill(helper, out):
    s = Scenario(helper, "skill", out)
    s.init_repo(BASE_MANIFEST)
    skill = s.v1("skill", "skill")
    s.v1("install", "installskill", revision=skill["stdout"].get("skill", {}).get("revision"))
    s.snapshot_files("installed")
    s.close()


EDIT_MANIFEST = """\
# Crew of the edit scenarios.
version = 1 # the only supported one

[workspace]
label = "edit" # shown in the app

# The board and who writes it.
[board]
tab = "edit-status"
writer = "ed-lead" # one writer

# Leads.
[[roles]]
name = "ed-lead" # trailing
# Between a name and its prompt.
prompt = '''
Lead {{NAME}}.
'''

# Developers.
[[roles]]
name = "ed-dev"
prompt = "Dev {{NAME}}."
extra = true
# Its own model.

[roles.claude]
model = "sonnet" # cheap

# Reviews.
[[roles]]
name = "ed-review"
prompt = "Review."
worktree = false
"""

# Prompts whose best TOML form differs: quotes, backslashes, newlines and control characters.
EDIT_PROMPTS = [
    'say "hi"', "it's", "both \"a\" and 'b'", "back\\slash", "two\nlines", "quotes \"\"\" and\nlines",
    "single ''' and\nlines \\", "tab\there", "bell\x07 and delete\x7f", "carriage\r\nreturn",
    "ends with quote\"", "ends with quotes\"\"\nx\"\"", "  ¿Listo? 🚀  ", "both \"\"\" and '''", "",
]


def scenario_edit(helper, out):
    """Saves over manifests with comments, which the native editor must write byte for byte."""
    s = Scenario(helper, "edit", out)
    s.init_repo(EDIT_MANIFEST)
    manifest = s.repo / ".herdr" / "crew.toml"
    lead = {"original": "ed-lead", "name": "ed-lead", "prompt": "Lead {{NAME}}.\n"}
    dev = {"original": "ed-dev", "name": "ed-dev", "prompt": "Dev {{NAME}}."}
    review = {"original": "ed-review", "name": "ed-review", "prompt": "Review."}
    strings = {"writer": "r0", "roles": [{"name": f"r{i}", "prompt": text} for i, text in enumerate(EDIT_PROMPTS)]}
    cases = {
        "values": {"writer": "ed-build", "roles": [lead, dict(dev, name="ed-build", prompt="Build {{NAME}}."), review]},
        "reorder": {"writer": "ed-lead", "roles": [review, lead, dev]},
        "remove": {"writer": "ed-lead", "roles": [lead, review, {"name": "ed-qa", "prompt": "Test."}]},
        "strings": strings,
    }
    s.write("before.toml", EDIT_MANIFEST)
    for name, draft in cases.items():
        manifest.write_text(EDIT_MANIFEST)
        revision = s.v1(f"inspect-{name}", "inspect")["stdout"]["revision"]
        if s.v1(name, "save", revision=revision, draft=draft)["exit"] != 0:
            raise SystemExit(f"the helper refuses the edit {name}")
        s.write(f"after-{name}.toml", manifest.read_bytes().decode())
    s.close()


def scenario_edit_live(helper, out):
    """Saves refused, or allowed, while roles have live terminals here or in another session."""
    s = Scenario(helper, "edit-live", out)
    s.init_repo(BASE_MANIFEST)
    env = s.env()
    plan = s.v1("plan", "plan")
    s.v1("start", "start", env=env, preview=plan["stdout"].get("preview"))
    revision = s.v1("inspect", "inspect")["stdout"]["revision"]
    lead = {"original": "fx-lead", "name": "fx-lead", "prompt": "You are {{NAME}}, the lead, in {{REPO}}."}
    dev = {"original": "fx-dev", "name": "fx-dev", "prompt": "You are {{NAME}}, a developer."}

    def save(label, *roles, writer="fx-lead"):
        return s.v1(label, "save", revision=revision, draft={"writer": writer, "roles": list(roles)})

    save("remove-live", lead)
    save("prompt-live", lead, dict(dev, prompt="Changed."))
    save("writer-live", lead, dev, writer="fx-dev")
    save("add-live", lead, dev, {"name": "fx-qa", "prompt": "Test."})
    # Only the order changes, which no running role was told about.
    revision = save("reorder-live", dev, lead)["stdout"]["revision"]
    # The terminals move to another session, kept by its stopped core.
    state = json.loads((s.state / "hc.json").read_text())
    kept = {t["address"]: t for t in state["terminals"] if t["labels"].get("crew.tab") == "fx-dev"}
    kept = {key: dict(t, labels=dict(t["labels"], **{"crew.tab": "fx-dev-2"})) for key, t in kept.items()}
    for t in state["terminals"]:
        t["state"] = "exited"
    (s.state / "hc.json").write_text(json.dumps(state, indent=1))
    other = s.home / "state" / "herdr-core" / "other"
    other.mkdir()
    (other / "terminals.json").write_text(json.dumps({"terminals": kept}))
    save("remove-elsewhere", lead)
    (other / "terminals.json").write_text("{}")
    save("unrecognized-records", lead)
    (other / "terminals.json").unlink()
    board = s.repo / ".herdr" / "status.json"
    board.write_text(json.dumps(VALID_BOARD, indent=2))
    save("remove-on-board", lead)
    board.unlink()
    save("remove-stopped", lead)
    s.close()


SCENARIOS = [scenario_inspect, scenario_new, scenario_rejected, scenario_manifests, scenario_start, scenario_worktree,
             scenario_save, scenario_skill]
SCENARIOS += [scenario_edit]
SCENARIOS += [scenario_edit_live]


def build_helper() -> Path:
    out = Path(tempfile.mkdtemp(prefix="crew-helper-"))
    subprocess.run([str(ROOT / "scripts" / "build-crew.sh"), str(out)], check=True,
                   env=dict(os.environ, ARCHS=""))
    return out / "herdr-crew"


def generate(helper: Path, out: Path):
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    SANDBOX.mkdir(parents=True, exist_ok=True)
    for scenario in SCENARIOS:
        scenario(helper, out)
    (out / "README.md").write_text(
        "Golden fixtures of the pinned Crew helper, written by scripts/crew-fixtures.py.\n"
        "Do not edit by hand: run the script again. Placeholders: {ROOT} repository, {WORK}\n"
        "scenario directory, {HELPER} helper, {HC} fake hc, {UUIDn}/{CREWn}/{HEXn}/{TABn} random\n"
        "ids in order of appearance, {TIME} and {EPOCH} times.\n")


def compare(expected: Path, actual: Path) -> int:
    differences = 0
    names = sorted({p.relative_to(expected) for p in expected.rglob("*") if p.is_file()}
                   | {p.relative_to(actual) for p in actual.rglob("*") if p.is_file()})
    for name in names:
        a, b = expected / name, actual / name
        if not a.exists() or not b.exists():
            print(f"{name}: only in {'fresh run' if b.exists() else 'saved fixtures'}")
            differences += 1
        elif a.read_bytes() != b.read_bytes():
            differences += 1
            sys.stdout.writelines(difflib.unified_diff(
                a.read_text().splitlines(True), b.read_text().splitlines(True), str(a), str(b)))
    return differences


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--helper", type=Path, help="a built herdr-crew helper (default: build one)")
    parser.add_argument("--check", action="store_true", help="compare with the saved fixtures")
    args = parser.parse_args()
    helper = (args.helper or build_helper()).resolve()
    if args.check:
        fresh = Path(tempfile.mkdtemp(prefix="crew-fixtures-")) / "Crew"
        generate(helper, fresh)
        differences = compare(FIXTURES, fresh)
        shutil.rmtree(fresh.parent)
        print("Crew fixtures match the helper." if not differences else f"{differences} file(s) differ.")
        sys.exit(1 if differences else 0)
    generate(helper, FIXTURES)
    print(f"Wrote {FIXTURES.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
