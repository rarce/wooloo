#!/usr/bin/env python3
"""Choose which unit tests each macOS job runs.

scripts/ci-quick-tests.txt names the slow tests, which only the full verification runs, and the classes the
strict job of the quick check takes. Its plain job runs everything the file does not name, so a new or renamed
test always runs.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
LIST = ROOT / "scripts/ci-quick-tests.txt"
TARGET = "woolooTests"
# Compared locally only, since their rendering depends on the macOS version and fonts.
SNAPSHOTS = ("ViewSnapshotTests", "TerminalRenderingTests/testSnapshotsMatch")
RESULT = re.compile(r"Test [Cc]ase '(\w+)\.(\w+)\(\)' (?:passed|failed)(?: on '[^']*')? \(([\d.]+) seconds\)")
# A class or extension at the start of its line, not one inside another; or a test, which is of the one before it.
DECLARATION = re.compile(r"^(?:@?\w+(?:\(\w+\))?\s+)*?(?:class|extension)\s+(\w+)|\bfunc\s+(test\w*)\s*\(", re.M)


def parse(text):
    """The strict job's classes and the slow tests, or ValueError for a line it does not understand."""
    strict, slow = [], []
    for number, line in enumerate(text.splitlines(), 1):
        words = line.split("#", 1)[0].split()
        if not words:
            continue
        if len(words) == 2 and words[0] == "strict" and re.fullmatch(r"\w+", words[1]):
            strict.append(words[1])
        elif len(words) == 3 and words[0] == "slow" and re.fullmatch(r"\w+/test\w*", words[1]) \
                and re.fullmatch(r"\d+(\.\d+)?", words[2]):
            slow.append(words[1])
        else:
            raise ValueError(f"line {number} is neither 'strict Class' nor 'slow Class/test seconds': {line}")
    if len(set(strict)) != len(strict) or len(set(slow)) != len(slow):
        raise ValueError("a name is listed twice")
    if not strict:
        # Without -only-testing the strict job would run every test, and the plain job too.
        raise ValueError("no class is given to the strict job")
    return strict, slow


def arguments(job, strict, slow):
    if job == "full":
        return [f"-skip-testing:{TARGET}/{name}" for name in SNAPSHOTS]
    skip = [f"-skip-testing:{TARGET}/{name}" for name in (*SNAPSHOTS, *slow)]
    if job == "strict":
        return [f"-only-testing:{TARGET}/{name}" for name in strict] + skip
    return skip + [f"-skip-testing:{TARGET}/{name}" for name in strict]


def declared(sources):
    """The tests that each class of the sources declares."""
    methods = defaultdict(set)
    for text in sources:
        owner = None
        for name, method in DECLARATION.findall(text):
            if name:
                owner = name
            methods[owner] |= {method} - {""}
    return methods


def missing(strict, slow, sources):
    """Listed names that no test source declares any more."""
    methods = declared(sources)
    return [name for name in strict if name not in methods] + [
        name for name in slow if name.split("/")[1] not in methods.get(name.split("/")[0], ())]


def times(logs):
    """The mean seconds of each test over the logs that have it."""
    seen = defaultdict(list)
    for text in logs:
        for name, method, seconds in RESULT.findall(text):
            seen[f"{name}/{method}"].append(float(seconds))
    return {name: sum(values) / len(values) for name, values in seen.items()}


def current(mean, sources):
    """The times under the names of now: a test that moved to another class keeps its time, and one that is gone has none."""
    methods = declared(sources)
    found = {}
    for name, seconds in mean.items():
        owner, method = name.split("/")
        now = [owner] if method in methods.get(owner, ()) else [other for other in methods if method in methods[other]]
        if len(now) == 1:
            found[f"{now[0]}/{method}"] = seconds
    return found


def choose(mean, cut, share):
    """The slow tests, and whole classes for the strict job that hold about `share` of the time left."""
    slow = {name: seconds for name, seconds in mean.items() if seconds >= cut}
    classes = defaultdict(float)
    for name, seconds in mean.items():
        if name not in slow and name not in SNAPSHOTS and name.split("/")[0] not in SNAPSHOTS:
            classes[name.split("/")[0]] += seconds
    goal, taken, strict = share * sum(classes.values()), 0.0, []
    for name, seconds in sorted(classes.items(), key=lambda item: (-item[1], item[0])):
        if taken + seconds <= goal:
            strict.append(name)
            taken += seconds
    return sorted(strict), slow


def render(cut, strict, slow):
    lines = [
        "# Which tests the quick check (.github/workflows/ci.yml) leaves out or gives to its strict job.",
        f"# Written by scripts/ci_tests.py update --cut {cut:g} from the logs of full runs; do not edit by hand.",
        "# The plain job runs every test not named here. `slow` tests run only in full.yml.",
        "", *(f"strict {name}" for name in strict), "",
        *(f"slow {name} {seconds:.1f}" for name, seconds in sorted(slow.items())),
    ]
    return "\n".join(lines) + "\n"


def failures(results):
    """One line for each failure in `xcresulttool get test-results tests`: the test, then file, line and message."""
    found = []

    def walk(node, test):
        if node.get("nodeType") == "Test Case":
            # A skipped test gives its reason as a failure message too.
            if node.get("result") == "Skipped":
                return
            test = node.get("nodeIdentifier") or node.get("name", "?")
        if node.get("nodeType") == "Failure Message":
            found.append(f"{test}: {node.get('name', '')}")
        for child in node.get("children", []):
            walk(child, test)

    for node in json.loads(results).get("testNodes", []):
        walk(node, "?")
    return found


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("arguments", help="print one job's xcodebuild arguments").add_argument(
        "job", choices=("plain", "strict", "full"))
    commands.add_parser("failures", help="read a result bundle's tests and print where and why each failed")
    update = commands.add_parser("update", help="rewrite the list from the logs of full runs")
    update.add_argument("logs", type=Path, nargs="+")
    update.add_argument("--cut", type=float, required=True, help="seconds from which a test is slow")
    update.add_argument("--share", type=float, default=0.5, help="part of the time given to the strict job, whose build takes about as long")
    args = parser.parse_args(argv)
    try:
        if args.command == "arguments":
            # The full run must not depend on the list, whatever it says.
            lists = ([], []) if args.job == "full" else parse(LIST.read_text(encoding="utf-8"))
            print("\n".join(arguments(args.job, *lists)))
            return 0
        if args.command == "failures":
            for line in failures(sys.stdin.read()):
                # One annotation each on the run's page; GitHub ends one at a newline.
                print("::error::" + line.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))
            return 0
        mean = current(times(path.read_text(encoding="utf-8", errors="replace") for path in args.logs),
                       [path.read_text(encoding="utf-8") for path in (ROOT / TARGET).glob("**/*.swift")])
        if not mean:
            raise ValueError("the logs have no test results")
        strict, slow = choose(mean, args.cut, args.share)
        LIST.write_text(render(args.cut, strict, slow), encoding="utf-8")
        kept = sum(seconds for name, seconds in mean.items() if name not in slow)
        print(f"{len(mean)} tests, {sum(mean.values()):.0f} s; {len(slow)} slow; {kept:.0f} s left, "
              f"{len(strict)} classes for the strict job")
        return 0
    except (OSError, ValueError) as error:
        print(f"Quick test list: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
