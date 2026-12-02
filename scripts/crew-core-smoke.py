#!/usr/bin/env python3
"""Exercise Crew start/retry against two real local cores with a deterministic Claude stand-in."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import time
from uuid import uuid4


def verify_session(hc, helper, repo, shell, owner):
    env = dict(os.environ, HC_SESSION=f"wc-{uuid4().hex[:8]}",
               CREW_HC_BIN=str(hc), SHELL=str(shell), XDG_STATE_HOME=str(repo.parent / "state"))
    env.pop("HC_SOCKET", None)

    def run(args, payload=None, environment=env):
        return subprocess.run(args, env=environment, check=True, input=payload, stdout=subprocess.PIPE,
                              timeout=110).stdout

    run([hc, "server", "start"])
    try:
        def call(operation, *, project=repo, fail=None, environment=env, **fields):
            payload = dict(version=1, operation=operation, root=str(project), space=owner, terminals=[], **fields)
            completed = subprocess.run([helper, "wooloo-v1"], input=json.dumps(payload), text=True,
                                       capture_output=True, env=environment, timeout=30)
            if fail:
                assert completed.returncode and fail in completed.stderr, completed
                return
            assert completed.returncode == 0, completed.stderr
            return json.loads(completed.stdout)

        path = repo / ".herdr/crew.toml"
        lead = dict(name="lead", prompt="Test recovery.")
        draft = dict(writer="lead", roles=[lead])
        if not path.exists():
            linked = repo.parent / "linked"
            assert call("inspect", project=linked)["exists"] is False
            created = call("save", project=linked, draft=draft)
            assert Path(created["root"]) == repo
            initial = "Confirm your role in one line and wait for an explicit task before changing files."
            assert initial in path.read_text()
            path.write_text(path.read_text().replace(initial, "Identify your role and wait."))
            path.write_text(path.read_text() + "\n# retained option\n[roles.codex]\nmodel='saved-model'\n")
            call("save", revision=created["revision"], draft=draft, fail="manifest changed")
            lead["original"] = "lead"
            reviewer = dict(name="reviewer", prompt="Review work.")
            revised = call("save", project=linked, revision=call("inspect")["revision"],
                           draft=dict(writer="lead", roles=[reviewer, lead]))
            assert [r["name"] for r in revised["roles"]] == ["reviewer", "lead"]
            assert "Identify your role and wait." in path.read_text()
            assert "# retained option" in path.read_text() and "saved-model" in path.read_text()
            board = repo / ".herdr/status.json"
            board.write_text(json.dumps(dict(version=1, updatedBy="lead", updatedAt="2026-01-01",
                                             sessions=[dict(role="lead", state="idle", now="Waiting", next=[])],
                                             owner=dict(urgent=[], beforeMain=[], optional=[]))))
            original = path.read_bytes()
            call("save", revision=revised["revision"], draft=dict(writer="reviewer", roles=[
                dict(reviewer, original="reviewer"), lead]), fail="current board")
            assert original == path.read_bytes()
            board.unlink()
            call("save", revision=revised["revision"], draft=draft)
            supported = path.read_text()
            path.write_text("kind='codex'\n" + supported.replace("[[roles]]", "[[roles]]\nkind='claude'"))
            extended = call("save", revision=call("inspect")["revision"], draft=dict(writer="lead", roles=[lead, reviewer]))
            assert extended["supported"] and all(role["agent"] == "claude" for role in extended["roles"])
            for manifest in ("kind='codex'\n" + supported, "codex_tree=true\nkind='codex'\n" + supported,
                             supported + "\n[memory]\nmode='wiki'\n"):
                path.write_text(manifest)
                inspected = call("inspect", project=linked)
                assert not inspected["supported"]
                call("save", revision=inspected["revision"], draft=draft, fail="only be inspected")
                assert path.read_text() == manifest
            path.write_text(supported)
            token = call("plan")["preview"]
            path.write_text(path.read_text() + "# external edit\n")
            call("start", preview=token, fail="plan changed")
            assert not json.loads(run([hc, "--json", "ls"]))["terminals"]
        seen = None
        for action in ("create", "running"):
            listed = json.loads(run([hc, "--json", "ls"]))["terminals"]
            snapshot = dict(version=1, operation="plan", root=str(repo), space=owner,
                            terminals=[json.loads(run([hc, "--json", "get", t["address"]])) for t in listed])
            plan = json.loads(run([helper, "wooloo-v1"], json.dumps(snapshot).encode()))
            request = json.dumps(dict(snapshot, operation="start", preview=plan["preview"])).encode()
            reply = json.loads(run([helper, "wooloo-v1"], request, dict(env, HC_SOCKET=str(repo / "wrong.sock"))))
            assert reply["actions"] == [{"action": action, "role": "lead"}], reply
            instance, = reply["instances"]
            terminal, = json.loads(run([hc, "--json", "ls"]))["terminals"]
            t = json.loads(run([hc, "--json", "get", terminal["address"]]))
            assert instance["address"] == t["address"]
            assert t["labels"]["wooloo.space"] == owner and t["labels"]["crew.tab"] == "lead"
            assert t["status"]["app"] == "claude-code"
            identity = (t["address"], t["labels"]["crew.core"])
            assert seen is None or seen == identity
            seen = identity
        original = path.read_bytes()
        call("save", revision=call("inspect")["revision"], draft=dict(writer="lead", roles=[
            dict(name="lead", original="lead", prompt="Changed instructions")]), fail="Close the terminal")
        assert original == path.read_bytes()
        other = dict(env, HC_SESSION=f"empty-{uuid4().hex[:8]}")
        run([hc, "server", "start"], environment=other)
        try:
            call("save", environment=other, revision=call("inspect")["revision"], draft=dict(writer="lead", roles=[
                dict(name="lead", original="lead", prompt="Changed from another core")]), fail="Close the terminal for lead in session wc-")
            assert original == path.read_bytes()
        finally:
            run([hc, "server", "stop"], environment=other)
        # A second project with the same basename and lead role shares this core.
        other_repo = repo.parent / owner / repo.name
        run(["git", "init", "-q", other_repo])
        call("save", project=other_repo, draft=dict(writer="lead", roles=[
            dict(name="lead", prompt="Coordinate."), dict(name="reviewer", prompt="Review work.")]))
        call("start", project=other_repo)
        terminals = [json.loads(run([hc, "--json", "get", t["address"]]))
                     for t in json.loads(run([hc, "--json", "ls"]))["terminals"]]
        sender, = [t for t in terminals if t["labels"]["crew.tab"] == "lead" and Path(t["cwd"]) == other_repo]
        sender_env = dict(env, HC_TERMINAL_ID=sender["address"], WOOLOO_CREW_INSTANCE=sender["labels"]["crew.core"])
        route = [helper, "--root", other_repo]
        recipient = json.loads(run([*route, "wooloo-peer", "reviewer"], environment=sender_env))["recipient"]
        submit = [*route, "wooloo-send", "reviewer", recipient["token"]]
        result = json.loads(run(submit, b"Review assignment", sender_env))
        assert result["status"] == "submitted", result
        retry = subprocess.run(submit, input=b"Review assignment", capture_output=True, env=sender_env, timeout=10)
        assert retry.returncode and json.loads(retry.stdout)["status"] == "rateLimited", retry
        receipt = repo.parent / recipient["nativeName"]
        for _ in range(50):
            if receipt.exists() and "Review assignment" in receipt.read_text():
                break
            time.sleep(0.1)
        assert receipt.read_text().count("Review assignment") == 1
        return seen
    finally:
        run([hc, "server", "stop"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    parser.add_argument("hc", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="wc-") as temp:
        base = Path(temp).resolve()
        repo = base / "repo"
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        subprocess.run(["git", "-C", repo, "-c", "user.name=Test", "-c", "user.email=test@example.org",
                        "commit", "-q", "--allow-empty", "-m", "Fixture"], check=True)
        subprocess.run(["git", "-C", repo, "worktree", "add", "-q", "--detach", base / "linked"], check=True)
        claude = base / "claude"
        claude.write_text("""#!/usr/bin/python3
import pathlib, sys
name = sys.argv[sys.argv.index("-n") + 1]
print("\\033]7501;state=idle:app=claude-code\\033\\\\", end="", flush=True)
with (pathlib.Path(__file__).parent / name).open("a") as receipt:
    for line in sys.stdin:
        receipt.write(line)
        receipt.flush()
""")
        claude.chmod(0o755)
        shell = base / "test-shell"
        shell.write_text(f"#!/bin/sh\nexport PATH={shlex.quote(str(base))}:/usr/bin:/bin\nexec /bin/sh -i\n")
        shell.chmod(0o755)
        first, second = [verify_session(args.hc.resolve(), args.helper.resolve(), repo, shell, owner)
                         for owner in ("space-a", "space-b")]
        assert first[1] != second[1]
        print("Two cores, one checkout: each role kept its original terminal and Space.")


if __name__ == "__main__":
    main()
