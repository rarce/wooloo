"""The script of the Mac check writes what wooloo reads, and only for a test project."""
import contextlib
import importlib.util
import io
import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("place", REPO / "scripts/crew-remote-checks/mac/place.py")
place = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(place)


class PlaceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = Path(folder.name).resolve() / "wooloo-crew-check"
        self.project = self.base / "project"
        self.support = self.base / "support"
        self.project.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(self.project)], check=True)
        self.addCleanup(setattr, place, "ALLOWED", place.ALLOWED)
        place.ALLOWED = str(self.base)

    def run_place(self, answer, project=None):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            place.main([str(project or self.project), "box", "helper", "lead", "/home/me/check", str(self.support)], ask=lambda _: answer)
        return out.getvalue()

    def test_the_words_are_the_ones_the_app_asks_with(self):
        source = (REPO / "wooloo/CrewHostsConsent.swift").read_text(encoding="utf-8")
        body = source.split("static func text(machine: String, hub: String) -> String {")[1].split("\n    }\n")[0]
        # One string for each line, and last the newline that joins them.
        *lines, joint = re.findall(r'"((?:[^"\\]|\\.)*)"', body)
        self.assertEqual(joint, "\\n")
        words = "\n".join(lines).replace("\\(machine)", "box").replace("\\(hub)", "lead")
        self.assertEqual(place.consent("box", "lead"), words)

    def test_it_writes_the_placement_and_what_was_accepted(self):
        self.assertIn(place.consent("box", "lead"), self.run_place("box"))
        hosts = json.loads((self.project / ".git/wooloo-crew-hosts.json").read_text(encoding="utf-8"))
        self.assertEqual(hosts, {"format": 1, "machines": {"box": {"role": "helper", "root": "/home/me/check"}}})
        record = self.support / "crew/accepted-remote-hosts" / (place.crew_id(str(self.project)) + ".json")
        self.assertEqual(json.loads(record.read_text(encoding="utf-8")),
                         {"version": 1, "accepted": [{"machine": "box", "hub": "lead", "text": place.consent("box", "lead")}]})
        with self.assertRaises(SystemExit):
            self.run_place("box")

    def test_without_the_name_nothing_is_written(self):
        with self.assertRaises(SystemExit):
            self.run_place("yes")
        self.assertFalse((self.project / ".git/wooloo-crew-hosts.json").exists())
        self.assertFalse(self.support.exists())

    def test_a_project_that_is_not_the_test_one_is_refused(self):
        other = self.base.parent / "mine"
        other.mkdir()
        subprocess.run(["git", "init", "-q", str(other)], check=True)
        with self.assertRaises(SystemExit):
            self.run_place("box", project=other)
        self.assertFalse((other / ".git/wooloo-crew-hosts.json").exists())

    def test_the_crew_id_is_the_apps(self):
        # FNV-1a, as `CrewRoot.fnv64`: of the one byte of "/".
        self.assertEqual(place.crew_id("/"), f"crew-{(0xCBF29CE484222325 ^ 0x2F) * 0x100000001B3 % 2**64:016x}")


if __name__ == "__main__":
    unittest.main()
