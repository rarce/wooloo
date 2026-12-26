#!/usr/bin/env python3
"""Gate migrated source files in a complete-concurrency xcodebuild test log.

CI must start without cached app build products so each migrated source is compiled.
This checks that precondition and the completed test marker rather than treating an
empty or incremental-build log as evidence of concurrency validation.

xcodebuild names the compiled sources in one of two forms. Per file, each one has a record of its own:

    SwiftCompile normal arm64 /…/A.swift (in target …)

A whole-module compile has a single record, which names every source twice, then its other inputs and outputs:

    SwiftCompile normal arm64 Compiling\\ A.swift,\\ B.swift /…/A.swift /…/B.swift … (in target …)

Both are evidence only in the app's target, for an architecture whose compile command, also in the log, has the
strict setting. A form this does not recognize is no evidence, so its files are reported as not compiled. Neither
is a command's @….SwiftFileList: it says what the module holds, not that anything was compiled.
"""
import argparse
from collections import Counter
from pathlib import Path
import re
import sys

MIGRATED = frozenset({
    "wooloo/BlockingWork.swift",
    "wooloo/RemoteAccessLineBuffer.swift",
    "wooloo/RemoteAccess.swift",
    "wooloo/HerdrRemoteBridge.swift",
    "wooloo/HerdrSnapshotModel.swift",
    "wooloo/WoolooSession.swift",
    "wooloo/HerdrSessionAdapter.swift",
    "wooloo/SessionBackend.swift",
    "wooloo/TUISessionBackend.swift",
    "wooloo/CoreProtocol.swift",
    "wooloo/CoreConnection.swift",
    "wooloo/CoreSessionBackend.swift",
    "wooloo/CoreStructure.swift",
    "wooloo/CoreTerminalPresentation.swift",
})
DIAGNOSTIC = re.compile(r"^(.+?):(\d+)(?::(\d+))?: (warning|error): (.+)$")
# Another target can compile the same file, as wooloo-crew does with CoreProtocol.swift, with other settings.
APP = " (in target 'wooloo' from project 'wooloo')"
COMMAND = re.compile(r"^SwiftDriver(?:\\ Compilation(?:\\ Requirements)?)? wooloo normal (\S+) ")


def words(line):
    """The words of a line in which xcodebuild escaped the spaces within one."""
    return [re.sub(r"\\(.)", r"\1", word) for word in re.findall(r"(?:\\.|[^\s\\])+", line)]


def is_strict(command):
    """Whether a swiftc command checks concurrency completely and reports what it finds."""
    # Xcode 26 writes the setting as an upcoming feature; the compiler also has a flag of its own.
    settings = [f"{before} {word}" if "StrictConcurrency" in word else word
                for before, word in zip(["", *command], command) if re.search("StrictConcurrency|-strict-concurrency", word)]
    complete = {"-enable-upcoming-feature StrictConcurrency", "-strict-concurrency=complete"}
    return bool(settings) and set(settings) <= complete and "-suppress-warnings" not in command


def app_compilation(lines):
    """The app's compile commands and SwiftCompile records, as words, by architecture."""
    commands, records = {}, {}
    arch = None
    for line in lines:
        if line.endswith(APP):
            command = COMMAND.match(line)
            arch = command and command[1]
            record = words(line.removesuffix(APP))
            if arch:
                commands.setdefault(arch, [])
            elif record[:2] == ["SwiftCompile", "normal"] and len(record) > 3:
                records.setdefault(record[2], []).append(record[3:])
        elif not line.strip():
            arch = None
        elif arch and line.startswith("    builtin-S"):
            commands[arch].append(words(line))
    return commands, records


def record_sources(record, whole_module):
    """The sources a SwiftCompile record names, or none if it is not in a known form."""
    if len(record) == 1:
        return record
    # Per file, this form announces a batch, and each of its files has a record of its own.
    if not whole_module or not record[0].startswith("Compiling "):
        return []
    names = record[0].removeprefix("Compiling ").split(", ")
    sources, others = record[1:len(names) + 1], record[len(names) + 1:]
    known = [Path(source).name for source in sources] == names and not any(other.endswith(".swift") for other in others)
    return sources if known else []


def relative_source(raw, root):
    path = Path(raw)
    if not path.is_absolute():
        path = root / path
    try:
        return path.resolve().relative_to(root).as_posix()
    except ValueError:
        return None


def audit(text, root):
    root = Path(root).resolve()
    diagnostics = set()
    lines = text.splitlines()
    for line in lines:
        match = DIAGNOSTIC.match(line)
        if match:
            raw, row, column, severity, message = match.groups()
            path = relative_source(raw, root)
            if path is not None:
                diagnostics.add((path, int(row), int(column or 0), severity, message))
    failures = []
    if not text.strip():
        failures.append("The compiler log is empty; no concurrency validation was performed.")
    if "** TEST SUCCEEDED **" not in lines:
        failures.append("The compiler log has no completed successful test run.")
    if not re.search(r"^\s*SWIFT_STRICT_CONCURRENCY\s*=\s*complete\s*$", text, re.MULTILINE):
        failures.append("The compiler log does not confirm SWIFT_STRICT_CONCURRENCY=complete.")
    commands, records = app_compilation(lines)
    if not commands:
        failures.append("The compiler log has no compile command for the app."
                        " Run CI without cached app build products.")
    # Every architecture that was built needs its own evidence: conditional code differs between them.
    for arch in sorted(commands.keys() | records.keys()):
        found = commands.get(arch, [])
        if not found or not all(is_strict(command) for command in found):
            failures.append(f"The app's {arch} compile commands do not all check concurrency completely.")
        whole_module = bool(found) and all("-whole-module-optimization" in command for command in found)
        compiled = {relative_source(source, root) for record in records.get(arch, [])
                    for source in record_sources(record, whole_module)}
        missing = sorted(MIGRATED - compiled)
        if missing:
            failures.append(f"No {arch} compilation evidence for: " + ", ".join(missing)
                            + ". Run CI without cached app build products.")
    guarded = sorted(item for item in diagnostics if item[0] in MIGRATED)
    if guarded:
        failures.append(f"Migrated files have {len(guarded)} compiler warning(s)/error(s).")
    return sorted(diagnostics), guarded, failures


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args(argv)
    try:
        text = args.log.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        print(f"Concurrency audit failed: cannot read {args.log}: {error}", file=sys.stderr)
        return 1
    diagnostics, guarded, failures = audit(text, args.root)
    print(f"Complete-concurrency audit: {len(diagnostics)} distinct repository diagnostics.")
    for (path, severity), count in sorted(Counter((d[0], d[3]) for d in diagnostics).items()):
        print(f"  {path}: {count} {severity}(s)")
    for path, row, column, severity, message in guarded:
        print(f"{path}:{row}:{column}: {severity}: {message}", file=sys.stderr)
    for failure in failures:
        print(f"Concurrency audit failed: {failure}", file=sys.stderr)
    if not failures:
        print("Migrated-file gate passed: " + ", ".join(sorted(MIGRATED)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
