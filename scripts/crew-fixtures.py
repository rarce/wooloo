#!/usr/bin/env python3
"""Records what the pinned Crew helper does, as golden fixtures for the native Crew port.

    scripts/crew-fixtures.py --helper PATH [--check]

wooloo no longer bundles the helper (#339), so the fixtures are a frozen record. To record them
again, build the pinned helper with scripts/build-crew.sh as it was before its removal
(`git show 0bae6e1:scripts/build-crew.sh`, with the Vendor/herdr-crew of that commit) and pass
it with --helper. The script runs each scenario offline: a disposable Git repository under /private/tmp/wooloo-tests and
scripts/crew-contract/fake_hc.py in place of herdr-core, so no agent starts. Replies, the
`hc` calls, the files written and the helper's diagnostics land in
woolooTests/Fixtures/Crew/<scenario>/ (the `init-*` runs in woolooTests/Fixtures/CrewInit/), with paths, random ids and times replaced by
placeholders. --check compares a fresh run with the saved fixtures and fails on any
difference: the contract tests against the current helper.
"""

import argparse
import base64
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
# What `init --yes` wrote lives beside the protocol fixtures, not among them: CrewContractTests lists
# the scenario directories of Crew/ and decodes their protocol replies.
INIT_FIXTURES = FIXTURES.parent / "CrewInit"
FAKE_HC = ROOT / "scripts" / "crew-contract" / "fake_hc.py"
SANDBOX = Path(os.environ.get("WOOLOO_FIXTURES_SANDBOX", "/private/tmp/wooloo-tests"))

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
            # Nothing under .git/ is kept: Git cannot store it, so a fixture there would be written by
            # every run and missing from every checkout, and --check would always report it.
            if not path.is_file() or rel.parts[0] == ".git":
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



def board_cases():
    """(name, text) pairs for status.json: syntax errors, wrong types and values, dates."""
    base = json.loads(json.dumps(VALID_BOARD))
    base["sessions"].append({"role": "fx-lead", "state": "idle", "now": "idle", "next": [], "note": "ready"})
    base["sessions"].append({"role": "fx-dev-2", "state": "blocked", "now": "Waits", "next": ["a", "b"]})
    base["owner"]["beforeMain"] = ["Review", "Merge"]
    base["recent"].append({"at": "2026-12-14T08:00:00+02:00", "text": "older"})
    cases = [("valid", json.dumps(base, indent=2)), ("valid-compact", json.dumps(base, separators=(",", ":")))]
    seed = {"$schema": "status.schema.json", "version": 1, "updatedAt": "2026-12-14T10:00:00Z",
            "updatedBy": "fx-lead", "sessions": [], "owner": {"urgent": [], "beforeMain": [], "optional": []}}
    cases.append(("seed", json.dumps(seed)))
    text = json.dumps(base, indent=1)
    # Truncated at several places: the EOF errors and their positions.
    for cut in range(1, len(text), max(1, len(text) // 45)):
        cases.append((f"truncated-{cut}", text[:cut]))
    syntax = [
        "", " ", "\n\n", "{", "}", "[", "]", "[1,]", "[,1]", "{,}", "{\"a\":1,}", "{\"a\" 1}", "{\"a\":}", "{a:1}",
        "{1:2}", "{\"a\":1 \"b\":2}", "[1 2]", "{} {}", "{}x", "{} \n\t\r ", "tru", "nul", "fals", "nulL", "truee",
        "-", "-a", "01", "-01", "1.", "1.e1", ".5", "1e", "1e+", "1e-", "1E5", "1.5e3", "+1", "0x10",
        "123456789012345678901234567890", "1e400", "-1e400", "1e-400", "18446744073709551615", "18446744073709551616",
        "-9223372036854775808", "-9223372036854775809", "0.1", "1.0", "1e0", "100000000000000000000.5",
        "\"a", "\"\\x\"", "\"\\u12\"", "\"\\uZZZZ\"", "\"\\ud800\"", "\"\\udc00\"", "\"\\ud800\\u0041\"",
        "\"\\ud83d\\ude00\"", "\"a\tb\"", "\"a\nb\"", "\"\u0001\"", "\"\\", "\"\\u", "\"\\ud800\\",
        "{\"version\":1,\"version\":2}", "{\"$schema\":\"x\",\"$schema\":\"y\"}",
        "[" * 128 + "]" * 128, "[" * 129 + "]" * 129, "[" * 200, "{\"a\":" * 129 + "1" + "}" * 129,
        "\ufeff{}", "{\"a\":\"é\"}", "null", "true", "1", "\"x\"", "[]", "[{}]", "{}",
        "{\"version\": 1, \"updatedAt\": \"2026-12-14T10:00:00Z\", \"updatedBy\": \"fx-lead\", \"sessions\": [], \"owner\": {}}",
        "{\"version\": 1}", "{\"extra\": 1}", "{\"sessions\": 1, \"owner\": 1, \"updatedAt\": 1, \"updatedBy\": 1, \"version\": 1}",
    ]
    for index, item in enumerate(syntax):
        cases.append((f"syntax-{index:03d}", item))
    # Every field of every object gets each wrong value, and is removed in turn.
    wrong = [None, True, 0, -1, 1.5, 1e30, "", "x", [], [1], ["a"], [""], {}, {"a": 1}]
    paths = [("version",), ("updatedAt",), ("updatedBy",), ("sessions",), ("owner",), ("recent",), ("$schema",),
             ("sessions", 0), ("sessions", 0, "role"), ("sessions", 0, "state"), ("sessions", 0, "now"),
             ("sessions", 0, "next"), ("sessions", 0, "next", 0), ("sessions", 0, "note"),
             ("sessions", 0, "updatedAt"), ("sessions", 1, "note"), ("owner", "urgent"), ("owner", "urgent", 0),
             ("owner", "beforeMain"), ("owner", "optional"), ("recent", 0), ("recent", 0, "at"),
             ("recent", 0, "text")]
    def at(doc, path):
        for key in path[:-1]:
            doc = doc[key]
        return doc
    for path in paths:
        label = ".".join(str(p) for p in path)
        for index, value in enumerate(wrong):
            doc = json.loads(json.dumps(base))
            at(doc, path)[path[-1]] = value
            cases.append((f"set-{label}-{index}", json.dumps(doc)))
        doc = json.loads(json.dumps(base))
        container = at(doc, path)
        if isinstance(container, dict) and path[-1] in container:
            del container[path[-1]]
            cases.append((f"drop-{label}", json.dumps(doc)))
    for where in ((), ("sessions", 0), ("owner",), ("recent", 0)):
        doc = json.loads(json.dumps(base))
        node = doc
        for key in where:
            node = node[key]
        node["unknown"] = 1
        cases.append((f"unknown-{'.'.join(map(str, where)) or 'root'}", json.dumps(doc)))
    # Roles and states.
    for index, role in enumerate(["fx-nobody", "fx-lead", "fx-dev-1", "fx-dev-2", "fx-dev-02", "fx-dev-10",
                                  "fx-lead-2", "", "FX-DEV", "fx-dev-4294967296", "fx-dev-99999999999"]):
        doc = json.loads(json.dumps(base))
        doc["sessions"][0]["role"] = role
        cases.append((f"role-{index}", json.dumps(doc)))
    doc = json.loads(json.dumps(base))
    doc["sessions"].append(dict(doc["sessions"][0]))
    cases.append(("role-repeated", json.dumps(doc)))
    doc = json.loads(json.dumps(base))
    doc["sessions"][0]["now"] = ""
    doc["sessions"][0]["next"] = ["", "x", ""]
    doc["owner"]["urgent"] = ["", "x"]
    doc["recent"][0]["text"] = ""
    cases.append(("empties", json.dumps(doc)))
    for index, state in enumerate(["working", "waiting", "idle", "blocked", "lost", "Working", "", 1, None, ["idle"], {"idle": 1}, {"idle": None, "x": 1}]):
        doc = json.loads(json.dumps(base))
        doc["sessions"][0]["state"] = state
        cases.append((f"state-{index}", json.dumps(doc)))
    # Versions.
    for index, version in enumerate(["1", "1.0", "1e0", "10e-1", "2", "0", "-1", "1.5", "1e30", "1e-7", "123456789012345678901234567890",
                                     "\"1\"", "[1]", "{\"a\":[1,{\"b\":null}]}", "true", "null", "0.30000000000000004", "1e22", "1e21", "1.7976931348623157e308",
                                     "5e-324", "123456789.123456789", "-0", "-0.0", "100", "1e7", "12345678901234567890", "1e16", "1e15", "123456789012345680000"]):
        cases.append((f"version-{index:02d}", json.dumps(base).replace("\"version\": 1", f"\"version\": {version}", 1)))
    # Strings in messages: escapes and non-ASCII.
    for index, role in enumerate(["é", "\u2028", "a\"b", "a\\b", "a\u0007b", "a\u007fb", "\U0001F600", "a\nb", "tab\there"]):
        doc = json.loads(json.dumps(base))
        doc["sessions"][0]["role"] = role
        doc["version"] = role
        cases.append((f"text-{index}", json.dumps(doc, ensure_ascii=bool(index % 2))))
    # Dates.
    times = [
        "2026-12-14T10:00:00Z", "2026-12-14t10:00:00z", "2026-12-14 10:00:00Z", "2026-12-14T10:00:00-03:00",
        "2026-12-14T10:00:00+05:30", "2026-12-14T10:00:00+0530", "2026-12-14T10:00:00+05", "2026-12-14T10:00:00-00:00",
        "2026-12-14T10:00:00+25:59", "2026-12-14T10:00:00+26:00", "2026-12-14T10:00:00+05:30:15",
        "2026-12-14T10:00:00+05:30:15.5", "2026-12-14T10:00:00+05:30:15,5", "2026-12-14T10:00:00.1Z",
        "2026-12-14T10:00:00.123456789Z", "2026-12-14T10:00:00.1234567891Z", "2026-12-14T10:00:00,5Z",
        "2026-12-14T10:00:00.Z", "2026-12-14T10:00:00.000Z", "2026-12-14T10:00Z", "2026-12-14T10Z",
        "2026-12-14T10:00:60Z", "2026-12-14T10:00:61Z", "2026-12-14T24:00:00Z", "2026-12-14T23:59:59Z",
        "2026-12-14T10:60:00Z", "2026-12-14", "2026-12-14T10:00:00", "2026-12-14T", "20261214T100000Z",
        "20261214T1000Z", "20261214T10Z", "20261214T100000.5Z", "2026-1214T100000Z", "20261214T10:00:00Z",
        "2026-12-14T100000Z", "2026-12-14T10:0000Z", "2026-02-29T10:00:00Z", "2024-02-29T10:00:00Z",
        "2026-13-01T10:00:00Z", "2026-00-01T10:00:00Z", "2026-12-32T10:00:00Z", "2026-12-00T10:00:00Z",
        "2026-04-31T10:00:00Z", "0000-01-01T00:00:00Z", "0001-01-01T00:00:00Z", "9999-12-31T23:59:59Z",
        "9999-12-30T22:00:00Z", "9999-12-31T00:00:00Z", "9999-12-31T00:00:00-23:00", "9999-12-31T23:59:59-25:59",
        "-009999-01-01T00:00:00Z", "-009999-01-01T00:00:00+01:00", "+002026-12-14T10:00:00Z", "-000000-01-01T00:00:00Z",
        "+010000-01-01T00:00:00Z", "-010000-01-01T00:00:00Z", "+0020261214T10:00:00Z", "12026-12-14T10:00:00Z",
        "202-12-14T10:00:00Z", "2026-12-14T10:00:00Z[UTC]", "2026-12-14T10:00:00Z[America/New_York]",
        "2026-12-14T10:00:00+01:00[Europe/Paris]", "2026-12-14T10:00:00Z[!UTC]", "2026-12-14T10:00:00Z[+01:00]",
        "2026-12-14T10:00:00Z[+01:00:30]", "2026-12-14T10:00:00Z[u-ca=gregory]", "2026-12-14T10:00:00Z[!u-ca=gregory]",
        "2026-12-14T10:00:00Z[UTC][u-ca=gregory]", "2026-12-14T10:00:00Z[u-ca=gregory][UTC]", "2026-12-14T10:00:00Z[]",
        "2026-12-14T10:00:00Z[UTC", "2026-12-14T10:00:00Z[/]", "2026-12-14T10:00:00Z[a/b/c]", "2026-12-14T10:00:00Z[a//b]",
        "2026-12-14T10:00:00Z[Etc/GMT+5]", "2026-12-14T10:00:00Z[1x]", "2026-12-14T10:00:00Z[_x.y-z]",
        "2026-12-14T10:00:00Z[a=b-c-d]", "2026-12-14T10:00:00Z[a=]", "2026-12-14T10:00:00Z extra", "2026-12-14T10:00:00Z ",
        " 2026-12-14T10:00:00Z", "2026-12-14T10:00:00ZZ", "2026-12-14T10:00:00+", "2026-12-14T10:00:00+1", "2026-12-14T10:00:00+1:00",
        "2026-12-14T10:00:00 +01:00", "2026-12-14  10:00:00Z", "2026-12-14T+01:00", "2026-12-14T1000Z", "2026-12-14T10:00:5Z",
        "2026-12-14T١٠:00:00Z", "２０２６-12-14T10:00:00Z", "2026-12-14T10:00:00+０１:00", "2026-12-14T10:00:00+01:00:60",
        "2026-12-14T10:00:00+01:60", "2026-12-14T10:00:00+01:00:59.999999999", "2026-12-14T10:00:00-01:00:59.999999999",
        "2026-12-14T10:00:00+01:00:59.9999999999", "2026-12-14T10:00:00+01:0000", "2026-12-14T10:00:00+0100:00",
        "2026-12-14T10:00:00+010000", "2026-12-14T10:00:00+01000", "1970-01-01T00:00:00Z", "1969-12-31T23:59:59.5Z",
        "1969-12-31T23:59:59.000000001Z", "1900-01-01T00:00:00.100Z", "2026-12-14T10:00:00.120Z", "2026-12-14T10:00:00.100000Z",
        "2026-12-14T10:00:00Z\u0000", "2026-12-14T10:00:00\u00e9Z",
    ]
    for index, value in enumerate(times):
        doc = json.loads(json.dumps(base))
        doc["updatedAt"] = value
        doc["sessions"][0]["updatedAt"] = value
        doc["recent"][0]["at"] = value
        cases.append((f"time-{index:03d}", json.dumps(doc)))
    return cases



WIKI_NOW = """\
---
# Operational status frontmatter
version: 1
updatedAt: 2026-11-26T02:24:54-03:00
updatedBy: fx-lead
sessions:
  - role: fx-lead
    state: working
    now: "Coordinating: \\"POC\\"\\tphase"
    next:
      - 'Review ''dev'' delivery'
      - Merge branch
    updatedAt: 2026-11-26T02:20:00-03:00
  - role: fx-dev
    state: idle
    now: idle
    next: []
owner:
  urgent: []
  beforeMain: ["Approve PR #35", Run smoke test]
  optional: []
recent: []
---
# Current Focus

Body content here.
"""

WIKI_LOG = """\
# Log

## [2026-11-26 01:00] init | Seeded operational memory
Details.

## [2026-11-26 01:30] task | Started frontmatter parser

## [2026-11-26 02:00] review | Reviewed schema

## [2026-11-26 02:10] fix | Fixed parser edge case

## [2026-11-26 02:15] test | Ran unit tests

## [2026-11-26T02:20:00-03:00] merge | Merged PR #35

## [2026-11-26T02:20:00-03:00] task | Same second, below

## [2026-11-26 02:30:15] odd | Seconds are not part of the header

## [2026-11-26] day | Date only

## [2026-02-30 01:00] bad | Not a day

## [2026-11-26 25:00] bad | Not an hour
"""


def wiki_cases():
    """(name, now.md, log.md) for a crew with wiki memory; None leaves the file out."""
    yaml_errors = [
        "# No frontmatter\n", "", "---", "---\n", "---\nversion: 1\n", "---\nversion: 1\n\tbad: true\n---\n",
        "---\nversion: \"unclosed\n---\n", "---\nversion: 1\nversion: 2\n---\n", "---\nnot a mapping\n---\n",
        "---\n  indented: 1\n---\n", "---\nversion: 1\n  nested: 2\n---\n", "---\n- a\n- b\n---\n",
        "---\nsessions:\n  - role: x\n    state\n---\n", "---\n: 1\n---\n", "---\n\"a\": 1\n'b': 2\n---\n",
        "---\na: [1, 2\n---\n", "---\na: {x: 1\n---\n", "---\na: [1,, 2]\n---\n", "---\na: [1, 2,]\n---\n",
        "---\na: \"x\" y\n---\n", "---\na: 'x' y\n---\n", "---\na: \"\\q\"\n---\n", "---\na: \"\\\n---\n",
        "---\na: ]\n---\n", "---\na: [}]\n---\n", "---\na: [[1]\n---\n", "---\n---\n", "---\n...\n", "---   \nversion: 1\n---  \n",
        "\ufeff---\nversion: 1\n---\n", "---\r\nversion: 1\r\n---\r\n", "--- \nversion: 1\n--- \n",
        "---\na: 1 # c\nb: \"x # y\" # z\nc: 'it''s'\nd: Don't\n---\n", "---\na: ~\nb: null\nc: true\nd: false\ne: 01\nf: -0\ng: 1.5\nh: 1e3\n---\n",
        "---\n\"a:b\": 1\n---\n", "---\na:b: 1\n---\n", "---\na:\n---\n", "---\na:\n  b:\n---\n",
        "---\na:\n- 1\n- 2\nb: 3\n---\n", "---\n-\n  a: 1\n---\n", "---\n- a: 1\n  b: 2\n---\n", "---\n- a: 1\n   b: 2\n---\n",
        "---\n- - 1\n---\n", "---\n-    a: 1\n     b: 2\n---\n", "---\na: {b: [1, {c: 2}], d: 'x'}\n---\n",
        "---\na: {b}\n---\n", "---\na: {\"b\": 1, \"b\": 2}\n---\n", "---\na: [\"x, y\", 'z, w']\n---\n",
    ]
    cases = [("valid", WIKI_NOW, WIKI_LOG), ("valid-without-log", WIKI_NOW, None)]
    no_recent = WIKI_NOW.replace("recent: []\n", "")
    cases += [("no-recent-with-log", no_recent, WIKI_LOG), ("no-recent-without-log", no_recent, None),
              ("empty-log", no_recent, ""), ("log-without-headers", no_recent, "# Log\n\nnothing\n"),
              ("recent-given", WIKI_NOW.replace("recent: []", "recent:\n  - at: 2026-11-26T05:00:00Z\n    text: Given"), WIKI_LOG)]
    cases += [("no-board", None, WIKI_LOG)]
    for index, item in enumerate(yaml_errors):
        cases.append((f"yaml-{index:03d}", item, None))
    # YAML decoded, then validated as a board.
    for index, (old, new) in enumerate([("version: 1", "version: 2"), ("version: 1", "version: \"1\""), ("updatedBy: fx-lead", "updatedBy: fx-dev"),
                                         ("state: working", "state: lost"), ("role: fx-dev", "role: nobody"),
                                         ("updatedAt: 2026-11-26T02:24:54-03:00", "updatedAt: yesterday"),
                                         ("version: 1", "version: 1\nextra: x"), ("owner:", "owner: nope\nignored:"),
                                         ("state: idle", "state: idle\n    note: 5"), ("next: []", "next: [\"\"]"),
                                         ("now: idle", "now:"), ("now: idle", "now: ''")]):
        cases.append((f"value-{index:02d}", WIKI_NOW.replace(old, new, 1), None))
    return cases


def scenario_start_inline(helper, out):
    """A crew without extra instances starts: its schema names the roles only."""
    s = Scenario(helper, "start-inline", out)
    s.init_repo(INLINE_ROLES_MANIFEST)
    plan = s.v1("plan", "plan")
    s.v1("start", "start", env=s.env(), preview=plan["stdout"].get("preview"))
    s.snapshot_files("end")
    s.close()


def board_reply(scenario, env=None):
    request = scenario.request("board")
    proc = subprocess.run([str(scenario.helper), "wooloo-v1"], input=json.dumps(request), text=True,
                          capture_output=True, cwd=scenario.repo, env=env or scenario.env(), timeout=120)
    if proc.returncode != 0:
        raise SystemExit(f"board: the helper failed: {proc.stderr}")
    return json.loads(proc.stdout)["board"]


def scenario_board(helper, out):
    """status.json and now.md as the helper reads them: one reply per case, a single corpus file.

    The corpus is written after the scenario directory is normalized, so dates and messages
    stay exactly as the helper printed them."""
    manifests = {"base": BASE_MANIFEST, "worktrees": WORKTREE_MANIFEST, "tree": ACCEPTED["agy-tree"],
                 "wiki": ACCEPTED["wiki-memory"], "inline": INLINE_ROLES_MANIFEST}
    cases = []
    s = Scenario(helper, "board", out)
    s.init_repo(None)
    (s.repo / ".herdr").mkdir()
    board = s.repo / ".herdr" / "status.json"
    paths = {str(s.repo.resolve()): "{ROOT}", str(s.repo): "{ROOT}", str(s.work.resolve()): "{WORK}", str(s.work): "{WORK}"}

    def unroot(value):
        if isinstance(value, str):
            for old in sorted(paths, key=len, reverse=True):
                value = value.replace(old, paths[old])
            # An unpinned wiki directory is named after a hash of the checkout's path.
            return re.sub(r"/repo-[0-9a-f]{8}\b", "/repo-{HASH}", value)
        if isinstance(value, dict):
            return {k: unroot(v) for k, v in value.items()}
        if isinstance(value, list):
            return [unroot(v) for v in value]
        return value

    def record(manifest, name, setup, reply):
        cases.append({"manifest": manifest, "name": name, "setup": unroot(setup), "board": unroot(reply)})

    def use(manifest):
        (s.repo / ".herdr" / "crew.toml").write_text(manifests[manifest])

    git_dir = s.repo / ".git"
    for manifest in ("base", "worktrees", "tree", "inline"):
        use(manifest)
        names = board_cases() if manifest == "base" else board_cases()[:3] + board_cases()[-20:]
        for name, text in names:
            if manifest != "base" and name.startswith("time-"):
                continue
            if manifest == "tree":
                text = text.replace("fx-lead", "agy-lead") if name.startswith("valid") else text
            board.write_text(text)
            record(manifest, name, {"json": text}, board_reply(s))
    # The rest of the tree and worktree boards, with their own roles.
    use("tree")
    for index, roles in enumerate([["agy-lead"], ["agy-lead", "dev", "reviewer"], ["dev", "dev"], ["agy-lead", "agy-lead"],
                                   ["Dev"], [""], ["a" * 32], ["a" * 33], ["1dev"], ["-dev"], ["dev 1"], ["herdr-crew-dev", "dev-2"]]):
        doc = {"version": 1, "updatedAt": "2026-12-14T10:00:00Z", "updatedBy": "agy-lead",
               "sessions": [{"role": r, "state": "idle", "now": "idle", "next": []} for r in roles],
               "owner": {"urgent": [], "beforeMain": [], "optional": []}}
        text = json.dumps(doc)
        board.write_text(text)
        record("tree", f"tree-roles-{index}", {"json": text}, board_reply(s))
    use("worktrees")
    for index, roles in enumerate([["wt-lead", "wt-dev"], ["wt-dev-3", "wt-dev", "wt-lead", "wt-dev-2"], ["wt-lead-2"], ["wt-dev-2", "wt-dev-2"]]):
        doc = {"version": 1, "updatedAt": "2026-12-14T10:00:00Z", "updatedBy": "wt-lead",
               "sessions": [{"role": r, "state": "working", "now": r, "next": []} for r in roles],
               "owner": {"urgent": [], "beforeMain": [], "optional": []}}
        text = json.dumps(doc)
        board.write_text(text)
        record("worktrees", f"worktree-roles-{index}", {"json": text}, board_reply(s))
    # Bytes that are not UTF-8, and the 4 MiB limit.
    use("base")
    base_text = board_cases()[0][1]
    for name, raw in (("invalid-utf8", b'{"version": 1, "updatedAt": "\xff"}'), ("invalid-utf8-in-string", b'{"version": "\xe9"}'),
                      ("invalid-utf8-outside-string", b'\xff'), ("utf8-overlong", b'{"version": "\xc0\xaf"}'),
                      ("utf8-surrogate", b'{"version": "\xed\xa0\x80"}'), ("utf8-truncated", b'{"version": "\xe2\x82"}'),
                      ("nul-byte", b'{"version": 1}\x00')):
        board.write_bytes(raw)
        record("base", name, {"base64": base64.b64encode(raw).decode()}, board_reply(s))
    for name, size in (("pad-4mib", 4 * 1024 * 1024), ("pad-over-4mib", 4 * 1024 * 1024 + 1)):
        text = base_text + " " * (size - len(base_text.encode()))
        board.write_text(text)
        record("base", name, {"json": base_text, "padTo": size}, board_reply(s))
    board.write_text(base_text)
    # Files that are not what they should be.
    board.unlink()
    record("base", "missing", {}, board_reply(s))
    board.mkdir()
    record("base", "board-directory", {"directory": True}, board_reply(s))
    board.rmdir()
    target = s.work / "elsewhere.json"
    target.write_text(base_text)
    board.symlink_to(target)
    record("base", "board-symlink", {"symlinkTo": "{WORK}/elsewhere.json"}, board_reply(s))
    board.unlink()
    shutil.move(str(s.repo / ".herdr"), str(s.work / "herdr-real"))
    (s.repo / ".herdr").symlink_to(s.work / "herdr-real")
    record("base", "herdr-symlink", {"herdrSymlinkTo": "{WORK}/herdr-real"}, board_reply(s))
    (s.repo / ".herdr").unlink()
    shutil.move(str(s.work / "herdr-real"), str(s.repo / ".herdr"))
    use("base")
    shutil.rmtree(s.repo / ".herdr")
    record("base", "no-manifest", {"noHerdr": True}, board_reply(s))
    (s.repo / ".herdr").mkdir()
    use("base")
    (s.repo / ".herdr" / "crew.toml").write_text(BASE_MANIFEST.replace("version = 1", "version = 3"))
    record("base", "bad-manifest", {"manifestText": BASE_MANIFEST.replace("version = 1", "version = 3")}, board_reply(s))
    for name, file in (("board-file-nested", "state/board.json"), ("board-file-outside", "../status.json"),
                       ("board-file-dot", "./.herdr/other.json"), ("board-file-absolute", "/etc/passwd")):
        text = BASE_MANIFEST.replace('writer = "fx-lead"', f'writer = "fx-lead"\nfile = "{file}"')
        (s.repo / ".herdr" / "crew.toml").write_text(text)
        if name == "board-file-nested":
            (s.repo / "state").mkdir(exist_ok=True)
            (s.repo / "state" / "board.json").write_text(base_text)
        record("base", name, {"manifestText": text, "files": {"state/board.json": base_text} if name == "board-file-nested" else {}}, board_reply(s))
    use("base")
    # Wiki memory: the pin names the directory.
    use("wiki")
    wiki = s.work / "wiki"
    pin = git_dir / "herdr-crew-memory-dir"
    wiki_env = s.env(CREW_MEMORY_DIR=str(s.work / "memory-base"))
    record("wiki", "no-directory-no-pin", {}, board_reply(s, wiki_env))
    pin.write_text(f"{wiki}\n")
    record("wiki", "pinned-directory-missing", {"pin": "{WORK}/wiki"}, board_reply(s, wiki_env))
    wiki.mkdir()
    for name, now, log in wiki_cases():
        for old in wiki.iterdir():
            old.unlink()
        if now is not None:
            (wiki / "now.md").write_text(now)
        if log is not None:
            (wiki / "log.md").write_text(log)
        record("wiki", name, {"pin": "{WORK}/wiki", "now": now, "log": log}, board_reply(s, wiki_env))
    for name in ("now.md", "log.md"):
        for old in wiki.iterdir():
            old.unlink()
        (wiki / "now.md").write_text(WIKI_NOW)
        (wiki / "log.md").write_text(WIKI_LOG)
        (wiki / name).unlink()
        (wiki / name).symlink_to(target)
        record("wiki", f"{name}-symlink", {"pin": "{WORK}/wiki", "symlink": name, "now": WIKI_NOW, "log": WIKI_LOG}, board_reply(s, wiki_env))
        (wiki / name).unlink()
        (wiki / name).mkdir()
        record("wiki", f"{name}-directory", {"pin": "{WORK}/wiki", "directory": name, "now": WIKI_NOW, "log": WIKI_LOG}, board_reply(s, wiki_env))
        (wiki / name).rmdir()
    for old in wiki.iterdir():
        old.unlink()
    (wiki / "now.md").write_text(WIKI_NOW)
    for name, content in (("relative", "wiki\n"), ("multiline", "a\nb\n"), ("empty", ""), ("dotdot", f"{wiki}/../wiki\n"),
                          ("nul", "a\0b\n"), ("no-newline", str(wiki))):
        pin.write_text(content)
        record("wiki", f"pin-{name}", {"pinText": content.replace(str(wiki), "{WORK}/wiki"), "now": WIKI_NOW}, board_reply(s, wiki_env))
    pin.unlink()
    pin.symlink_to(target)
    record("wiki", "pin-symlink", {"pinSymlinkTo": "{WORK}/elsewhere.json"}, board_reply(s, wiki_env))
    pin.unlink()
    # No pin: CREW_MEMORY_DIR, XDG_DATA_HOME and HOME choose a base, and the directory name hashes the root.
    base_dir = s.work / "memory-base"
    for name, env in (("env-relative", s.env(CREW_MEMORY_DIR="relative")), ("env-absolute", wiki_env),
                      ("xdg", s.env(XDG_DATA_HOME=str(s.work / "xdg"))), ("xdg-relative", s.env(XDG_DATA_HOME="xdg")),
                      ("home-only", s.env()), ("nothing", dict(s.env(), HOME=""))):
        record("wiki", f"unpinned-{name}", {"env": name}, board_reply(s, env))
    # project.json: the pinned directory names its root.
    pin.write_text(f"{wiki}\n")
    for name, project in (("same-root", {"root": str(s.repo)}), ("other-existing-root", {"root": str(s.work)}),
                          ("gone-root", {"root": str(s.work / "gone")}), ("invalid-json", None), ("no-root", {})):
        if project is None:
            (wiki / "project.json").write_text("{nope")
        else:
            (wiki / "project.json").write_text(json.dumps(project))
        record("wiki", f"project-{name}", {"pin": "{WORK}/wiki", "project": project, "now": WIKI_NOW}, board_reply(s, wiki_env))
    (wiki / "project.json").unlink()
    s.close()
    manifests_used = {key: manifests[key] for key in manifests}
    # One case per line, so that a change to the helper shows as the few cases it affects.
    dump = lambda value: json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    text = '{"cases":[\n' + ",\n".join(dump(case) for case in cases) + '\n],"manifests":' + dump(manifests_used) + "}\n"
    (out / "board" / "cases.json").write_text(text)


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


def plan_terminal(address, tab, *, role=None, kind="claude", session=None, app="claude-code", agent=True, crew="{CREW}",
                  space="sp-1", created=None, project=True, pane_tab=None, state="live", front=True):
    """A terminal as the core lists it, for a plan: `tab` is its `crew.tab`, `role` its `crew.agent`.

    `agent` puts something other than the shell in front; `app` is the status it reports."""
    labels = {"herdr.space": space, "herdr.tab": pane_tab or f"{space}-{address}", "wooloo.space": "space-1"}
    if project:
        labels["crew.project"] = crew
    if tab is not None:
        labels["crew.tab"] = tab
    if role is not None:
        labels["crew.agent"] = role
    if kind is not None and role is not None:
        labels["crew.kind"] = kind
    if session is not None:
        labels["crew.session"] = session
    record = {"address": address, "state": state, "labels": labels, "pid": 2000, "cwd": "{ROOT}",
              "created_ms": created if created is not None else int(address.rsplit("t", 1)[-1] or 0) + 1,
              "status": {"app": app, "state": "idle"} if app else None}
    if front:
        record["foreground"] = {"pid": 2001 if agent else 2000, "argv": ["claude"] if agent else ["zsh"],
                                "name": "claude" if agent else "zsh"}
    return record


def plan_cases():
    """(name, manifest, terminals, worktrees): crews in the states a plan tells apart."""
    L, D = "fx-lead", "fx-dev"
    u1, u2 = "11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"
    run = lambda addr, role, **kw: plan_terminal(addr, role, role=role, session=kw.pop("session", u1), **kw)
    stop = lambda addr, role, **kw: plan_terminal(addr, role, role=role, agent=False, app=None, **kw)
    cases = [
        ("empty", "base", [], []),
        ("running-both", "base", [run("t1", L), run("t2", D, session=u2)], []),
        ("running-one", "base", [run("t1", L)], []),
        ("running-dev-only", "base", [run("t2", D, session=u2)], []),
        ("stopped-resume", "base", [run("t1", L), stop("t2", D, session=u2)], []),
        ("stopped-resume-both", "base", [stop("t1", L, session=u1), stop("t2", D, session=u2)], []),
        ("stopped-no-session", "base", [run("t1", L), stop("t2", D, session=None)], []),
        ("stopped-empty-session", "base", [run("t1", L), stop("t2", D, session="")], []),
        ("stopped-codex-session", "base", [run("t1", L), stop("t2", D, session=u2, kind="codex")], []),
        ("stopped-pi-session", "base", [run("t1", L), stop("t2", D, session=u2, kind="pi")], []),
        ("stopped-agy-session", "base", [run("t1", L), stop("t2", D, session=u2, kind="agy")], []),
        ("stopped-unknown-agent", "base", [run("t1", L), stop("t2", D, session=u2, kind="gemini")], []),
        ("stopped-quoted-session", "base", [run("t1", L), stop("t2", D, session="it's a session")], []),
        ("stopped-pi-no-session", "base", [run("t1", L), stop("t2", D, session=None, kind="pi")], []),
        ("stopped-session-without-kind", "base", [run("t1", L), plan_terminal("t2", D, role=None, agent=False, app=None,
                                                                              session=u2)], []),
        ("shell-without-labels", "base", [run("t1", L), plan_terminal("t2", D, agent=False, app=None)], []),
        ("agent-other-app", "base", [run("t1", L, app="codex"), run("t2", D, app="antigravity", session=u2)], []),
        ("agent-unknown-app", "base", [run("t1", L, app="gemini"), run("t2", D, session=u2)], []),
        ("agent-status-without-label", "base", [plan_terminal("t1", L, role=None, app="claude-code", session=u1)], []),
        ("agent-label-without-status", "base", [plan_terminal("t1", L, role=L, app=None, session=u1)], []),
        ("agent-name-in-another-tab", "base", [plan_terminal("t1", "scratch", role=D, session=u2), run("t2", L)], []),
        ("agent-name-in-another-tab-only", "base", [plan_terminal("t1", "scratch", role=D, session=u2)], []),
        ("foreign-agent-tab", "base", [run("t1", "stray")], []),
        ("foreign-agent-and-lead", "base", [run("t1", "stray"), run("t2", L)], []),
        ("foreign-shell-tab", "base", [stop("t1", "stray")], []),
        ("extra-instance-running", "base", [run("t1", L), run("t2", "fx-dev-2", session=u2)], []),
        ("extra-instances-only", "base", [run("t1", "fx-dev-2"), run("t2", "fx-dev-3", session=u2)], []),
        ("extra-of-plain-role", "base", [run("t1", "fx-lead-2")], []),
        ("extra-leading-zero", "base", [run("t1", "fx-dev-02")], []),
        ("board-tab-terminal", "base", [run("t1", "fx-status")], []),
        ("board-tab-shell", "base", [stop("t1", "fx-status", session=None)], []),
        ("other-crew-terminals", "base", [run("t1", L, crew="crew-0000000000000000", space="sp-2"),
                                          run("t2", D, crew="crew-0000000000000000", space="sp-2")], []),
        ("legacy-space-label", "base", [dict(run("t1", L, project=False, space="{CREW}"))], []),
        ("empty-project-label", "base", [dict(run("t1", L, crew="", space="{CREW}"))], []),
        ("exited-terminal", "base", [run("t1", L, state="exited"), run("t2", D, session=u2)], []),
        ("remote-address", "base", [run("host/t1", L), run("t2", D, session=u2)], []),
        ("no-herdr-tab", "base", [{k: v for k, v in run("t1", L).items() if k != "labels"} | {"labels": {
            "crew.project": "{CREW}", "crew.tab": L, "crew.agent": L}}], []),
        ("no-foreground-pid", "base", [dict(run("t1", L), foreground={"argv": ["zsh"]}), run("t2", D, session=u2)], []),
        ("foreground-is-shell", "base", [dict(run("t1", L), foreground={"pid": 2000, "argv": ["zsh"]})], []),
        ("no-foreground", "base", [{k: v for k, v in run("t1", L).items() if k != "foreground"}], []),
        ("duplicate-tab", "base", [run("t1", L, pane_tab="sp-1-a", space="sp-1"), run("t2", L, pane_tab="sp-1-b")], None),
        ("two-panes-in-a-tab", "base", [run("t1", L, pane_tab="sp-1-a"), run("t2", D, pane_tab="sp-1-a")], None),
        ("two-panes-no-label", "base", [run("t1", L, pane_tab="sp-1-a"), plan_terminal("t2", None, pane_tab="sp-1-a")], None),
        ("duplicate-foreign-tab", "base", [run("t1", "stray", pane_tab="sp-1-a"), run("t2", "stray", pane_tab="sp-1-b")], None),
        ("oldest-space", "base", [run("t1", L, space="sp-9", created=50), run("t2", D, space="sp-8", created=10, session=u2)], []),
        ("agent-mismatch-pi", "base", [run("t1", L, app="pi")], []),
        ("lead-resume-dev-create", "base", [stop("t1", L, session=u1)], []),
        ("lead-stopped-dev-running", "base", [stop("t1", L, session=None), run("t2", D, session=u2)], []),
        ("only-shell-lead-and-foreign", "base", [stop("t1", "stray"), stop("t2", L, session=u1)], []),
        ("agent-name-and-foreign", "base", [plan_terminal("t1", "stray", role=L, session=u1), run("t2", "stray2")], []),
        ("inline-empty", "inline", [], []),
        ("inline-running", "inline", [run("t1", "inl-a"), run("t2", "inl-b", session=u2)], []),
        ("worktrees-empty", "worktrees", [], []),
        ("worktrees-dev-exists", "worktrees", [], ["wt-dev"]),
        ("worktrees-running", "worktrees", [run("t1", "wt-lead"), run("t2", "wt-dev", session=u2)], ["wt-dev"]),
        ("worktrees-dev-stopped", "worktrees", [run("t1", "wt-lead"), stop("t2", "wt-dev", session=u2)], ["wt-dev"]),
        ("unsupported-codex", "codex", [], []),
        ("unsupported-wiki", "wiki", [], []),
        ("unsupported-tree", "tree", [], []),
    ]
    return cases


def scenario_plan(helper, out):
    """The plan of a crew for crafted terminals, one reply per case in a single corpus file.

    The plan is a function of the manifest and the terminals the app passes, so no core is needed.
    The preview token is left out: it hashes paths of the checkout that recorded it."""
    manifests = {"base": BASE_MANIFEST, "inline": INLINE_ROLES_MANIFEST, "worktrees": WORKTREE_MANIFEST,
                 "codex": REJECTED["read-only-codex-role"], "wiki": ACCEPTED["wiki-memory"], "tree": ACCEPTED["agy-tree"]}
    s = Scenario(helper, "plan", out)
    s.init_repo(None, remote=True)
    (s.repo / ".herdr").mkdir()
    root = str(s.repo.resolve())
    crew = None
    cases = []

    def use(key):
        (s.repo / ".herdr" / "crew.toml").write_text(manifests[key])

    def fill(value, mapping):
        if isinstance(value, str):
            for old, new in mapping.items():
                value = value.replace(old, new)
            return value
        if isinstance(value, dict):
            return {k: fill(v, mapping) for k, v in value.items()}
        if isinstance(value, list):
            return [fill(v, mapping) for v in value]
        return value

    use("base")
    first = subprocess.run([str(helper), "wooloo-v1"], input=json.dumps(s.request("plan")), text=True,
                           capture_output=True, cwd=s.repo, env=s.env(), timeout=120)
    crew = json.loads(first.stdout)["crew"]
    real = {"{CREW}": crew, "{ROOT}": root}
    shown = {crew: "{CREW}", root: "{ROOT}", str(s.repo): "{ROOT}", str(s.work.resolve()): "{WORK}", str(s.work): "{WORK}"}
    worktree = s.repo / ".worktrees" / "wt-dev"
    for name, manifest, terminals, worktrees in plan_cases():
        if worktrees and manifest == "worktrees" and not worktree.exists():
            s.git("worktree", "add", "--detach", str(worktree), "origin/main")
        if not worktrees and manifest == "worktrees" and worktree.exists():
            s.git("worktree", "remove", "--force", str(worktree))
        use(manifest)
        if worktrees is None:
            worktrees = []
        request = s.request("plan", terminals=fill(terminals, real))
        proc = subprocess.run([str(helper), "wooloo-v1"], input=json.dumps(request), text=True, capture_output=True,
                              cwd=s.repo, env=s.env(), timeout=120)
        record = {"manifest": manifest, "name": name, "terminals": terminals, "worktrees": worktrees,
                  "exit": proc.returncode}
        if proc.returncode == 0:
            reply = json.loads(proc.stdout)
            record["reply"] = {key: reply[key] for key in ("actions", "steps", "warnings", "instances")}
            record["hasPreview"] = isinstance(reply.get("preview"), str) and len(reply["preview"]) == 16
        else:
            record["error"] = proc.stderr
        cases.append(fill(record, shown))
    s.close()
    dump = lambda value: json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    text = '{"cases":[\n' + ",\n".join(dump(case) for case in cases) + '\n],"manifests":' + dump(manifests) + "}\n"
    (out / "plan" / "cases.json").write_text(text)


INIT_ARGS = ["init", "--yes", "--no-tui", "--name", "fx", "--models", "inherit"]


def init_case(helper, out, name, args, *, remote=True, gitignore=None, setup=None):
    """One `init --yes` run in a fresh repository: what it printed, and the files before and after."""
    s = Scenario(helper, f"init-{name}", out)
    s.init_repo(None, remote=remote)
    if setup:
        setup(s)
    if gitignore is not None:
        (s.repo / ".gitignore").write_text(gitignore)
    s.snapshot_files("before")
    s.call("init", INIT_ARGS + args)
    s.snapshot_files("after")
    # A `.gitignore` among the fixtures would hide the files beside it from Git: stored as gitignore.txt.
    for kept in s.out.glob("files-*/.gitignore"):
        kept.rename(kept.with_name("gitignore.txt"))
    s.close()


def scenario_init(helper, out):
    """What `init --yes` writes for each preset, base, name and `.gitignore`: the oracle of the Swift port."""
    base = ["--base", "origin/main"]
    for preset in ("solo", "review", "parallel", "research"):
        init_case(helper, out, preset, ["--preset", preset] + (base if preset in ("review", "parallel") else []))
    init_case(helper, out, "review-shared", ["--preset", "review", "--shared-checkout"], remote=False)
    init_case(helper, out, "review-default-base", ["--preset", "review"])
    init_case(helper, out, "review-no-remote", ["--preset", "review"], remote=False)
    init_case(helper, out, "parallel-no-remote", ["--preset", "parallel"], remote=False)
    for key, value in (("quote", 'origin/a"b'), ("apostrophe", "origin/it's"), ("both", "origin/a\"b'c"),
                       ("unicode", "origin/\u00e9"), ("slash", "origin/release/1.0")):
        init_case(helper, out, f"base-{key}", ["--preset", "review", "--base", value])

    def master_only(s):
        s.git("branch", "-m", "master")
        s.git("push", "-q", "origin", "master")
        s.git("push", "-q", "origin", "--delete", "main")
        s.git("fetch", "-q", "--prune", "origin")
        s.git("branch", "--set-upstream-to=origin/master", "master")

    def feature_upstream(s):
        s.git("checkout", "-q", "-b", "feature")
        s.git("push", "-q", "origin", "feature")
        s.git("fetch", "-q", "origin")
        s.git("branch", "--set-upstream-to=origin/feature", "feature")

    def recorded_head(s):
        s.git("checkout", "-q", "-b", "develop")
        s.git("push", "-q", "origin", "develop")
        s.git("fetch", "-q", "origin")
        s.git("remote", "set-head", "origin", "develop")
        s.git("checkout", "-q", "main")

    for key, setup in (("master", master_only), ("feature", feature_upstream), ("recorded-head", recorded_head)):
        init_case(helper, out, f"default-base-{key}", ["--preset", "review"], setup=setup)
    rules = {
        "empty": "",
        "no-newline": "node_modules",
        "own-lines": "node_modules/\n*.log\n",
        "all-covered": "/.herdr/status.json\n/.herdr/status.json.tmp\n/.herdr/.herdr-crew-*.tmp\n"
                       "/.herdr/status.schema.json\n/.herdr/prompts/\n/.herdr/codex/\n/.worktrees/\n",
        "partial": "/.herdr/status.json\n/.worktrees/\n",
        "herdr-dir": ".herdr/\n",
        "herdr-star-keep-crew": "/.herdr/*\n!/.herdr/crew.toml\n",
        "whitelist": "/*\n!/src/\n!/.gitignore\n",
        "negation-names-rule": "/.herdr/status.json\n!/.herdr/prompts\n",
        "unanchored": ".herdr/status.json\n.worktrees\n",
    }
    for key, text in rules.items():
        init_case(helper, out, f"gitignore-{key}", ["--preset", "review"] + base, gitignore=text)
    init_case(helper, out, "gitignore-solo", ["--preset", "solo"], gitignore="node_modules/\n")
    init_case(helper, out, "no-ignore", ["--preset", "review", "--no-ignore"] + base, gitignore="node_modules/\n")
    init_case(helper, out, "gitignore-info-exclude", ["--preset", "review"] + base,
              setup=lambda s: (s.repo / ".git" / "info" / "exclude").write_text("/.herdr/\n/.worktrees/\n"))
    init_case(helper, out, "gitignore-symlink", ["--preset", "review"] + base,
              setup=lambda s: os.symlink("elsewhere", s.repo / ".gitignore"))


SCENARIOS = [scenario_inspect, scenario_new, scenario_rejected, scenario_manifests, scenario_start, scenario_worktree,
             scenario_save, scenario_skill]
SCENARIOS += [scenario_edit]
SCENARIOS += [scenario_edit_live]
SCENARIOS += [scenario_board]
SCENARIOS += [scenario_start_inline]
SCENARIOS += [scenario_plan]
SCENARIOS += [scenario_init]


def split_init(out: Path):
    """Moves the `init-*` recordings of `out` to the CrewInit folder beside it."""
    target = out.parent / INIT_FIXTURES.name
    for directory in sorted(out.glob("init-*")):
        target.mkdir(exist_ok=True)
        shutil.move(str(directory), str(target / directory.name))


def generate(helper: Path, out: Path, only=None):
    """All scenarios, or with `only` just `scenario_<only>`: its `<only>-*` directories are replaced."""
    SANDBOX.mkdir(parents=True, exist_ok=True)
    if only:
        scenarios = [s for s in SCENARIOS if s.__name__ == f"scenario_{only}"]
        if not scenarios:
            raise SystemExit(f"no scenario named {only}")
        out.mkdir(parents=True, exist_ok=True)
        for old in list(out.glob(f"{only}-*")) + list((out.parent / INIT_FIXTURES.name).glob(f"{only}-*")):
            shutil.rmtree(old)
        for scenario in scenarios:
            scenario(helper, out)
        split_init(out)
        return
    for old in (out, out.parent / INIT_FIXTURES.name):
        if old.exists():
            shutil.rmtree(old)
    out.mkdir(parents=True)
    for scenario in SCENARIOS:
        scenario(helper, out)
    split_init(out)
    (out / "README.md").write_text(
        "Golden fixtures of the pinned Crew helper, written by scripts/crew-fixtures.py.\n"
        "Do not edit by hand: run the script again. Placeholders: {ROOT} repository, {WORK}\n"
        "scenario directory, {HELPER} helper, {HC} fake hc, {UUIDn}/{CREWn}/{HEXn}/{TABn} random\n"
        "ids in order of appearance, {TIME} and {EPOCH} times.\n"
        "\n"
        "One difference from these goldens is deliberate (#439): the frame wooloo's `wooloo-crew send` types says\n"
        "`delivered by wooloo-crew send` where `start/hc-calls-messaging.jsonl` has the helper's\n"
        "`delivered by herdr-crew send`. The golden stays as the pinned helper wrote it, and\n"
        "`CrewMessagingTests.testSendTypesTheHelpersFrameAndRecordsIt` compares with it after replacing that one phrase.\n")


def compare(expected: Path, actual: Path, only=None) -> int:
    differences = 0
    names = sorted({p.relative_to(expected) for p in expected.rglob("*") if p.is_file()}
                   | {p.relative_to(actual) for p in actual.rglob("*") if p.is_file()})
    if only:
        names = [n for n in names if n.parts[0].startswith(f"{only}-")]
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
    parser.add_argument("--helper", type=Path, required=True,
                        help="a herdr-crew helper built from the pinned revision (see above)")
    parser.add_argument("--check", action="store_true", help="compare with the saved fixtures")
    parser.add_argument("--only", help="regenerate only the scenario function with this name suffix (e.g. init), keeping the other fixtures")
    args = parser.parse_args()
    helper = args.helper.resolve()
    if args.check:
        fresh = Path(tempfile.mkdtemp(prefix="crew-fixtures-")) / "Crew"
        generate(helper, fresh, args.only)
        differences = compare(FIXTURES, fresh, args.only)
        if args.only in (None, "init"):
            differences += compare(INIT_FIXTURES, fresh.parent / INIT_FIXTURES.name, args.only)
        shutil.rmtree(fresh.parent)
        print("Crew fixtures match the helper." if not differences else f"{differences} file(s) differ.")
        sys.exit(1 if differences else 0)
    generate(helper, FIXTURES, args.only)
    print(f"Wrote {FIXTURES.relative_to(ROOT)}" + (f" and {INIT_FIXTURES.relative_to(ROOT)}" if args.only in (None, "init") else ""))


if __name__ == "__main__":
    main()
