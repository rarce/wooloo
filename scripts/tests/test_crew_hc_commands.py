"""No text of the app gives an `hc` command without its session: a person who runs it in a Terminal window would reach another core."""
import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
COMMAND = re.compile(r"\bhc (?:-\S+ )*(?:attach|get|kill|ls|machine|read|rm|run|send|server|update)\b")
# What wooloo itself runs on a machine, and what a remote role runs inside a terminal of its core, which has its session in the environment.
NOT_FOR_A_PERSON = {
    ("CrewLauncherRun.swift", 'CrewMachines.posix("hc --json get '),
    ("CrewMachines.swift", 'posix("hc --json ls '),
    ("CrewRemotePrompt.swift", "To message it, run: hc get "),
}
# Which core is unknown there, or it is the machine's own.
NO_SESSION = {("CoreProtocol.swift", "Run `hc update`"), ("CrewRemotePlan.swift", "Update it there with `hc update`")}


def named_alone(name, text):
    """The lines of a Swift file, without its comments, that write an `hc` command out."""
    return [line.strip() for line in text.splitlines()
            if not line.lstrip().startswith("//") and COMMAND.search(line)
            and not any(name == file and words in line for file, words in NOT_FOR_A_PERSON | NO_SESSION)]


class HcCommandTests(unittest.TestCase):
    def test_no_text_names_hc_without_its_session(self):
        files = [path for folder in ("wooloo", "wooloo-crew") for path in sorted((REPO / folder).rglob("*.swift"))]
        self.assertGreater(len(files), 100)
        found = {path.name: lines for path in files if (lines := named_alone(path.name, path.read_text(encoding="utf-8")))}
        self.assertEqual(found, {}, "make it with CrewMachines.advised(_:session:)")

    def test_the_exceptions_are_still_there(self):
        for file, words in NOT_FOR_A_PERSON | NO_SESSION:
            self.assertIn(words, (REPO / "wooloo" / file).read_text(encoding="utf-8"))

    def test_it_sees_one(self):
        self.assertEqual(len(named_alone("A.swift", '/// `hc ls` here\nlet a = "`hc machine rm \\(b)`"\nlet c = CrewMachines.advised("ls", session: s)')), 1)


if __name__ == "__main__":
    unittest.main()
