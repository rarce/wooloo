#!/usr/bin/env python3
"""Exercise Crew start/retry against two real local cores with a deterministic Claude stand-in."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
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
        request = json.dumps(dict(version=1, operation="start", root=str(repo),
                                  space=owner, terminals=[])).encode()
        seen = None
        for action in ("create", "running"):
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
        (repo / ".herdr").mkdir()
        (repo / ".herdr/crew.toml").write_text(
            'version=1\n[workspace]\nlabel="smoke"\n[board]\ntab="status"\nwriter="lead"\n'
            '[[roles]]\nname="lead"\nprompt="Test recovery."\n')
        claude = base / "claude"
        claude.write_text("#!/bin/sh\nprintf '\\033]7501;state=idle:app=claude-code\\033\\\\'\nexec /bin/sleep 120\n")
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
