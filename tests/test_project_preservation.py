"""Mocked process/source-boundary tests; never execute Godot or Git."""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import subprocess
import unittest
import uuid
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("preservation_under_test", ROOT / "tools/preserve_project.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
BASE = b'config_version=5\n\n[application]\nconfig/name="Fixture"\nboot_splash/fullsize=true\nconfig/icon="res://icon.svg"\n'
NORMAL = BASE.replace(module.DEFAULT_LINE, b"")
SHA = "a" * 40


class PreservationTests(unittest.TestCase):
    def setUp(self):
        self.root = ROOT / "build" / "preservation-fixtures" / uuid.uuid4().hex
        self.root.mkdir(parents=True)
        self.project = self.root / "project.godot"
        self.project.write_bytes(BASE)
        self.output = self.root / "build/evidence"
        self.log = self.root / "build/engine.log"
        self.calls = []

    def git(self, command, **kwargs):
        self.calls.append(command)
        responses = {
            ("git", "rev-parse", "HEAD"): (SHA + "\n").encode(),
            ("git", "status", "--porcelain", "--untracked-files=all"): b"",
            ("git", "show", SHA + ":project.godot"): BASE,
        }
        return subprocess.CompletedProcess(command, 0, responses[tuple(command)], b"")

    def guard(self, **kwargs):
        return module.ProjectBytesGuard(self.root, self.output, **kwargs)

    def receipt(self):
        return json.loads((self.output / "receipt.json").read_text())

    def command(self):
        return ["fixture-godot", "--log-file", str(self.log), "--headless", "--path", str(self.root), "--import", "--quit"]

    def engine(self, mutate=NORMAL, code=0, log_text="Godot completed\n", stdout="", stderr="", error=None, **kwargs):
        def fake(command, **options):
            self.calls.append(command)
            self.assertEqual(options["cwd"], self.root)
            self.assertEqual(options["timeout"], 20)
            self.project.write_bytes(mutate)
            if log_text is not None:
                self.log.write_text(log_text)
            if error:
                raise error
            return subprocess.CompletedProcess(command, code, stdout, stderr)
        return module.run_engine(self.command(), root=self.root, output=self.output, timeout=20,
                                 runner=fake, **kwargs)

    def test_unchanged_source_is_noop_and_retained(self):
        guard = self.guard()
        guard.finish(True, "ZERO_EXIT_STRICT_DIAGNOSTICS_PASS", 0)
        self.assertEqual(self.project.read_bytes(), BASE)
        self.assertEqual(self.receipt()["status"], "UNCHANGED")
        self.assertFalse(self.receipt()["source_restored"])
        self.assertEqual((self.output / "project-before.bin").read_bytes(), BASE)
        self.assertEqual((self.output / "project-after.bin").read_bytes(), BASE)

    def test_exact_omission_restores_original_with_evidence(self):
        result = self.engine(expected_sha=SHA, git_runner=self.git)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.project.read_bytes(), BASE)
        receipt = self.receipt()
        self.assertEqual(receipt["status"], "RESTORED_KNOWN_DEFAULT_OMISSION")
        self.assertTrue(receipt["source_restored"])
        self.assertEqual(receipt["source_commit"], SHA)
        self.assertEqual(receipt["after_sha256"], module.digest(NORMAL))
        self.assertEqual(receipt["restored_sha256"], module.digest(BASE))
        self.assertEqual((self.output / "project-after.bin").read_bytes(), NORMAL)

    def test_other_change_fails_and_remains(self):
        other = NORMAL.replace(b"Fixture", b"Different")
        with self.assertRaisesRegex(ValueError, "beyond the one proven"):
            self.engine(mutate=other)
        self.assertEqual(self.project.read_bytes(), other)
        self.assertEqual(self.receipt()["status"], "REJECTED_UNKNOWN_CHANGE_SOURCE_UNTOUCHED")

    def test_changed_fullsize_value_fails_and_remains(self):
        other = BASE.replace(b"fullsize=true", b"fullsize=false")
        with self.assertRaises(ValueError):
            self.engine(mutate=other)
        self.assertEqual(self.project.read_bytes(), other)

    def test_line_ending_normalization_is_not_allowed(self):
        other = NORMAL.replace(b"\n", b"\r\n")
        with self.assertRaises(ValueError):
            self.engine(mutate=other)
        self.assertEqual(self.project.read_bytes(), other)

    def test_invalid_baselines_do_not_launch_or_create_evidence(self):
        baselines = [NORMAL, BASE + module.DEFAULT_LINE, BASE.replace(b"fullsize=true", b"fullsize=false"),
                     BASE.replace(b"\n", b"\r\n"), BASE.replace(b"[application]", b"[rendering]")]
        for data in baselines:
            with self.subTest(data=data):
                self.project.write_bytes(data)
                with self.assertRaises(ValueError):
                    self.engine()
                self.assertEqual(self.calls, [])
                self.assertFalse(self.output.exists())
                self.assertEqual(self.project.read_bytes(), data)

    def test_nonzero_exit_is_returned_without_restoration(self):
        result = self.engine(code=7, stdout="child output", stderr="child failure")
        self.assertEqual(result.returncode, 7)
        self.assertEqual(result.stderr, "child failure")
        self.assertEqual(self.project.read_bytes(), NORMAL)
        self.assertEqual(self.receipt()["child_returncode"], 7)
        self.assertEqual(self.receipt()["status"], "CHILD_FAILED_SOURCE_UNTOUCHED")

    def test_timeout_remains_primary_without_restoration(self):
        original = subprocess.TimeoutExpired(self.command(), 20, output="partial")
        with self.assertRaises(subprocess.TimeoutExpired) as caught:
            self.engine(error=original)
        self.assertIs(caught.exception, original)
        self.assertEqual(self.project.read_bytes(), NORMAL)
        self.assertEqual(self.receipt()["child_outcome"], "TimeoutExpired")
        self.assertEqual((self.output / "child.stdout.partial.bin").read_bytes(), b"partial")

    def test_launch_error_remains_primary_without_restoration(self):
        original = OSError("fixture denied")
        with self.assertRaises(OSError) as caught:
            self.engine(error=original)
        self.assertIs(caught.exception, original)
        self.assertEqual(self.project.read_bytes(), NORMAL)

    def test_zero_exit_script_errors_do_not_restore(self):
        with self.assertRaisesRegex(ValueError, "strict diagnostics"):
            self.engine(stdout="SCRIPT ERROR: fixture failure\n")
        self.assertEqual(self.project.read_bytes(), NORMAL)
        self.assertEqual(self.receipt()["child_outcome"], "STRICT_ENGINE_DIAGNOSTICS_FAILED")

    def test_engine_log_only_errors_do_not_restore(self):
        with self.assertRaisesRegex(ValueError, "strict diagnostics"):
            self.engine(log_text="ERROR: fixture failure\n")
        self.assertEqual(self.project.read_bytes(), NORMAL)

    def test_missing_log_does_not_restore(self):
        with self.assertRaisesRegex(ValueError, "missing/empty"):
            self.engine(log_text=None)
        self.assertEqual(self.project.read_bytes(), NORMAL)

    def test_existing_certificate_warning_allowance_is_unchanged(self):
        result = self.engine(stderr=module.KNOWN_HOST_DIAGNOSTIC + "\n")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.project.read_bytes(), BASE)
        self.assertTrue(module.diagnostics("", module.KNOWN_HOST_DIAGNOSTIC + " other"))

    def test_dirty_expected_commit_does_not_launch(self):
        def dirty(command, **kwargs):
            result = self.git(command, **kwargs)
            if command[1] == "status":
                result.stdout = b" M game/run.gd\n"
            return result
        with self.assertRaisesRegex(ValueError, "initially clean"):
            self.engine(expected_sha=SHA, git_runner=dirty)
        self.assertFalse(self.output.exists())
        self.assertFalse(any(command[0] == "fixture-godot" for command in self.calls))

    def test_mismatched_commit_does_not_launch(self):
        def mismatch(command, **kwargs):
            result = self.git(command, **kwargs)
            if command[1] == "rev-parse":
                result.stdout = ("b" * 40).encode()
            return result
        with self.assertRaisesRegex(ValueError, "differs from"):
            self.engine(expected_sha=SHA, git_runner=mismatch)
        self.assertFalse(self.output.exists())
        self.assertEqual(self.project.read_bytes(), BASE)

    def test_clean_but_nonidentical_commit_blob_does_not_launch(self):
        def mismatch(command, **kwargs):
            result = self.git(command, **kwargs)
            if command[1] == "show":
                result.stdout = BASE + b"\n"
            return result
        with self.assertRaisesRegex(ValueError, "committed blob"):
            self.engine(expected_sha=SHA, git_runner=mismatch)
        self.assertFalse(self.output.exists())

    def test_second_invocation_cannot_overwrite_evidence(self):
        self.engine()
        before = (self.output / "receipt.json").read_bytes()
        with self.assertRaisesRegex(ValueError, "new evidence"):
            self.guard()
        self.assertEqual((self.output / "receipt.json").read_bytes(), before)

    def test_outside_evidence_path_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "below this project's build"):
            module.ProjectBytesGuard(self.root, self.root / "outside")
        self.assertFalse((self.root / "outside").exists())

    def test_concurrent_source_change_is_not_overwritten(self):
        guard = self.guard()
        self.project.write_bytes(NORMAL)
        original = module.exclusive_bytes
        def write_then_change(path, data):
            original(path, data)
            if path.name == "project-restore.bin":
                self.project.write_bytes(b"concurrent edit")
        with patch.object(module, "exclusive_bytes", side_effect=write_then_change):
            with self.assertRaisesRegex(ValueError, "changed after"):
                guard.finish(True, "ZERO_EXIT_STRICT_DIAGNOSTICS_PASS", 0)
        self.assertEqual(self.project.read_bytes(), b"concurrent edit")
        self.assertEqual(self.receipt()["status"], "CONCURRENT_SOURCE_CHANGE_UNTOUCHED")

    def test_child_log_write_failure_preserves_nonzero_exit(self):
        original = Path.write_text
        def broken(path, data, *args, **kwargs):
            if path.name == "child.stdout.log":
                raise OSError("fixture output write failure")
            return original(path, data, *args, **kwargs)
        with patch.object(Path, "write_text", new=broken):
            result = self.engine(code=23)
        self.assertEqual(result.returncode, 23)
        self.assertIn("output write failure", result.preservation_error)
        self.assertEqual(self.project.read_bytes(), NORMAL)
        self.assertEqual(self.receipt()["child_returncode"], 23)

    def test_child_log_write_failure_blocks_zero_exit_restoration(self):
        original = Path.write_text
        def broken(path, data, *args, **kwargs):
            if path.name == "child.stdout.log":
                raise OSError("fixture output write failure")
            return original(path, data, *args, **kwargs)
        with patch.object(Path, "write_text", new=broken):
            with self.assertRaisesRegex(OSError, "output evidence failed"):
                self.engine()
        self.assertEqual(self.project.read_bytes(), NORMAL)
        self.assertEqual(self.receipt()["child_outcome"], "EVIDENCE_WRITE_FAILED")

    def test_timeout_evidence_failure_does_not_replace_timeout(self):
        original = subprocess.TimeoutExpired(self.command(), 20)
        with patch.object(module.ProjectBytesGuard, "finish", side_effect=OSError("fixture evidence failure")):
            with self.assertRaises(subprocess.TimeoutExpired) as caught:
                self.engine(error=original)
        self.assertIs(caught.exception, original)
        self.assertIn("fixture evidence failure", " ".join(caught.exception.__notes__))
        self.assertEqual(self.project.read_bytes(), NORMAL)

    def test_other_project_path_is_rejected_before_launch(self):
        command = self.command()
        command[command.index("--path") + 1] = str(self.root / "other-project")
        with self.assertRaisesRegex(ValueError, "project path differs"):
            module.run_engine(command, root=self.root, output=self.output, timeout=20,
                              runner=lambda *_args, **_kwargs: self.fail("must not launch"))
        self.assertFalse(self.output.exists())

    def test_stale_engine_log_cannot_prove_a_new_child(self):
        self.log.parent.mkdir(parents=True)
        self.log.write_text("old clean output\n")
        with self.assertRaisesRegex(ValueError, "new engine log"):
            self.engine(log_text=None)
        self.assertEqual(self.calls, [])
        self.assertFalse(self.output.exists())
        self.assertEqual(self.project.read_bytes(), BASE)


if __name__ == "__main__":
    unittest.main(verbosity=2)
