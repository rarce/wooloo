import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_tests as tests

ROOT = Path(__file__).resolve().parents[2]


class SelectionTests(unittest.TestCase):
    strict, slow = ["A", "B"], ["A/testSlow", "C/testSlow"]

    def runs(self, job, name):
        """Whether xcodebuild would run Class/test with the job's arguments."""
        owner = name.split("/")[0]
        given = {"only": set(), "skip": set()}
        for argument in tests.arguments(job, self.strict, self.slow):
            kind, target = argument[1:].split("-testing:woolooTests/")
            given[kind].add(target)
        return (not given["only"] or bool({name, owner} & given["only"])) and not {name, owner} & given["skip"]

    def test_a_quick_test_runs_in_exactly_one_job_and_a_slow_one_in_none(self):
        for name in ("A/testQuick", "B/testQuick", "C/testQuick", "New/testNew", "TerminalRenderingTests/testOther"):
            with self.subTest(name=name):
                self.assertEqual([self.runs("plain", name), self.runs("strict", name)].count(True), 1)
        self.assertTrue(self.runs("plain", "New/testNew"), "what the list does not name runs in the plain job")
        for name in self.slow:
            with self.subTest(name=name):
                self.assertFalse(self.runs("plain", name) or self.runs("strict", name))

    def test_the_full_run_leaves_out_only_the_pixel_snapshots(self):
        for name in ("A/testQuick", "A/testSlow", "C/testSlow", "New/testNew"):
            self.assertTrue(self.runs("full", name))
        self.assertEqual(tests.arguments("full", self.strict, self.slow), [
            "-skip-testing:woolooTests/ViewSnapshotTests",
            "-skip-testing:woolooTests/TerminalRenderingTests/testSnapshotsMatch"])

    def test_no_job_runs_the_pixel_snapshots(self):
        for job in ("plain", "strict", "full"):
            for name in ("ViewSnapshotTests/testAny", "TerminalRenderingTests/testSnapshotsMatch"):
                self.assertFalse(self.runs(job, name))


class ListTests(unittest.TestCase):
    def test_the_checked_in_list_names_only_tests_that_exist(self):
        strict, slow = tests.parse(tests.LIST.read_text(encoding="utf-8"))
        sources = [path.read_text(encoding="utf-8") for path in (ROOT / "woolooTests").glob("**/*.swift")]
        self.assertEqual(tests.missing(strict, slow, sources), [],
                         "renamed or removed: rename or delete their lines in scripts/ci-quick-tests.txt")

    def test_a_name_that_is_gone_is_reported(self):
        sources = ["final class A: XCTestCase { func testOne() {} }", "extension A { func testTwo() async throws {} }"]
        self.assertEqual(tests.missing(["A", "Gone"], ["A/testOne", "A/testTwo", "A/testThree", "B/testOne"], sources),
                         ["Gone", "A/testThree", "B/testOne"])

    def test_a_test_that_moved_to_another_class_of_its_file_is_reported(self):
        source = "\n".join(["@MainActor", "final class A: Base {", "    final class Inner {}", "    func testOne() {}", "}",
                            "@MainActor final class B: Base {", "    @MainActor func testTwo() {}", "}"])
        self.assertEqual(tests.missing(["A", "B"], ["A/testOne", "B/testTwo", "A/testTwo"], [source]), ["A/testTwo"],
                         "xcodebuild would skip nothing for that name, and the slow test would run")

    def test_a_line_it_does_not_understand_or_no_strict_class_is_an_error(self):
        self.assertEqual(tests.parse("# note\nstrict A\n\nslow B/testX 2.0 # why\n"), (["A"], ["B/testX"]))
        for text in ("", "slow B/testX 2", "strict A\nslow B 2", "strict A\nslow B/testX", "strict A B",
                     "strict A\nskip B", "strict A\nstrict A", "strict A\nslow A/helper 3"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                tests.parse(text)

    def test_the_time_of_a_test_that_moved_goes_to_its_class_of_now(self):
        sources = ["class A: XCTestCase { func testStays() {} }", "class B: XCTestCase { func testMoved() {}\nfunc testTwice() {} }",
                   "class C: XCTestCase { func testTwice() {} }"]
        mean = {"A/testStays": 1, "A/testMoved": 2, "A/testTwice": 3, "A/testGone": 4, "C/testTwice": 5}
        self.assertEqual(tests.current(mean, sources), {"A/testStays": 1, "B/testMoved": 2, "C/testTwice": 5},
                         "one that two classes have now is not guessed")

    def test_the_list_is_written_from_the_mean_of_the_logs(self):
        log = "\n".join([
            "2026-12-22T00:22:32Z Test case 'A.testSlow()' passed on 'My Mac - wooloo (1)' ({} seconds)",
            "Test case 'A.testQuick()' passed on 'My Mac - wooloo (1)' (0.500 seconds)",
            "Test case 'B.testQuick()' failed on 'My Mac - wooloo (2)' (0.400 seconds)",
            "Test case 'B.testOff()' skipped on 'My Mac - wooloo (2)' (0.001 seconds)"])
        mean = tests.times([log.replace("{}", "1.000"), log.replace("{}", "3.000")])
        self.assertEqual(mean, {"A/testSlow": 2, "A/testQuick": 0.5, "B/testQuick": 0.4})
        strict, slow = tests.choose(mean, 1.5, 0.5)
        self.assertEqual((strict, slow), (["B"], {"A/testSlow": 2}), "a class goes to the strict job whole")
        self.assertEqual(tests.parse(tests.render(1.5, strict, slow)), (["B"], ["A/testSlow"]))


class FailureTests(unittest.TestCase):
    def test_each_failure_is_one_annotation_with_its_place(self):
        def failed(name, *messages):
            return {"nodeType": "Test Case", "nodeIdentifier": name, "result": "Failed",
                    "children": [{"nodeType": "Failure Message", "name": message} for message in messages]}
        summary = json.dumps({"testNodes": [{"nodeType": "Test Plan", "children": [{"nodeType": "Test Suite", "children": [
            failed("A/testOne()", "A.swift:19: 1% off\nmore", "A.swift:20: again"),
            {"nodeType": "Test Case", "nodeIdentifier": "A/testFine()", "result": "Passed"},
            {**failed("A/testOff()", "Test skipped - Set WOOLOO_BENCH=1"), "result": "Skipped"},
            failed("B/testTwo()", "Crash")]}]}]})
        with patch.object(sys, "stdin", io.StringIO(summary)), contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(tests.main(["failures"]), 0)
        self.assertEqual(output.getvalue().splitlines(), [
            "::error::A/testOne(): A.swift:19: 1%25 off%0Amore", "::error::A/testOne(): A.swift:20: again",
            "::error::B/testTwo(): Crash"])

    def test_results_it_cannot_read_is_reported(self):
        with patch.object(sys, "stdin", io.StringIO("")), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(tests.main(["failures"]), 1)


class ScriptTests(unittest.TestCase):
    def test_an_unknown_job_never_reaches_xcodebuild(self):
        for job in ([], ["other"]):
            result = subprocess.run(["bash", str(ROOT / "scripts/ci-xcodebuild-test.sh"), *job],
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 2)
            self.assertIn("Usage", result.stderr)

    def test_a_success_without_a_passed_test_is_a_failure(self):
        passed = "Test case 'A.testOne()' passed on 'My Mac - wooloo (1)' (0.1 seconds)"
        for output, status, expected in ((passed, 0, 0), ("** TEST SUCCEEDED **", 0, 1), ("", 0, 1),
                                         ("Test case 'A.testOne()' failed on 'My Mac'", 0, 1), (passed, 65, 65)):
            with self.subTest(output=output, status=status), tempfile.TemporaryDirectory() as directory:
                (Path(directory) / "scripts").symlink_to(ROOT / "scripts")
                fake = Path(directory) / "bin/xcodebuild"
                fake.parent.mkdir()
                fake.write_text(f'#!/bin/bash\necho "{output}"\nexit {status}\n')
                fake.chmod(0o755)
                result = subprocess.run(["bash", "scripts/ci-xcodebuild-test.sh", "strict"], cwd=directory, timeout=60,
                                        env=dict(os.environ, PATH=f"{fake.parent}:{os.environ['PATH']}"),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_the_settings_of_each_job(self):
        whole, strict = {"SWIFT_COMPILATION_MODE=wholemodule", "SWIFT_OPTIMIZATION_LEVEL=-Onone"}, {"SWIFT_STRICT_CONCURRENCY=complete"}
        # The plain job must not check concurrency strictly (#476), and what a release rests on compiles per file.
        for job, expected in (("plain", whole), ("strict", whole | strict), ("full", strict)):
            with self.subTest(job=job), tempfile.TemporaryDirectory() as directory:
                (Path(directory) / "scripts").symlink_to(ROOT / "scripts")
                fake = Path(directory) / "bin/xcodebuild"
                fake.parent.mkdir()
                fake.write_text("#!/bin/bash\nprintf 'argument %s\\n' \"$@\"\necho \"Test case 'A.testOne()' passed\"\n")
                fake.chmod(0o755)
                result = subprocess.run(["bash", "scripts/ci-xcodebuild-test.sh", job], cwd=directory, timeout=60,
                                        env=dict(os.environ, PATH=f"{fake.parent}:{os.environ['PATH']}"),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual({line.split(" ", 1)[1] for line in result.stdout.splitlines()
                                  if line.startswith("argument SWIFT_")}, expected)

    def test_an_unreadable_log_leaves_the_list_alone(self):
        before = tests.LIST.read_bytes()
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(tests.main(["update", "--cut", "1.5", "/dev/null"]), 1)
        self.assertEqual(tests.LIST.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
