import importlib.util
import re
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("crew_fixtures", ROOT / "scripts/crew-fixtures.py")
crew_fixtures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(crew_fixtures)


class NormalizeTests(unittest.TestCase):
    def normalized(self, files, paths=None):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            for name, text in files.items():
                (base / name).write_text(text)
            crew_fixtures.normalize(base, paths or {})
            return {name: (base / name).read_text() for name in files}

    def test_ids_are_numbered_by_first_appearance_across_files(self):
        uuid_a, uuid_b = "847b1962-cdba-48b9-8214-316a49348471", "2db55709-0502-4850-8da8-67a9f227c465"
        out = self.normalized({
            "a.json": f'{{"session": "{uuid_a}", "name": "fx-lead-{uuid_a}"}}',
            "b.json": f'["{uuid_b}", "{uuid_a}", "crew-31a48b67e47c42da", "67822a12a78dcfc2"]',
        })
        self.assertEqual(out["a.json"], '{"session": "{UUID1}", "name": "fx-lead-{UUID1}"}')
        self.assertEqual(out["b.json"], '["{UUID2}", "{UUID1}", "{CREW1}", "{HEX1}"]')

    def test_paths_times_and_message_ids(self):
        out = self.normalized({"r.json": '{"root": "/private/tmp/x/repo/.herdr", "at": "2026-12-14T11:10:52-03:00",'
                                         ' "messageId": "0f2fb21a", "text": "crew message 0f2fb21a [end 0f2fb21a]"}'},
                              {"/private/tmp/x/repo": "{ROOT}"})
        self.assertEqual(out["r.json"], '{"root": "{ROOT}/.herdr", "at": "{TIME}", "messageId": "{MESSAGE1}",'
                                        ' "text": "crew message {MESSAGE1} [end {MESSAGE1}]"}')


class OneOffGoldenTests(unittest.TestCase):
    def test_one_off_goldens_name_the_ported_revision(self):
        """The goldens and the notices name the herdr-crew revision the Swift port follows."""
        notices = (ROOT / "scripts/third-party-notices.py").read_text()
        match = re.search(r"github.com/rarce/herdr-crew/tree/([0-9a-f]{40})", notices)
        self.assertIsNotNone(match, "scripts/third-party-notices.py no longer names the ported herdr-crew revision")
        readme = (ROOT / "woolooTests/Fixtures/CrewBoardOneOff/README.md").read_text()
        self.assertIn(match.group(1), readme,
                      "Regenerate woolooTests/Fixtures/CrewBoardOneOff for the new herdr-crew revision, "
                      "then update its README")


if __name__ == "__main__":
    unittest.main()
