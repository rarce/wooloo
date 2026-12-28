import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from concurrency_audit import MIGRATED, audit


class ConcurrencyAuditTests(unittest.TestCase):
    root = Path("/private/tmp/audit workspace")

    APP = " (in target 'wooloo' from project 'wooloo')"
    # As Xcode 26.6 writes them, shortened.
    STRICT = "-enable-upcoming-feature StrictConcurrency"

    def command(self, *flags, arch="arm64", target="wooloo", action="SwiftDriver\\ Compilation"):
        """The compile command of a target. Its file list names a file that says what the module holds."""
        tool = {"SwiftDriver": "builtin-SwiftDriver"}.get(action, "builtin-Swift-Compilation")
        return "\n".join([f"{action} {target} normal {arch} com.apple.xcode.tools.swift.compiler "
                          f"(in target '{target}' from project 'wooloo')", f"    cd {self.escaped(self.root)}",
                          f"    {tool} -- /Xcode.app/usr/bin/swiftc -module-name {target} {' '.join(flags)} "
                          f"@{self.escaped(self.root)}/build/{target}.SwiftFileList -swift-version 5 -target "
                          f"{arch}-apple-macos14.0", ""])

    @staticmethod
    def escaped(path):
        return str(path).replace(" ", "\\ ")

    def file_records(self, sources, arch="arm64", target="wooloo"):
        return [f"SwiftCompile normal {arch} {source} (in target '{target}' from project 'wooloo')" for source in sources]

    def log(self, *diagnostics, sources=None):
        records = self.file_records(sorted(MIGRATED) if sources is None else sources)
        return self.build(self.command(self.STRICT, "-enable-batch-mode"), *records, *diagnostics)

    def build(self, *parts):
        return "\n".join(["    SWIFT_STRICT_CONCURRENCY = complete", *parts, "** TEST SUCCEEDED **"])

    def module_record(self, sources, arch="arm64", target="wooloo", others=()):
        names = ", ".join(Path(source).name for source in sources)
        inputs = [self.escaped(self.root / source) for source in sources]
        inputs += ["/Xcode.app/usr/lib/swift/WebKit.swiftmodule/arm64e-apple-macos.swiftmodule", *others,
                   f"{self.escaped(self.root)}/build/wooloo-dependencies-1.json"]
        return (f"SwiftCompile normal {arch} {self.escaped('Compiling ' + names)} {' '.join(inputs)} "
                f"(in target '{target}' from project 'wooloo')\n\nCompileSwift normal {arch} "
                f"(in target '{target}' from project 'wooloo')\n    cd {self.escaped(self.root)}\n    \n")

    def module_command(self, *flags, **options):
        return self.command("-whole-module-optimization", *(flags or [self.STRICT]), **options)

    def module_log(self, *diagnostics, sources=None):
        sources = ["wooloo/ContentView.swift", *sorted(MIGRATED)] if sources is None else sources
        return self.build(self.module_command(action="SwiftDriver"), self.module_command(),
                          self.module_record(sources), *diagnostics)

    def failures(self, text):
        return audit(text, self.root)[2]

    def assert_no_evidence(self, text, missing=MIGRATED):
        """Fails for want of compile evidence of just these files, not for some other reason."""
        self.assertEqual(self.failures(text), ["No arm64 compilation evidence for: " + ", ".join(sorted(missing))
                                               + ". Run CI without cached app build products."])

    def test_relative_and_absolute_paths_identify_every_migrated_source(self):
        for migrated in sorted(MIGRATED):
            for source in [migrated, str(self.root / migrated)]:
                with self.subTest(source=source):
                    sources = [source if path == migrated else path for path in sorted(MIGRATED)]
                    diagnostics, guarded, failures = audit(self.log(f"{source}:42:9: warning: unsafe state", sources=sources), self.root)
                    self.assertEqual(len(diagnostics), 1)
                    self.assertEqual(len(guarded), 1)
                    self.assertTrue(failures)

    def test_each_migrated_file_requires_its_own_compile_evidence(self):
        for missing in sorted(MIGRATED):
            with self.subTest(missing=missing):
                _, _, failures = audit(self.log(sources=sorted(MIGRATED - {missing})), self.root)
                self.assertTrue(any("No arm64 compilation evidence for: " + missing in failure for failure in failures))
        self.assertFalse(audit(self.log(), self.root)[2])

    def test_same_basename_in_vendor_or_other_checkout_is_not_migrated(self):
        diagnostics, guarded, failures = audit(self.log(
            "Vendor/BlockingWork.swift:4:3: warning: third party",
            "/another/checkout/wooloo/BlockingWork.swift:4:3: error: different checkout"), self.root)
        self.assertEqual(len(diagnostics), 1)
        self.assertFalse(guarded)
        self.assertFalse(failures)

    def test_duplicate_diagnostics_are_counted_once(self):
        warning = "wooloo/BlockingWork.swift:42:9: warning: duplicate"
        diagnostics, guarded, _ = audit(self.log(warning, warning), self.root)
        self.assertEqual(len(diagnostics), 1)
        self.assertEqual(len(guarded), 1)

    def test_all_warning_and_error_wording_is_gated(self):
        for severity, message in [("warning", "sending 'value' risks causing data races"),
                                  ("error", "actor-isolated property cannot be accessed"),
                                  ("warning", "unrelated compiler warning")]:
            with self.subTest(severity=severity, message=message):
                _, guarded, failures = audit(self.log(f"wooloo/BlockingWork.swift:10: {severity}: {message}"), self.root)
                self.assertEqual(len(guarded), 1)
                self.assertTrue(failures)

    def test_empty_truncated_and_incremental_logs_cannot_pass(self):
        for text in ["", "** TEST SUCCEEDED **", self.log().replace("** TEST SUCCEEDED **", ""),
                     self.log(sources=["Vendor/BlockingWork.swift"]),
                     self.log().replace("SWIFT_STRICT_CONCURRENCY = complete", "SWIFT_STRICT_CONCURRENCY = targeted"),
                     self.log(sources=["/another/checkout/wooloo/BlockingWork.swift"])]:
            with self.subTest(text=text):
                self.assertTrue(audit(text, self.root)[2])

    def test_escaped_absolute_compile_path_and_other_file_warning(self):
        sources = [str(self.root / source).replace(" ", "\\ ") for source in sorted(MIGRATED)]
        diagnostics, guarded, failures = audit(self.log("wooloo/Other.swift:2:1: warning: not migrated", sources=sources), self.root)
        self.assertEqual(len(diagnostics), 1)
        self.assertFalse(guarded)
        self.assertFalse(failures)

    def test_a_whole_module_record_is_evidence_for_every_file_it_names(self):
        self.assertEqual(self.failures(self.module_log()), [])
        for missing in sorted(MIGRATED):
            with self.subTest(missing=missing):
                self.assert_no_evidence(self.module_log(sources=sorted(MIGRATED - {missing})), {missing})

    def test_a_whole_module_log_is_gated_by_its_diagnostics_too(self):
        warning = f"{self.root}/wooloo/BlockingWork.swift:4:3: warning: main actor-isolated default value"
        diagnostics, guarded, failures = audit(self.module_log(warning, "wooloo/ContentView.swift:1:1: warning: other"),
                                               self.root)
        self.assertEqual((len(diagnostics), len(guarded)), (2, 1))
        self.assertEqual(failures, ["Migrated files have 1 compiler warning(s)/error(s)."])

    def test_a_whole_module_build_that_compiled_nothing_is_no_evidence(self):
        # The driver still runs, and its command names the file list: that is not a compilation.
        self.assert_no_evidence(self.build(self.module_command(action="SwiftDriver"), self.module_command()))
        listed = " ".join(self.escaped(self.root / source) for source in sorted(MIGRATED))
        self.assert_no_evidence(self.build(self.module_command(self.STRICT, listed)))
        self.assert_no_evidence(self.build(self.module_command(), *(
            f"{word} normal arm64 {rest}{self.APP}" for word, rest in (
                ("CompileSwift", listed), ("SwiftEmitModule", "Emitting\\ module\\ for\\ wooloo " + listed),
                ("SwiftDriverJobDiscovery", "Compiling " + ", ".join(Path(source).name for source in MIGRATED)),
                ("SwiftCompile", f"@{self.escaped(self.root)}/build/wooloo.SwiftFileList"),
                ("SwiftCompile", f"Compiling\\ wooloo @{self.escaped(self.root)}/build/wooloo.SwiftFileList")))))

    def test_a_cut_whole_module_log_cannot_pass(self):
        text = self.module_log()
        record = text.index("SwiftCompile normal")
        for end in (record, record + 40, text.index("/wooloo/CoreStructure.swift"), text.index(self.APP, record),
                    text.index("CompileSwift normal"), text.index("** TEST SUCCEEDED **")):
            with self.subTest(end=end):
                self.assertTrue(self.failures(text[:end]))
        # Also when only the record was cut: the rest of the log looks complete.
        whole = text[record:text.index("\n", record)]
        for cut in (whole[:len(whole) // 2], whole.removesuffix(self.APP), whole[:300] + self.APP):
            with self.subTest(cut=cut):
                self.assert_no_evidence(text.replace(whole, cut))

    def test_a_whole_module_record_in_an_unknown_form_is_no_evidence(self):
        sources = sorted(MIGRATED)
        record = self.module_record(sources)
        text = self.build(self.module_command(), record)
        self.assertEqual(self.failures(text), [])
        for name, changed in {
            "a count instead of names": record.replace(
                self.escaped("Compiling " + ", ".join(Path(source).name for source in sources)), "Compiling\\ 14\\ files"),
            "a name without its path": record.replace("Compiling\\ ", "Compiling\\ Other.swift,\\ "),
            "a path without its name": self.module_record(sources, others=[f"{self.escaped(self.root)}/wooloo/Other.swift"]),
            "another order": record.replace("BlockingWork.swift,\\ CoreConnection.swift",
                                            "CoreConnection.swift,\\ BlockingWork.swift"),
            "another verb": record.replace("Compiling\\ ", "Skipping\\ "),
            "another variant": record.replace("SwiftCompile normal", "SwiftCompile cached"),
        }.items():
            with self.subTest(name):
                self.assertNotEqual(changed, record)
                self.assert_no_evidence(self.build(self.module_command(), changed))

    def test_only_the_apps_own_compilation_counts(self):
        shared = "wooloo/CoreProtocol.swift"
        others = sorted(MIGRATED - {shared})
        for target in ("wooloo-crew", "woolooTests"):
            with self.subTest(target=target):
                self.assert_no_evidence(self.build(
                    self.module_command(), self.module_record(others),
                    self.module_command(target=target), self.module_record([shared], target=target)), {shared})
                self.assert_no_evidence(self.build(self.command(self.STRICT), *self.file_records(others),
                                                   *self.file_records([shared], target=target)), {shared})
        vendored = self.module_record(sorted(MIGRATED)).replace("from project 'wooloo'", "from project 'Vendored'")
        self.assert_no_evidence(self.build(self.module_command(), vendored))
        elsewhere = self.module_record(sorted(MIGRATED)).replace("/audit\\ workspace/", "/another\\ checkout/")
        self.assert_no_evidence(self.build(self.module_command(), elsewhere))

    def test_every_compile_command_of_the_app_must_be_strict(self):
        rejected = [[], ["-suppress-warnings", self.STRICT], ["-strict-concurrency=minimal"],
                    ["-enable-upcoming-feature StrictConcurrency=targeted"], [self.STRICT, "-strict-concurrency=targeted"],
                    ["-disable-upcoming-feature StrictConcurrency"]]
        records = {"-whole-module-optimization": [self.module_record(sorted(MIGRATED))],
                   "-enable-batch-mode": self.file_records(sorted(MIGRATED))}
        for mode, compiled in records.items():
            for flags in ([self.STRICT], ["-strict-concurrency=complete"], ["-strict-concurrency\\=complete"]):
                with self.subTest(mode=mode, flags=flags):
                    self.assertEqual(self.failures(self.build(self.command(mode, *flags), *compiled)), [])
            for flags in rejected:
                with self.subTest(mode=mode, flags=flags):
                    # The first command is strict: one that is not still fails the audit.
                    self.assertEqual(self.failures(self.build(
                        self.command(mode, self.STRICT, action="SwiftDriver"), self.command(mode, *flags), *compiled)),
                        ["The app's arm64 compile commands do not all check concurrency completely."])
            with self.subTest(mode=mode, commands="none, or only another target's"):
                self.assertTrue(self.failures(self.build(*compiled)))
                self.assertTrue(self.failures(self.build(self.command(mode, self.STRICT, target="wooloo-crew"), *compiled)))

    def test_every_architecture_needs_its_own_evidence(self):
        both = [self.module_command(), self.module_command(arch="x86_64"), self.module_record(sorted(MIGRATED))]
        self.assertEqual(self.failures(self.build(*both, self.module_record(sorted(MIGRATED), arch="x86_64"))), [])
        failures = self.failures(self.build(*both))
        self.assertEqual(len(failures), 1)
        self.assertIn("No x86_64 compilation evidence for: wooloo/BlockingWork.swift", failures[0])
        # A record of an architecture with no command in the log.
        self.assertTrue(self.failures(self.build(self.module_command(), self.module_record(sorted(MIGRATED), arch="x86_64"))))

    def test_a_batch_announced_per_file_is_not_evidence_of_its_files(self):
        batch = self.module_record(sorted(MIGRATED))
        self.assert_no_evidence(self.build(self.command(self.STRICT, "-enable-batch-mode"), batch))
        # Nor when only one of the app's commands is whole-module.
        self.assert_no_evidence(self.build(self.module_command(), self.command(self.STRICT, action="SwiftDriver"), batch))

    def test_command_exit_status_rejects_missing_log_and_migrated_warning(self):
        script = Path(__file__).resolve().parents[1] / "concurrency_audit.py"
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "build.log"
            command = [sys.executable, str(script), str(log), "--root", str(self.root)]
            missing = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(missing.returncode, 1)
            self.assertIn("cannot read", missing.stderr)
            log.write_text(self.log("wooloo/BlockingWork.swift:1:1: warning: sending risks races"))
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 1)
            log.write_text(self.log())
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)
