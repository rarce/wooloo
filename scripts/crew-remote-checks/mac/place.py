#!/usr/bin/env python3
"""Places one role of a TEST crew on another machine, by hand, while wooloo has no screen for it (docs/crew-remote-mac-check.md).

  scripts/crew-remote-checks/mac/place.py PROJECT MACHINE ROLE LEAD REMOTE_ROOT SUPPORT

It shows what the machine gets access to and asks you to type the machine's name. Then it writes two files: where the role
runs (`wooloo-crew-hosts.json` in the project's Git directory) and that you accepted the access (below SUPPORT, the
WOOLOO_RUNTIME_ROOT of the test app). It refuses a project or a support directory outside /private/tmp/wooloo-crew-check*,
so that it can't touch a real crew, and it replaces no file.
"""
import json
import os
import subprocess
import sys

ALLOWED = "/private/tmp/wooloo-crew-check"


def consent(machine, hub):
    """The words of `CrewHostsConsent.text`; a test compares them. The start asks again in any case: the app keeps an answer with the machine's id."""
    return "\n".join((
        f"Any program of your account on {machine} can type into {hub}’s terminal and read it, as if it were you.",
        "They can read its screen, its scrollback and its record: the command line, with the conversation’s id.",
        f"The access stays when herdr-core restarts, and when {hub}’s agent restarts in the same terminal. Removing {machine} only suspends it.",
        f"It ends only when {hub}’s terminal is replaced by a new one, which the Revoke button does, or when you close {hub}’s tab, "
        "which deletes its record.",
    ))


def crew_id(root):
    """`CrewRoot.crewID`: FNV-1a of the project's physical path."""
    value = 0xCBF29CE484222325
    for byte in os.path.realpath(root).encode():
        value = (value ^ byte) * 0x100000001B3 % 2**64
    return f"crew-{value:016x}"


def allowed(path):
    """Whether `path` is the test directory, one beside it with a longer name, or inside one of them."""
    return os.path.realpath(path).startswith(ALLOWED)


def write(path, value):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
        json.dump(value, file, ensure_ascii=False, sort_keys=True)
    print("wrote", path)


def main(arguments, ask=input):
    if len(arguments) != 6:
        sys.exit(__doc__)
    project, machine, role, lead, remote, support = arguments
    for path in (project, support):
        if not allowed(path):
            sys.exit(f"{path} is not below {ALLOWED}*: this is for the test project only")
    if not remote.startswith("/"):
        sys.exit("REMOTE_ROOT must be the whole path on the machine")
    git = subprocess.run(["git", "-C", project, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                         check=True, capture_output=True, text=True).stdout.strip()
    files = [os.path.join(git, "wooloo-crew-hosts.json"),
             os.path.join(support, "crew/accepted-remote-hosts", crew_id(project) + ".json")]
    for path in files:
        if os.path.lexists(path):
            sys.exit(f"{path} is there already: remove it first")
    text = consent(machine, lead)
    print(text)
    if ask(f"\nType {machine} to accept this for the test crew: ").strip() != machine:
        sys.exit("Nothing was written.")
    write(files[0], {"format": 1, "machines": {machine: {"role": role, "root": remote}}})
    write(files[1], {"version": 1, "accepted": [{"machine": machine, "hub": lead, "text": text}]})


if __name__ == "__main__":
    main(sys.argv[1:])
