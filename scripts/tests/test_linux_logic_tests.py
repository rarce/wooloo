import contextlib
import io
from pathlib import Path
import sys
import tempfile
import textwrap
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import linux_logic_tests as linux
import linux_logic_plan as real_plan
from linux_logic_plan import Patch


def plan(**changes):
    empty = dict(AVAILABLE={"Foundation", "Darwin"}, FRAMEWORKS={"SwiftUI"}, APP_PATCHES=[], APP_EXCLUDED={}, APP_EXTRACTED={},
                 TEST_PATCHES=[], TEST_FILES_EXCLUDED={}, TEST_EXTRACTED={}, TESTS_EXCLUDED={})
    return SimpleNamespace(**{**empty, **changes})


MODEL = "import Foundation\nstruct Model { let a = 1 }\n"
VIEW = textwrap.dedent("""\
    import SwiftUI

    /// Kept.
    struct Kept: Equatable {
        func one() {
        }
    }

    struct KeptOther {}
    """)
TESTS = textwrap.dedent("""\
    import XCTest
    @testable import wooloo

    final class ModelTests: XCTestCase {
        func testOne() {
            if true {
            }
        }

        /// About two.
        @MainActor func testTwo() async throws {
        }

        private func testHelper(_ x: Int) {}
    #if os(macOS)
        func testMac() {
        }
    #endif
    }
    """)


def generate(app=None, tests=None, stand_ins=None, **changes):
    return linux.generate(plan(**changes), {"Model.swift": MODEL} if app is None else app,
                          {"ModelTests.swift": TESTS} if tests is None else tests, stand_ins or {}, "/tmp/x")


class GenerateTests(unittest.TestCase):
    def fails(self, message, **arguments):
        with self.assertRaises(linux.PlanError) as caught:
            generate(**arguments)
        self.assertIn(message, str(caught.exception))

    def test_sources_and_stand_ins_get_their_place(self):
        made = generate(stand_ins={"app/A.swift": "a", "os/os.swift": "b"})
        self.assertEqual(made.files["wooloo/Model.swift"], MODEL)
        self.assertEqual(made.files["wooloo/StandIn-A.swift"], "a")
        self.assertEqual(made.files["modules/os/os.swift"], "b")
        self.assertIn("woolooTests/ModelTests.swift", made.files)

    def test_a_source_that_imports_a_framework_is_left_out_with_the_reason(self):
        made = generate(app={"Model.swift": MODEL, "View.swift": VIEW})
        self.assertNotIn("wooloo/View.swift", made.files)
        self.assertEqual(made.left_out_files, {"wooloo/View.swift": "imports SwiftUI"})

    def test_an_import_nobody_declared_stops_the_run(self):
        self.fails("wooloo/New.swift: imports NewKit", app={"New.swift": "import NewKit\n"})

    def test_an_import_behind_a_condition_that_does_not_hold_is_not_one(self):
        text = "#if canImport(SwiftUI)\nimport SwiftUI\n#else\nimport Foundation\n#endif\nstruct A {}\n"
        self.assertEqual(generate(app={"A.swift": text}).left_out_files, {})

    def test_a_source_takes_its_linux_branch_though_darwin_can_be_imported(self):
        text = "#if canImport(Darwin)\nimport Darwin\n#else\nimport Foundation\n#endif\nstruct A {}\n"
        self.assertTrue(generate(app={"A.swift": text}).files["wooloo/A.swift"].startswith("#if os(macOS)\n"))

    def test_a_source_with_nothing_for_linux_is_said_to_be_left_out(self):
        text = "// About it.\n#if os(macOS)\nstruct A {}\n#endif\n"
        self.assertEqual(generate(app={"A.swift": text}).left_out_files, {"wooloo/A.swift": linux.BEHIND_IF})

    def test_a_condition_it_cannot_judge_stops_the_run(self):
        self.fails("cannot tell whether '#if os(macOS) || DEBUG'", app={"A.swift": "#if os(macOS) || DEBUG\n#endif\n"})

    def test_a_patch_replaces_its_text(self):
        made = generate(APP_PATCHES=[Patch("Model.swift", "a = 1", "a = 2")])
        self.assertIn("let a = 2", made.files["wooloo/Model.swift"])

    def test_a_patch_that_no_longer_matches_stops_the_run(self):
        for patch, message in ((Patch("Model.swift", "gone", ""), "expected 1 of this text to patch, found 0:\ngone"),
                               (Patch("Model.swift", "o", ""), "expected 1 of this text to patch, found"),
                               (Patch("Gone.swift", "a", ""), "wooloo/Gone.swift: patched by the plan, but there is no such file")):
            with self.subTest(patch=patch):
                self.fails(message, APP_PATCHES=[patch])

    def test_a_patch_of_a_source_that_is_left_out_stops_the_run(self):
        self.fails("patched by the plan, but left out", app={"View.swift": VIEW}, APP_PATCHES=[Patch("View.swift", "Kept.", "")])

    def test_a_declaration_is_taken_whole_with_its_comment(self):
        made = generate(app={"View.swift": VIEW}, APP_EXTRACTED={"View.swift": ["struct Kept"]})
        text = made.files["wooloo/Extracted-View.swift"]
        self.assertIn("/// Kept.\nstruct Kept: Equatable {\n    func one() {\n    }\n}\n", text)
        self.assertNotIn("KeptOther", text)
        self.assertNotIn("SwiftUI", text)

    def test_a_declaration_that_is_gone_or_in_a_compiled_source_stops_the_run(self):
        self.fails("expected one declaration that starts with 'struct Gone', found 0", app={"View.swift": VIEW},
                   APP_EXTRACTED={"View.swift": ["struct Gone"]})
        self.fails("it is compiled whole or gone", APP_EXTRACTED={"Model.swift": ["struct Model"]})

    def test_an_excluded_test_is_removed_with_its_comment_and_no_other(self):
        made = generate(TESTS_EXCLUDED={"ModelTests/testTwo": "why"})
        text = made.files["woolooTests/ModelTests.swift"]
        self.assertNotIn("testTwo", text)
        self.assertNotIn("About two", text)
        self.assertIn("testOne", text)
        self.assertEqual(made.tests, ["ModelTests/testOne"])
        self.assertEqual(made.left_out_tests["ModelTests/testTwo"], "why")

    def test_an_excluded_file_or_test_that_is_gone_stops_the_run(self):
        self.fails("wooloo/Gone.swift: left out by the plan, but there is no such file", APP_EXCLUDED={"Gone.swift": "why"})
        self.fails("woolooTests/Gone.swift: left out by the plan", TEST_FILES_EXCLUDED={"Gone.swift": "why"})
        self.fails("ModelTests/testGone: left out by the plan", TESTS_EXCLUDED={"ModelTests/testGone": "why"})

    def test_a_test_behind_a_condition_is_said_to_be_left_out(self):
        made = generate()
        self.assertEqual(made.left_out_tests, {"ModelTests/testMac": linux.BEHIND_IF})
        self.assertEqual(made.tests, ["ModelTests/testOne", "ModelTests/testTwo"])

    def test_the_tests_do_not_use_private_tmp(self):
        made = generate(tests={"ATests.swift": 'import XCTest\nlet base = "/private/tmp/wooloo-tests"\n'})
        self.assertIn('"/tmp/x/wooloo-tests"', made.files["woolooTests/ATests.swift"])


class WriteTests(unittest.TestCase):
    def test_a_source_that_is_gone_goes_and_one_that_did_not_change_keeps_its_date(self):
        with tempfile.TemporaryDirectory() as folder:
            package = Path(folder)
            linux.write({"wooloo/A.swift": "a", "wooloo/B.swift": "b", "woolooTests/T.swift": "t"}, package)
            before = (package / "wooloo/A.swift").stat().st_mtime_ns
            linux.write({"wooloo/A.swift": "a", "woolooTests/T.swift": "new"}, package)
            self.assertEqual((package / "wooloo/A.swift").stat().st_mtime_ns, before)
            self.assertFalse((package / "wooloo/B.swift").exists())
            self.assertEqual((package / "woolooTests/T.swift").read_text(), "new")


class RemoveTests(unittest.TestCase):
    def test_what_an_interrupted_test_left_read_only_goes_and_what_it_links_to_stays(self):
        with tempfile.TemporaryDirectory() as folder:
            outside, run = Path(folder, "outside"), Path(folder, "run")
            outside.mkdir()
            (run / "repo/inner").mkdir(parents=True)
            (run / "repo/inner/a.txt").write_text("a")
            (run / "link").symlink_to(outside)
            outside.chmod(0o555)
            (run / "repo/inner").chmod(0o555)
            (run / "repo").chmod(0o555)
            linux.remove(run)
            linux.remove(run)
            self.assertFalse(run.exists())
            self.assertEqual(outside.stat().st_mode & 0o777, 0o555)


class SelectionTests(unittest.TestCase):
    tests = ["A/testOne", "A/testTwo", "AB/testOne"]

    def test_classes_and_single_tests_are_selected(self):
        self.assertEqual(linux.matching_tests(self.tests, []), self.tests)
        self.assertEqual(linux.matching_tests(self.tests, ["A"]), ["A/testOne", "A/testTwo"])
        self.assertEqual(linux.matching_tests(self.tests, ["AB/testOne", "A/testTwo"]), ["A/testTwo", "AB/testOne"])

    def test_a_name_that_matches_nothing_fails(self):
        with self.assertRaisesRegex(linux.Failure, "no test matches B"):
            linux.matching_tests(self.tests, ["A", "B"])

    def test_the_binary_must_have_the_tests_of_the_sources(self):
        linux.check_listing(self.tests, list(reversed(self.tests)))
        with self.assertRaisesRegex(linux.Failure, "3 of 3 tests in the sources are not in the binary"):
            linux.check_listing(self.tests, [])
        with self.assertRaisesRegex(linux.Failure, "does not see in the sources: C/testNew"):
            linux.check_listing(self.tests, [*self.tests, "C/testNew"])


# A test binary: `crash` ends the process, `hang` never ends, `lost` ends it before any test starts.
BINARY = textwrap.dedent("""\
    import os, sys, time
    for name in sys.argv[1].split(","):
        test = name.removeprefix("woolooTests.").replace("/", ".")
        if "lost" in test: os._exit(0)
        print(f"Test Case '{test}' started at now", flush=True)
        if "crash" in test: print("Fatal error: boom", flush=True); os._exit(4)
        if "hang" in test: time.sleep(60)
        if "skip" in test: print(f"/x.swift:1: {test} : Test skipped - needs a Mac")
        if "fail" in test: print(f"/x.swift:3: error: {test} : XCTAssertTrue failed - {os.environ.get('HOME')}")
        status = "skipped" if "skip" in test else "failed" if "fail" in test else "passed"
        print(f"Test Case '{test}' {status} (0.25 seconds)", flush=True)
    """)


class RunTests(unittest.TestCase):
    def batch(self, *names, patience=30):
        with tempfile.TemporaryDirectory() as folder:
            return linux.run_batch([sys.executable, "-c", BINARY], [f"A/{name}" for name in names], {"HOME": "/h"}, folder, patience)

    def test_each_outcome_is_read_with_its_reason(self):
        found = self.batch("test_ok", "test_skip", "test_fail")
        self.assertEqual(found["A/test_ok"], linux.Outcome("passed", 0.25, ""))
        self.assertEqual(found["A/test_skip"], linux.Outcome("skipped", 0.25, "needs a Mac"))
        self.assertEqual(found["A/test_fail"].status, "failed")
        self.assertIn("XCTAssertTrue failed - /h", found["A/test_fail"].detail)

    def test_a_crash_fails_its_test_and_the_rest_still_run(self):
        found = self.batch("test_ok", "test_crash", "test_after")
        self.assertEqual([found[f"A/{name}"].status for name in ("test_ok", "test_crash", "test_after")],
                         ["passed", "failed", "passed"])
        self.assertIn("status 4 during this test\nFatal error: boom", found["A/test_crash"].detail)

    def test_a_test_that_hangs_fails_and_the_rest_still_run(self):
        found = self.batch("test_hang", "test_after", patience=1)
        self.assertIn("said nothing for 1 s during this test", found["A/test_hang"].detail)
        self.assertEqual(found["A/test_after"].status, "passed")

    def test_tests_that_never_start_get_no_result(self):
        self.assertEqual(self.batch("test_lost", "test_other"), {})

    def test_the_shards_run_every_test_once(self):
        names = [f"A/test_{index}" for index in range(3 * linux.BATCH + 1)] + ["A/test_fail"]
        said = []
        with tempfile.TemporaryDirectory() as folder:
            found = linux.run([sys.executable, "-c", BINARY], names, 3, Path(folder), Path(folder), {}, say=said.append)
        self.assertEqual(sorted(found), sorted(names))
        self.assertEqual(len(said), 1)

    def test_a_test_sees_nothing_of_the_session_it_runs_in(self):
        inherited = {"PATH": "/bin", "HOME": "/home/me", "HERDR_SOCKET": "x", "CLAUDE_CONFIG_DIR": "x", "WOOLOO_METRICS_FILE": "x",
                     "SSH_AUTH_SOCK": "x", "XDG_CONFIG_HOME": "/home/me/.config", "GIT_DIR": "x"}
        env = linux.environment(inherited, Path("/tmp/r/home0"), Path("/tmp/r/t0"))
        self.assertEqual(env["PATH"], "/bin")
        self.assertFalse({"HERDR_SOCKET", "CLAUDE_CONFIG_DIR", "WOOLOO_METRICS_FILE", "SSH_AUTH_SOCK", "GIT_DIR"} & env.keys())
        self.assertFalse([value for value in env.values() if "/home/me" in value])


class SummaryTests(unittest.TestCase):
    made = linux.Generated({}, {"wooloo/View.swift": "imports SwiftUI"}, {"A/testMac": linux.BEHIND_IF}, [])
    passed, failed = linux.Outcome("passed", 1, ""), linux.Outcome("failed", 1, "")
    skipped = linux.Outcome("skipped", 1, "needs a Mac")

    def test_a_run_is_good_only_if_every_selected_test_ended_and_one_passed(self):
        for outcomes, good in (({"A/a": self.passed, "A/b": self.skipped}, True), ({"A/a": self.passed, "A/b": self.failed}, False),
                               ({"A/a": self.passed}, False), ({"A/a": self.skipped, "A/b": self.skipped}, False), ({}, False)):
            with self.subTest(outcomes=outcomes):
                self.assertEqual(linux.summary(["A/a", "A/b"], outcomes, self.made)[1], good)
        self.assertFalse(linux.summary([], {}, self.made)[1])

    def test_it_says_every_count_and_reason(self):
        text, _ = linux.summary(["A/a", "A/b", "A/c"], {"A/a": self.passed, "A/b": self.skipped}, self.made)
        self.assertIn("needs a Mac: A/b", text)
        self.assertIn("Selected but gave no result (1):\n  A/c", text)
        self.assertIn("3 selected, 1 passed, 0 failed, 1 skipped, 1 without a result; 1 tests and 1 files excluded", text)
        self.assertIn("imports SwiftUI: wooloo/View.swift", linux.exclusions(self.made))
        self.assertIn(f"{linux.BEHIND_IF}: A/testMac", linux.exclusions(self.made))


class CompileErrorTests(unittest.TestCase):
    def test_each_error_is_given_once_with_its_place(self):
        line = "/home/me/wooloo/build/linux-logic/package/wooloo/A.swift:3:5: error: cannot find 'X' in scope\n"
        self.assertEqual(linux.compile_errors(line + "noise\n" + line), ["wooloo/A.swift:3: cannot find 'X' in scope"])


class PlanTests(unittest.TestCase):
    def test_every_entry_of_the_plan_has_a_reason(self):
        for reasons in (real_plan.APP_EXCLUDED, real_plan.TEST_FILES_EXCLUDED, real_plan.TESTS_EXCLUDED):
            self.assertTrue(all(reason.strip() for reason in reasons.values()))

    def test_no_module_is_both_available_and_missing(self):
        self.assertFalse(real_plan.AVAILABLE & real_plan.FRAMEWORKS)


@unittest.skipIf(sys.platform == "linux", "it runs here")
class OtherSystemTests(unittest.TestCase):
    def test_it_refuses_to_run_off_linux(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            linux.main([])


if __name__ == "__main__":
    unittest.main()
