import contextlib
import io
import itertools
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_policy as ci

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github/workflows"


class ChangedFilesTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(dir="/private/tmp")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI Test")
        self.git("config", "user.email", "ci@example.test")
        for path in ("README.md", "site/index.html", "wooloo/App.swift"):
            self.write(path)
        self.base = self.commit()

    def git(self, *args):
        env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        return subprocess.run(["git", *args], cwd=self.root, env=env, check=True,
                              capture_output=True, text=True).stdout.strip()

    def write(self, name, text="first\n"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("-c", "commit.gpgsign=false", "commit", "-qm", "Change")
        return self.git("rev-parse", "HEAD")

    def requires_tests(self, head, base=None):
        return ci.requires_tests("pull_request", base or self.base, head, self.root)

    def test_documentation_and_site_paths_are_exempt(self):
        for path in ["README.md", "TODO.md", "CONTRIBUTING.md", "docs/guide.md", "docs/images/new.png",
                     "openspec/changes/a/design.md", "openspec/config.yaml", "site/assets/file with\na newline.png"]:
            self.write(path, "updated\n")
        self.assertFalse(self.requires_tests(self.commit()))

    def test_unknown_and_functional_paths_run_tests_even_when_markdown(self):
        for path in ["Vendor/Package/README.md", "wooloo/docs/guide.md", "wooloo/Assets/icon.png",
                     "woolooTests/Fixtures/crew/notes.md", "scripts/crew-remote-checks/README.md",
                     "THIRD_PARTY_NOTICES.txt", "docs", "documents/a.md",
                     "woolooTests/Test.swift", "scripts/tool.py", ".github/workflows/ci.yml",
                     "wooloo.xcodeproj/project.pbxproj", "new-folder/file"]:
            with self.subTest(path=path):
                self.git("reset", "--hard", self.base)
                self.write(path)
                self.assertTrue(self.requires_tests(self.commit()))

    def test_earlier_code_commit_is_not_hidden_by_last_docs_commit(self):
        self.write("wooloo/App.swift", "changed\n")
        self.commit()
        self.write("README.md", "updated\n")
        self.assertTrue(self.requires_tests(self.commit()))

    def test_advancing_base_does_not_count_unrelated_main_changes(self):
        self.git("checkout", "-qb", "pr")
        self.write("README.md", "PR\n")
        head = self.commit()
        self.git("checkout", "main")
        self.write("wooloo/App.swift", "unrelated main change\n")
        self.assertFalse(self.requires_tests(head, self.commit()))

    def test_renaming_code_into_an_exempt_folder_still_runs_tests(self):
        for folder in ("site", "docs", "openspec"):
            with self.subTest(folder=folder):
                self.git("reset", "--hard", self.base)
                (self.root / folder).mkdir(exist_ok=True)
                self.git("mv", "wooloo/App.swift", f"{folder}/App.swift")
                self.assertTrue(self.requires_tests(self.commit()))

    def test_paths_that_climb_out_are_not_exempt(self):
        for path in ("docs/../wooloo/App.swift", "openspec//x.md", "docs/", "site/./x"):
            with self.subTest(path=path):
                self.assertFalse(ci.docs_only([path]))

    def test_renaming_site_into_app_runs_tests(self):
        self.git("mv", "site/index.html", "wooloo/index.html")
        self.assertTrue(self.requires_tests(self.commit()))

    def test_deleting_code_runs_tests(self):
        (self.root / "wooloo/App.swift").unlink()
        self.assertTrue(self.requires_tests(self.commit()))

    def test_empty_diff_runs_tests(self):
        self.assertTrue(self.requires_tests(self.base))

    def test_main_push_always_runs_tests_without_needing_a_diff(self):
        with patch.object(ci.subprocess, "run", side_effect=AssertionError("No diff needed")):
            self.assertTrue(ci.requires_tests("push", "", "", self.root))

    def test_invalid_missing_and_unavailable_commits_run_tests(self):
        for base in ("", "--help", "f" * 40):
            with self.subTest(base=base):
                self.assertTrue(ci.requires_tests("pull_request", base, self.base, self.root))

    def test_incomplete_and_non_utf8_diff_run_tests(self):
        for diff in [b"README.md", b"site/\xff\0", b"README.md\0\0"]:
            with self.subTest(diff=diff), patch.object(ci.subprocess, "run", side_effect=[
                subprocess.CompletedProcess([], 0, self.base + "\n"),
                subprocess.CompletedProcess([], 0, diff),
            ]):
                self.assertTrue(self.requires_tests(self.base))


class RequiredCheckTests(unittest.TestCase):
    def test_only_two_completed_jobs_or_an_intentional_pr_skip_can_pass(self):
        allowed = {("pull_request", "success", "true", "success", "success"),
                   ("push", "success", "true", "success", "success"),
                   ("pull_request", "success", "false", "skipped", "skipped")}
        results = ("success", "failure", "cancelled", "skipped", "")
        for args in itertools.product(("pull_request", "push"), results,
                                      ("true", "false", "", "unexpected"), results, results):
            with self.subTest(args=args):
                self.assertEqual(ci.ci_succeeded(*args), args in allowed)

    def test_cli_needs_both_jobs(self):
        env = dict(GITHUB_EVENT_NAME="pull_request", CHANGES_RESULT="success", RUN_TESTS="true",
                   PLAIN_RESULT="success", STRICT_RESULT="success")
        self.assertEqual(self.run_cli("result", env), 0)
        for name in env:
            with self.subTest(missing=name):
                self.assertEqual(self.run_cli("result", {key: value for key, value in env.items() if key != name}),
                                 0 if name == "GITHUB_EVENT_NAME" else 1)
        self.assertEqual(self.run_cli("result", {}), 1)

    def run_cli(self, command, env):
        with patch.dict(os.environ, env, clear=True), contextlib.redirect_stderr(io.StringIO()), \
                contextlib.redirect_stdout(io.StringIO()):
            return ci.main([command])

    def test_changes_cli_writes_only_a_boolean_output(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            env = {"GITHUB_EVENT_NAME": "push", "GITHUB_OUTPUT": str(output)}
            self.assertEqual(self.run_cli("changes", env), 0)
            self.assertEqual(output.read_text(), "run_tests=true\n")

    def test_the_full_verification_needs_every_part(self):
        results = ("success", "failure", "cancelled", "skipped", "")
        for tests, plain in itertools.product(results, results):
            with self.subTest(tests=tests, plain=plain):
                self.assertEqual(self.run_cli("full", {"TESTS_RESULT": tests, "PLAIN_RESULT": plain}),
                                 0 if (tests, plain) == ("success", "success") else 1)
        self.assertEqual(self.run_cli("full", {}), 1)
        self.assertFalse(ci.full_succeeded([]))


def jobs(name):
    """Each job of a workflow with its text, without comments. The runners have no YAML parser for Python."""
    text = (WORKFLOWS / name).read_text(encoding="utf-8")
    text = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    parts = re.split(r"^  ([\w-]+):$", text.split("\njobs:\n", 1)[1], flags=re.MULTILINE)
    return dict(zip(parts[1::2], parts[2::2]))


def names(block):
    """The job's name and its steps' names."""
    return re.search(r"^    name: (.+)$", block, re.MULTILINE)[1], re.findall(r"^      - name: (.+)$", block, re.MULTILINE)


def steps(block):
    """The text of each named step of a job."""
    parts = re.split(r"^      - (?:name: (.+)|.*)$", block, flags=re.MULTILINE)
    return {name: text for name, text in zip(parts[1::2], parts[2::2]) if name}


class ReleaseTagTests(unittest.TestCase):
    """A run publishes only what its tag still names."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.git("init", "-q", "-b", "main")
        self.old, self.new = self.commit(), self.commit()

    def git(self, *args):
        env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        settings = ("-c", "user.name=CI Test", "-c", "user.email=ci@example.test")
        return subprocess.run(["git", *settings, *args], cwd=self.directory.name, env=env, check=True,
                              capture_output=True, text=True).stdout.strip()

    def commit(self):
        self.git("commit", "-q", "--allow-empty", "-m", "Change")
        return self.git("rev-parse", "HEAD")

    def allows(self, tag, commit, remote="."):
        return subprocess.run(["bash", str(ROOT / "scripts/check-release-tag.sh"), tag, commit, remote],
                              cwd=self.directory.name, capture_output=True, text=True).returncode == 0

    def test_only_the_commit_the_tag_names_now_can_be_published(self):
        for kind, options in (("lightweight", ()), ("annotated", ("-a", "-m", "Release"))):
            with self.subTest(kind=kind):
                self.git("tag", "-f", *options, "v1.2.3", self.old)
                self.assertTrue(self.allows("v1.2.3", self.old))
                self.git("tag", "-f", *options, "v1.2.3", self.new)
                self.assertFalse(self.allows("v1.2.3", self.old))
                self.assertTrue(self.allows("v1.2.3", self.new))
        # The tag object is not the commit, and a tag with a longer name is not this one.
        self.assertFalse(self.allows("v1.2.3", self.git("rev-parse", "v1.2.3")))
        self.git("tag", "x/v1.2.4", self.old)
        self.git("tag", "v1.2.40", self.old)
        self.assertFalse(self.allows("v1.2.4", self.old))

    def test_a_missing_tag_commit_or_remote_publishes_nothing(self):
        self.assertFalse(self.allows("v1.2.3", self.old))
        self.assertFalse(self.allows("v1.2.3", ""))
        self.git("tag", "v1.2.3", self.old)
        self.assertFalse(self.allows("v1.2.3", self.old, remote="./missing"))


class WorkflowTests(unittest.TestCase):
    """What the workflows must keep saying for a release to be safe and the required check to mean something."""

    def test_publishing_needs_the_full_verification_and_the_build_of_the_same_run(self):
        release = jobs("release.yml")
        self.assertEqual(set(release), {"check", "verify", "build", "publish"})
        self.assertIn("\n    needs: [verify, build]\n", release["publish"])
        self.assertIn("\n    uses: ./.github/workflows/full.yml\n", release["verify"])
        for name in ("verify", "build"):
            self.assertIn("\n    needs: check\n", release[name])
        for name, block in release.items():
            # A job condition such as always() would publish after a failure, and so would an ignored one.
            self.assertNotRegex(block, r"(?m)^    if:", name)
            self.assertNotIn("continue-on-error", block, name)
        self.assertIn("is not on main", release["check"])
        # Right before publishing, with nothing in between.
        self.assertIn('\n          scripts/check-release-tag.sh "$GITHUB_REF_NAME" "$GITHUB_SHA"\n          gh release create ',
                      release["publish"])
        self.assertEqual(release["publish"].count("gh release create"), 1)

    def test_a_tag_must_match_the_apps_version(self):
        step = steps(jobs("release.yml")["check"])["Check the version"]
        script = textwrap.dedent(step.split("        run: |\n", 1)[1])
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory) / "wooloo.xcodeproj/project.pbxproj"
            project.parent.mkdir()
            for versions, tag, passes in ((("1.2.3", "1.2.3"), "v1.2.3", True), (("1.2.3", "1.2.3"), "v1.2.4", False),
                                          (("1.2.3", "1.2.4"), "v1.2.3", False), (("1.2", "1.2"), "v1.2", False)):
                with self.subTest(versions=versions, tag=tag):
                    project.write_text("".join(f"\t\t\t\tMARKETING_VERSION = {version};\n" for version in versions))
                    run = subprocess.run(["bash", "-e", "-c", script], cwd=directory, capture_output=True,
                                         env=dict(os.environ, GITHUB_REF_NAME=tag))
                    self.assertEqual(run.returncode == 0, passes)

    def test_results_come_from_the_jobs_and_a_failed_test_step_fails_its_job(self):
        quick, full = jobs("ci.yml"), jobs("full.yml")
        for block, variables in ((quick["result"], {"CHANGES_RESULT": "changes.result",
                                                    "RUN_TESTS": "changes.outputs.run_tests",
                                                    "PLAIN_RESULT": "plain.result", "STRICT_RESULT": "strict.result"}),
                                 (full["result"], {"TESTS_RESULT": "tests.result", "PLAIN_RESULT": "plain.result"})):
            self.assertEqual(dict(re.findall(r"^          (\w+): (.+)$", block.split("        env:\n", 1)[1], re.MULTILINE)),
                             {name: "${{ needs.%s }}" % value for name, value in variables.items()})
        for block, job in ((quick["plain"], "plain"), (quick["strict"], "strict"), (full["tests"], "full")):
            # Nothing else in the step: a condition or continue-on-error would let it be skipped or ignored.
            self.assertEqual(steps(block)["Test"].strip(), f"run: bash scripts/ci-xcodebuild-test.sh {job}")
        for name, block in quick.items():
            self.assertNotRegex(block, r"(?m)^    continue-on-error", name)
            ignored = [step for step, text in steps(block).items() if "continue-on-error" in text]
            self.assertEqual(ignored, ["Compact Swift package cache"] if name == "plain" else [], name)

    def test_only_publishing_sees_the_keys_or_can_write(self):
        for name, block in {**jobs("release.yml"), **jobs("full.yml"), **jobs("ci.yml")}.items():
            if name != "publish":
                self.assertNotIn("secrets", block, name)
                self.assertNotIn(": write", block, name)

    def test_the_full_verification_runs_every_test_and_check(self):
        full = jobs("full.yml")
        self.assertEqual(set(full), {"tests", "plain", "result"})
        self.assertIn("ci-xcodebuild-test.sh full\n", full["tests"])
        self.assertIn("concurrency_audit.py build/test.log\n", full["tests"])
        self.assertIn("check-crew-tool.sh links ", full["tests"])
        self.assertIn("xcodebuild build-for-testing", full["plain"])
        self.assertNotIn("SWIFT_STRICT_CONCURRENCY", full["plain"])
        self.assertIn("check-crew-tool.sh coverage\n", full["plain"])
        self.assertIn("\n    needs: [tests, plain]\n    if: always()\n", full["result"])
        self.assertIn("ci_policy.py full", full["result"])
        for name, block in full.items():
            self.assertNotIn("continue-on-error", block, name)
            if name != "result":
                self.assertNotRegex(block, r"(?m)^    if:", name)

    def test_the_quick_check_builds_both_ways_and_keeps_its_name(self):
        quick = jobs("ci.yml")
        self.assertIn("ci-xcodebuild-test.sh plain\n", quick["plain"])
        self.assertIn("ci-xcodebuild-test.sh strict\n", quick["strict"])
        self.assertIn("concurrency_audit.py build/test.log\n", quick["strict"])
        self.assertIn("\n    needs: [changes, plain, strict]\n    if: always()\n", quick["result"])
        self.assertEqual(names(quick["result"])[0], "Build and test")

    def test_a_run_by_hand_cannot_be_taken_for_the_required_check(self):
        text = (WORKFLOWS / "full.yml").read_text(encoding="utf-8")
        self.assertRegex(text, r"(?m)^name: Full verification$")
        triggers = text.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
        self.assertEqual(triggers.split(), ["workflow_dispatch:", "workflow_call:"])
        required = names(jobs("ci.yml")["result"])[0]
        for block in jobs("full.yml").values():
            self.assertNotEqual(names(block)[0], required)


if __name__ == "__main__":
    unittest.main()
