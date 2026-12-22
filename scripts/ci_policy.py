#!/usr/bin/env python3
"""Classify PR changes, enforce the required CI check, and judge the full verification."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys


SHA = re.compile(r"[0-9a-f]{40}")


def docs_only(paths):
    # Unknown paths run the check. In particular, Markdown inside Vendor or the app is
    # not exempt, and scripts/workflows/resources are never classified as docs.
    # No test or build step reads docs/ or openspec/.
    return bool(paths) and all(
        re.fullmatch(r"[^/]+\.md", path) is not None
        or (path.split("/")[0] in {"docs", "openspec", "site"} and "/" in path
            and all(part not in {"", ".", ".."} for part in path.split("/")))
        for path in paths
    )


def requires_tests(event, base, head, root):
    if event != "pull_request":
        return True
    try:
        if not SHA.fullmatch(base) or not SHA.fullmatch(head):
            raise ValueError("Missing or invalid PR commit SHA")
        ancestor = subprocess.run(
            ["git", "merge-base", base, head], cwd=root, check=True,
            capture_output=True, text=True, timeout=60,
        ).stdout.strip()
        if not SHA.fullmatch(ancestor):
            raise ValueError("Invalid merge base")
        diff = subprocess.run(
            ["git", "diff", "--no-renames", "--name-only", "-z", ancestor, head, "--"],
            cwd=root, check=True, capture_output=True, timeout=60,
        ).stdout
        if not diff or not diff.endswith(b"\0"):
            raise ValueError("Empty or incomplete changed-file list")
        return not docs_only(diff[:-1].decode("utf-8").split("\0"))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Cannot safely classify the PR; running the macOS check: {error}", file=sys.stderr)
        return True


def ci_succeeded(event, changes_result, run_tests, plain_result, strict_result):
    if changes_result != "success":
        return False
    results = {plain_result, strict_result}
    if run_tests == "true":
        return results == {"success"}
    return event == "pull_request" and run_tests == "false" and results == {"skipped"}


def full_succeeded(results):
    # Skipped, cancelled or missing parts are not evidence.
    return bool(results) and all(result == "success" for result in results)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("changes", "result", "full"))
    args = parser.parse_args(argv)
    env = os.environ
    try:
        if args.command == "changes":
            run = requires_tests(
                env.get("GITHUB_EVENT_NAME", ""), env.get("PR_BASE_SHA", ""),
                env.get("PR_HEAD_SHA", ""), Path.cwd(),
            )
            value = "true" if run else "false"
            with Path(env["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
                output.write(f"run_tests={value}\n")
            print("Run the macOS check." if run else "PR changes only documentation or the site; macOS omitted.")
            return 0
        if args.command == "result":
            if ci_succeeded(env.get("GITHUB_EVENT_NAME", ""), env.get("CHANGES_RESULT", ""),
                            env.get("RUN_TESTS", ""), env.get("PLAIN_RESULT", ""), env.get("STRICT_RESULT", "")):
                print("CI passed (quick check or explicitly permitted documentation-only PR).")
                return 0
            print("CI failed: classification or a required macOS job did not complete as expected.", file=sys.stderr)
            return 1
        if full_succeeded([env.get("TESTS_RESULT", ""), env.get("PLAIN_RESULT", "")]):
            print("The full verification passed.")
            return 0
        print("The full verification failed: a part did not complete successfully.", file=sys.stderr)
        return 1
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"CI policy failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
