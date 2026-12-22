"""What the commands of docs/crew-remote-mac-check.md reach when a person pastes them, also in a window where nothing was loaded.

Each block goes to an interactive shell, whose lines go on after one that failed, with programs that only note how they were called. The window
has a core of its own in its environment, and its folder is a project with a crew.
"""
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
GUIDE = (REPO / "docs/crew-remote-mac-check.md").read_text(encoding="utf-8")
BLOCKS = [re.sub(r"^ {3}", "", body, flags=re.M) if indent else body
          for indent, body in re.findall(r"^( *)```sh\n(.*?)^ *```$", GUIDE, flags=re.M | re.S)]
UNDO = next(block for block in BLOCKS if "worktree remove" in block)
SHELLS = [["bash", "--noprofile", "--norc", "-i"]] + ([["zsh", "-f", "-i"]] if shutil.which("zsh") else [])

NOTE = """#!/bin/sh
printf '%s|%s|%s|%s|%s\\n' "${AT:-here}" "${0##*/}" "${HC_SESSION-}" "${HC_SOCKET-}" "$*" >> "$LOG"
"""
# The other machine: it runs what it is given, with its own core in its environment. Like ssh, it reads its input unless it has -n.
SSH = NOTE + """[ "$1" = -n ] || cat > /dev/null
[ -z "$BOX_OFF" ] || exit 255
for last; do :; done
AT=box HOME=/home/them HC_SESSION=theirs HC_SOCKET=/theirs exec sh -c "$last"
"""


class GuideTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        base = Path(folder.name).resolve()
        self.home, self.mine, self.log, self.bin = base / "home", base / "mine", base / "log", base / "bin"
        mac = self.home / "wooloo-crew-check-src/scripts/crew-remote-checks/mac"
        for path in (mac, self.mine / ".herdr", self.bin):
            path.mkdir(parents=True)
        shutil.copy(REPO / "scripts/crew-remote-checks/mac/session.sh", mac)
        (self.mine / ".herdr/crew.toml").write_text("mine", encoding="utf-8")
        for name in ("hc", "git", "rm", "mkdir", "defaults", "pkill", "open", "xcodebuild", "claude", "launchctl"):
            self.program(self.bin / name, NOTE)
        self.program(self.bin / "ssh", SSH)
        self.program(mac / "place.py", NOTE)

    @staticmethod
    def program(path, text):
        path.write_text(text, encoding="utf-8")
        path.chmod(0o755)

    def paste(self, shell, text, **environment):
        """The calls that the pasted lines made, as (where, program, session, socket, arguments), and what the window shows."""
        self.log.write_text("", encoding="utf-8")
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.home), "LOG": str(self.log), "TERM": "dumb",
               "HC_SESSION": "mine", "HC_SOCKET": "/mine", "BOX_OFF": "", **environment}
        shown = subprocess.run(shell, input=text + "\necho end-$((40 + 2))\n", env=env, cwd=self.mine, text=True, timeout=60,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True).stdout
        # `ssh -t` is a conversation with the other machine: what is pasted after it goes there, so it is the last line of its block.
        if not text.rstrip().splitlines()[-1].startswith("ssh -t "):
            self.assertIn("end-42", shown, "a program took the lines after it")
        self.assertEqual((self.mine / ".herdr/crew.toml").read_text(encoding="utf-8"), "mine")
        self.assertEqual(sorted(os.listdir(self.mine)), [".herdr"])
        return [tuple(line.split("|", 4)) for line in self.log.read_text(encoding="utf-8").splitlines()], shown

    def loaded(self, block, values=True):
        load = next(b for b in BLOCKS if "session.sh" in b).replace("you@build-box", "me@box")
        return load + ("REMOTE=/home/them/p\nHELPER=t1\nHUB=box2/t3\n" if values else "") + block

    def each(self, check):
        for shell in SHELLS:
            for block in BLOCKS:
                with self.subTest(shell=shell[0], block=block):
                    check(shell, block)

    def test_a_block_pasted_into_a_new_window_reaches_nothing_of_yours(self):
        source = f"{self.home}/devel/wooloo", f"{self.home}/wooloo-crew-check-src"

        def check(shell, block):
            for _, program, _, _, words in self.paste(shell, block)[0]:
                if program == "git":
                    self.assertTrue(words.startswith((f"-C {source[0]} fetch", f"-C {source[0]} worktree add", f"-C {source[1]} log")), words)
                elif program == "defaults":
                    self.assertTrue(words.startswith("write dev.wooloo.crew-check "), words)
                else:
                    self.assertIn(program, ("xcodebuild", "launchctl"), words)
        self.each(check)

    def test_a_loaded_window_acts_on_the_test_session_only(self):
        deleted = set()

        def check(shell, block):
            for where, program, session, socket, words in self.paste(shell, self.loaded(block))[0]:
                if program == "hc":
                    self.assertEqual((session, socket), ("wooloo-crew-check", ""), words)
                elif program == "ssh":
                    self.assertRegex(words, "^-[nt] me@box ")
                elif program == "git" and where == "here":
                    self.assertRegex(words, f"^(-C ({self.home}/|/private/tmp/wooloo-crew-check/)|init -q -b main /private/tmp/wooloo-crew-check/)")
                elif program == "rm":
                    deleted.update((where, word) for word in words.split()[1:])
                elif program == "defaults":
                    self.assertIn(" dev.wooloo.crew-check", words)
                elif program == "pkill":
                    self.assertEqual(words, f"-f {self.home}/wooloo-crew-check-src/build/crew-check/Build/Products/Debug/wooloo.app/Contents/MacOS/wooloo")
        self.each(check)
        self.assertEqual(deleted, {("here", "/private/tmp/wooloo-crew-check"), ("here", f"{self.home}/.local/state/herdr-core/wooloo-crew-check"),
                                   ("box", "/home/them/wooloo-crew-check-project"), ("box", "/home/them/.local/state/herdr-core/wooloo-crew-check")})

    def test_a_value_that_was_not_set_stops_its_line(self):
        def check(shell, block):
            if re.search(r"\$\{?(HELPER|HUB|REMOTE)\b", block):
                calls, _ = self.paste(shell, self.loaded(block.replace("HELPER=t1", ""), values=False))
                self.assertEqual([c for c in calls if c[1] in ("ssh", "place.py") or c[4].split(" ")[0] in ("attach", "read")], [])
        self.each(check)

    def test_the_undo_deletes_nothing_until_both_cores_stopped(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                calls, shown = self.paste(shell, self.loaded(UNDO))
                self.assertRegex(shown, r"(?m)^All done$")
                names = [(c[0], c[1], c[4].split(" ")[0]) for c in calls]
                self.assertLess(max(names.index(("here", "hc", "server")), names.index(("box", "hc", "server"))), names.index(("here", "defaults", "delete")))
                calls, shown = self.paste(shell, self.loaded(UNDO), BOX_OFF="1")
                self.assertNotRegex(shown, r"(?m)^All done$")
                self.assertEqual([c for c in calls if c[1] in ("rm", "defaults", "git")], [])

    def test_the_example_address_is_refused_and_loads_nothing(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                load = next(b for b in BLOCKS if "session.sh" in b)
                calls, shown = self.paste(shell, self.loaded("") + load + UNDO)
                self.assertIn("Say how you reach the other machine", shown)
                self.assertEqual(calls, [])

    def test_no_command_names_hc_or_ssh_alone(self):
        code = "\n".join(BLOCKS) + "\n" + "\n".join(re.findall(r"`([^`\n]+)`", GUIDE))
        self.assertEqual([line for line in code.splitlines() if re.search(r"(^|[;&|(]\s*)(hc|ssh)\s", line)
                          and line.strip() not in ("hc --version", "ssh -t \"${BOX:?}\" 'cd ~/wooloo-crew-check-project && claude'")], [])
        self.assertGreater(len(BLOCKS), 15)


if __name__ == "__main__":
    unittest.main()
