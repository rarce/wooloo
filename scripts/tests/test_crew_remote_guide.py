"""What the commands of docs/crew-remote-mac-check.md reach when a person pastes them, also in a window where nothing was loaded.

The script goes to an interactive shell, whose lines go on after one that failed, with programs that only note how they were called. The window has a
core of its own in its environment. The whole script was also run against two real cores in Docker (scripts/crew-remote-checks/README.md).
"""
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
GUIDE = (REPO / "docs/crew-remote-mac-check.md").read_text(encoding="utf-8")
SCRIPT = (REPO / "scripts/crew-remote-checks/mac/checks.sh").read_text(encoding="utf-8")
BLOCKS = [re.sub(r"^ {2}", "", body, flags=re.M) if indent else body
          for indent, body in re.findall(r"^( *)```sh\n(.*?)^ *```$", GUIDE, flags=re.M | re.S)]
SHELLS = [["bash", "--noprofile", "--norc", "-i"]] + ([["zsh", "-f", "-i"]] if shutil.which("zsh") else [])
COMMANDS = {"prepare", "app", "again", "trust", "machines", "folders", "line", "cut_after_exit", "swap", "reach", "forge", "keep", "H", "B", "access",
            "cut_access", "cleanup"}

NOTE = """#!/bin/sh
printf '%s|%s|%s|%s|%s\\n' "${AT:-here}" "${0##*/}" "${HC_SESSION-}" "${HC_SOCKET-}" "$(echo "$*" | tr '\\n' ' ')" >> "$LOG"
"""
# A core with one terminal; `$ACCESS` is what it lists of those that a machine can reach.
HC = NOTE + """[ -z "${CORE_FAILS-}" ] || exit 1
case "$*" in
*"--label crew.remote=1"*) printf '{"terminals":[%s]}' "$ACCESS";;
*"machine ls --json"*) printf '{"machines":[{"name":"build-box","id":"one"},{"name":"studio","id":"%s"},{"name":"old-box"}]}' "${STUDIO:-two}";;
*"ls --all --json"*) echo '{"terminals":[{"address":"t7"},{"address":"build-box/t8"}]}';;
*"--json get studio/t9"*) echo x >> "$LOG.gets"; n=$(wc -l < "$LOG.gets")
    case $((n)) in 3 | 4) echo '{"foreground":{"argv":["claude","-n","dev"]}}';; 5) exit 1;; *) echo '{"foreground":{"argv":["-zsh"]}}';; esac;;
*"--json get"*) echo '{"parent":"me/t1"}';;
esac
"""
# The other machine: it runs what it is given, with its own core in its environment. Like ssh, it reads its input unless it has -n.
SSH = NOTE + """[ "$1" = -n ] || cat > /dev/null
[ -z "$BOX_OFF" ] || exit 255
for last; do :; done
AT=box HOME=$BOX HC_SESSION=theirs HC_SOCKET=/theirs exec sh -c "$last"
"""


class GuideTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        base = Path(folder.name).resolve()
        self.home, self.box, self.mine, self.log, self.bin = base / "home", base / "box", base / "mine", base / "log", base / "bin"
        self.source = self.home / "wooloo-crew-check-src"
        mac = self.source / "scripts/crew-remote-checks/mac"
        for path in (mac, self.mine / ".herdr", self.bin, self.box):
            path.mkdir(parents=True)
        (mac / "checks.sh").write_text(SCRIPT, encoding="utf-8")
        (self.mine / ".herdr/crew.toml").write_text("mine", encoding="utf-8")
        for name in ("git", "defaults", "open", "xcodebuild", "claude"):
            self.program(self.bin / name, NOTE)
        self.program(self.bin / "pgrep", '#!/bin/sh\n[ -n "${APP_RUNS-}" ]\n')
        self.program(self.bin / "hc", HC)
        self.program(self.bin / "ssh", SSH)

    @staticmethod
    def program(path, text):
        path.write_text(text, encoding="utf-8")
        path.chmod(0o755)

    def paste(self, shell, text, loads=True, **environment):
        """The calls that the pasted lines made, as (where, program, session, socket, arguments), and what the window shows."""
        self.log.write_text("", encoding="utf-8")
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.home), "BOX": str(self.box), "LOG": str(self.log), "TERM": "dumb",
               "HC_SESSION": "mine", "HC_SOCKET": "/mine", "BOX_OFF": "", "ACCESS": "", **environment}
        load = ". ~/wooloo-crew-check-src/scripts/crew-remote-checks/mac/checks.sh\n" if loads else ""
        shown = subprocess.run(shell, input=load + text + "\necho end-$((40 + 2))\n", env=env, cwd=self.mine, text=True, timeout=60,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True).stdout
        self.assertIn("end-42", shown, "a program took the lines after it")
        self.assertEqual((self.mine / ".herdr/crew.toml").read_text(encoding="utf-8"), "mine")
        return [tuple(line.rstrip().split("|", 4)) for line in self.log.read_text(encoding="utf-8").splitlines()], shown

    def prepared(self, shell):
        """The folders and sessions as `prepare` and `machines` leave them."""
        for path in (self.home / "wooloo-crew-check", self.home / ".local/state/herdr-core", self.box / "wooloo-crew-check", self.box / ".local/state/herdr-core"):
            shutil.rmtree(path, ignore_errors=True)
        _, shown = self.paste(shell, "prepare me@box")
        self.assertRegex(shown, r"READY\. The test app")
        (self.home / ".local/state/herdr-core/wooloo-crew-check").mkdir(parents=True)
        for name in ("1", "2", "mine"):
            (self.box / f".local/state/herdr-core/wooloo-crew-{name}").mkdir(parents=True, exist_ok=True)

    def folders(self):
        return {str(p.relative_to(p.parents[len(p.relative_to(root).parts) - 1])) for root in (self.home, self.box) for p in root.rglob("wooloo-crew*")
                if ".git" not in p.parts}

    def test_a_block_pasted_into_a_new_window_reaches_nothing_of_yours(self):
        for shell in SHELLS:
            for block in BLOCKS:
                with self.subTest(shell=shell[0], block=block):
                    for _, program, _, _, words in self.paste(shell, block, loads=False)[0]:
                        self.assertIn(program, ("git", "ssh", "xcodebuild", "defaults", "open", "hc"))
                        if program == "defaults":
                            self.assertIn(" dev.wooloo.crew-check", words)
                    shutil.rmtree(self.home / "wooloo-crew-check", ignore_errors=True)
                    shutil.rmtree(self.box / "wooloo-crew-check", ignore_errors=True)

    def test_reading_the_script_runs_nothing(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.assertEqual(self.paste(shell, "")[0], [])

    def test_every_command_acts_on_the_test_sessions_only(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.prepared(shell)
                calls, shown = self.paste(shell, "machines\nfolders\nagain\nH ls\nB studio ls\nreach build-box/t8\nforge build-box/t8 \"it's \\$HOME\"\nkeep one t7\n"
                                                 "line build-box off\nline build-box hang\nline build-box on\naccess\ncut_access\ncleanup\n")
                self.assertRegex(shown, r"DONE\.\n")
                for where, program, session, socket, words in calls:
                    if program == "hc":
                        self.assertEqual(socket, "", words)
                        self.assertIn(session, ("wooloo-crew-check",) if where == "here" else ("wooloo-crew-1", "wooloo-crew-2"), words)
                    elif program == "ssh":
                        self.assertRegex(words, r"^-n -o BatchMode=yes -o ConnectTimeout=10 me@box ")
                    elif program == "defaults":
                        self.assertIn(" dev.wooloo.crew-check", words)
                self.assertIn(("box", "hc", "wooloo-crew-1", "", "send me/t1 it's $HOME"), calls)

    def test_two_names_of_one_core_are_refused(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.prepared(shell)
                self.assertNotIn("STOP", self.paste(shell, "machines")[1])
                self.assertRegex(self.paste(shell, "machines", STUDIO="one")[1], "STOP: .*two ids")

    def test_the_cleanup_removes_what_was_made_and_only_that(self):
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.prepared(shell)
                calls, shown = self.paste(shell, "cleanup")
                self.assertRegex(shown, r"DONE\.\n")
                self.assertFalse((self.home / "wooloo-crew-check").exists())
                self.assertFalse((self.box / "wooloo-crew-check").exists())
                self.assertEqual([p.name for p in (self.box / ".local/state/herdr-core").iterdir()], ["wooloo-crew-mine"])
                self.assertEqual(list((self.home / ".local/state/herdr-core").iterdir()), [])
                order = [(c[0], c[2], c[4]) for c in calls if c[1] == "hc"]
                self.assertLess(order.index(("here", "wooloo-crew-check", "machine rm build-box")), order.index(("box", "wooloo-crew-1", "server stop")),
                                "its line would start the core there again")
                self.assertNotIn(("here", "wooloo-crew-check", "kill build-box/t8"), order, "each core ends its own")

    def test_the_cleanup_keeps_what_was_written_on_the_list(self):
        self.program(self.bin / "git", NOTE + 'case "$*" in *"diff --quiet"*) exit 1;; esac\n')
        (self.source / "docs").mkdir()
        (self.source / "docs/crew-remote-mac-check.md").write_text("- [x] seen", encoding="utf-8")
        results = self.home / "wooloo-crew-check-results"
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.prepared(shell)
                calls, _ = self.paste(shell, "cleanup")
                self.assertEqual((results / "crew-remote-mac-check.md").read_text(encoding="utf-8"), "- [x] seen")
                self.assertTrue(any(c[1] == "git" and c[4].startswith("worktree remove") for c in calls))
                shutil.rmtree(results)
                self.prepared(shell)
                results.write_text("in the way", encoding="utf-8")
                calls, shown = self.paste(shell, "cleanup")
                self.assertIn("can't be saved", shown)
                self.assertFalse(any(c[1] == "git" and c[4].startswith("worktree remove") for c in calls))
                results.unlink()

    def test_the_line_is_cut_only_once_claude_was_there_and_exited(self):
        """The machine says: a shell, a shell, Claude, Claude, nothing, a shell."""
        for shell in SHELLS:
            with self.subTest(shell=shell[0]):
                self.prepared(shell)
                gets = Path(str(self.log) + ".gets")
                gets.unlink(missing_ok=True)
                self.assertIn("studio: off", self.paste(shell, "cut_after_exit studio/t9")[1])
                self.assertEqual(len(gets.read_text().splitlines()), 6)

    def test_the_cleanup_refuses(self):
        cases = {
            "an access is open": ({"ACCESS": '{"address":"t3"}'}, "can still reach t3 of"),
            "the core can't say": ({"CORE_FAILS": "1"}, "can't say which terminals"),
            "the app runs": ({"APP_RUNS": "1"}, "quit the test app"),
            "the other machine is off": ({"BOX_OFF": "1"}, "does not answer"),
        }
        for shell in SHELLS:
            for name, (environment, why) in cases.items():
                with self.subTest(shell=shell[0], case=name):
                    self.prepared(shell)
                    before = self.folders()
                    calls, shown = self.paste(shell, "cleanup", **environment)
                    self.assertRegex(shown, "STOP: .*" + why)
                    self.assertNotRegex(shown, r"DONE\.\n")
                    self.assertEqual(self.folders(), before)
                    self.assertEqual([c for c in calls if re.search(r"\b(rm|kill|stop|remove|delete)\b", c[4]) and c[1] != "ssh"], [])

    def test_prepare_refuses_and_leaves_nothing(self):
        for shell in SHELLS:
            for text, environment, why in (("prepare", {}, "say how you reach"), ("prepare -v", {}, "say how you reach"),
                                           ("prepare me@box", {"BOX_OFF": "1"}, "without typing a password"), ("prepare me@box", {"APP_RUNS": "1"}, "quit the test app")):
                with self.subTest(shell=shell[0], text=text, why=why):
                    _, shown = self.paste(shell, text, **environment)
                    self.assertRegex(shown, "STOP: .*" + why)
                    self.assertFalse((self.home / "wooloo-crew-check").exists())
            for there in ("wooloo-crew-check", ".local/state/herdr-core/wooloo-crew-1"):
                with self.subTest(shell=shell[0], there=there):
                    (self.box / there).mkdir(parents=True)
                    _, shown = self.paste(shell, "prepare me@box")
                    self.assertRegex(shown, "STOP: .*not from this preparation")
                    self.assertTrue((self.box / there).exists())
                    shutil.rmtree(self.box / there)

    def test_a_folder_that_is_not_from_the_checks_is_never_deleted(self):
        yours = self.home / "wooloo-crew-check/yours"
        yours.parent.mkdir()
        yours.write_text("mine", encoding="utf-8")
        for shell in SHELLS:
            for command in ("prepare me@box", "cleanup"):
                with self.subTest(shell=shell[0], command=command):
                    self.assertRegex(self.paste(shell, command)[1], "STOP: .*it is not from these checks")
                    self.assertEqual(yours.read_text(encoding="utf-8"), "mine")

    def test_the_line_script_reaches_the_machine_only_while_it_is_on(self):
        self.prepared(SHELLS[0])
        line = self.home / "wooloo-crew-check/line"
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "LOG": str(self.log), "BOX": str(self.box), "BOX_OFF": ""}
        run = lambda: subprocess.run([str(line), "studio", "echo $((1 + 1))"], env=env, text=True, capture_output=True, stdin=subprocess.DEVNULL, timeout=20)
        self.assertEqual(run().stdout, "2\n")
        self.paste(SHELLS[0], "line studio off")
        self.assertEqual((run().returncode, run().stdout), (255, ""))
        self.paste(SHELLS[0], "line studio on")
        self.assertEqual(run().stdout, "2\n")

    def test_the_list_names_commands_that_exist(self):
        for name in COMMANDS:
            self.assertRegex(SCRIPT, rf"(?m)^{name}\(\)")
        first = {code.split()[0] for code in re.findall(r"`([^`\n]+)`", GUIDE) if re.match(r"[A-Za-z_]+( |$)", code)}
        self.assertLessEqual({"machines", "folders", "line", "keep", "swap", "reach", "forge", "trust", "access", "cut_access", "cleanup", "cut_after_exit"}, first)
        # `hc` alone is said for its version only: any other would reach the person's own core.
        self.assertEqual({c for c in re.findall(r"`(hc [^`\n]+)`", GUIDE)}, {"hc --version"})


if __name__ == "__main__":
    unittest.main()
