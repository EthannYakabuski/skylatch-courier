"""Capture-tool tests with synthetic temporary PNGs; never Android evidence."""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tests"))
import capture_android as capture
from build_achievement_import import ValidationError
from test_packaging import fixture_png


class FakeTarget:
    def __init__(self, digest):
        self.digest = digest
        self.pixels = fixture_png(62)
        self.observed = {"schema": 1, "platform": "Android", "screen": "play",
            "capture_view": "active_gameplay", "active_run": True, "focused": True,
            "fullscreen_ad": False, "paused": False, "run": {"id": "fixture-run", "status": "playing"}}
        self.after = None
        self.observation_count = 0
        self.display_value = {"width": 320, "height": 480, "density_dpi": 120,
                              "logical_diagonal_inches": 4.807, "measurement": "Test fixture only"}
        self.foreground = capture.PACKAGE
        self.calls = []

    def verify(self, foreground=True):
        return self.digest

    def display(self):
        return copy.deepcopy(self.display_value)

    def observation(self, expected_view):
        self.observation_count += 1
        return copy.deepcopy(self.after if self.after is not None and self.observation_count > 1 else self.observed)

    def foreground_package(self):
        return self.foreground

    def call(self, *args, timeout=20):
        self.calls.append(args)
        if args != ("exec-out", "screencap", "-p"):
            raise AssertionError("Only a mocked framebuffer read is supported")
        return self.pixels


class NativeCaptureTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="skylatch-capture-fixtures-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.apk = self.root / "build/android/skylatch-courier-test.apk"
        self.apk.parent.mkdir(parents=True)
        self.apk.write_bytes(b"Synthetic capture-test artifact; not an Android APK")
        self.digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        self.target = FakeTarget(self.digest)
        (self.root / "docs").mkdir()
        (self.root / "docs/android-package-evidence.json").write_text(json.dumps({"sha256": self.digest}), encoding="utf-8")
        self.manifest = self.root / "marketing/screenshots/provenance.json"

    def take(self, **changes):
        args = {"label": "fixture", "profile": "phone", "view": "active_gameplay",
                "description": "Synthetic temporary unit-test fixture; not native evidence",
                "apk_path": self.apk, "final": True, "root": self.root}
        args.update(changes)
        return capture.record_capture(self.target, **args)

    def test_raw_bytes_and_final_source_are_preserved(self):
        result = self.take()
        self.assertEqual((self.root / result["path"]).read_bytes(), self.target.pixels)
        self.assertEqual(result["raw_sha256"], result["sha256"])
        self.assertFalse(result["pixels_modified"])
        manifest = json.loads(self.manifest.read_text())
        self.assertEqual(manifest["final_source_id"], result["source_id"])
        self.assertEqual(manifest["sources"][result["source_id"]]["apk_sha256"], self.digest)
        self.assertEqual(self.target.calls, [("exec-out", "screencap", "-p")])

    def test_wrong_live_view_never_writes_manifest(self):
        self.target.observed["capture_view"] = "results"
        with self.assertRaisesRegex(ValidationError, "differs"):
            self.take()
        self.assertFalse(self.manifest.exists())
        self.assertEqual(self.target.calls, [])

    def test_no_active_gameplay_and_paused_gameplay_rejected(self):
        for field, value in (("active_run", False), ("paused", True), ("fullscreen_ad", True), ("focused", False)):
            with self.subTest(field=field):
                original = self.target.observed[field]
                self.target.observed[field] = value
                with self.assertRaises(ValidationError):
                    self.take()
                self.target.observed[field] = original
        self.assertFalse(self.manifest.exists())

    def test_active_results_rejected(self):
        self.target.observed.update(screen="results", capture_view="results")
        with self.assertRaisesRegex(ValidationError, "Results"):
            self.take(view="results")
        self.assertFalse(self.manifest.exists())

    def test_changed_run_during_capture_rejected(self):
        self.target.after = copy.deepcopy(self.target.observed)
        self.target.after["run"]["id"] = "different-run"
        with self.assertRaisesRegex(ValidationError, "changed during capture"):
            self.take()
        self.assertFalse(self.manifest.exists())

    def test_invalid_png_crc_rejected(self):
        self.target.pixels = self.target.pixels[:-1] + b"X"
        with self.assertRaisesRegex(ValidationError, "CRC"):
            self.take()
        self.assertFalse(self.manifest.exists())

    def test_display_size_and_profile_label_verified(self):
        self.target.display_value["width"] = 480
        with self.assertRaisesRegex(ValidationError, "dimensions"):
            self.take()
        self.target.display_value["width"] = 320
        with self.assertRaisesRegex(ValidationError, "profile|label"):
            self.take(profile="tablet7")
        self.assertFalse(self.manifest.exists())

    def test_installed_hash_drift_rejected(self):
        self.target.digest = "f" * 64
        with self.assertRaisesRegex(ValidationError, "installed APK"):
            self.take()
        self.assertFalse(self.manifest.exists())

    def test_duplicate_pixels_do_not_update_manifest(self):
        self.take()
        original = self.manifest.read_bytes()
        with self.assertRaisesRegex(ValidationError, "Duplicate screenshot"):
            self.take(label="different-label")
        self.assertEqual(self.manifest.read_bytes(), original)

    def test_duplicate_label_preserves_prior_observation(self):
        first = self.take()
        image = self.root / first["path"]
        original = image.read_bytes()
        with self.assertRaisesRegex(ValidationError, "already exists"):
            self.take()
        self.assertEqual(image.read_bytes(), original)

    def test_diagnostic_stays_outside_public_evidence(self):
        result = self.take(diagnostic=True, final=False)
        self.assertTrue(result["diagnostic_only"])
        self.assertTrue(result["path"].startswith("build/native/observations/"))
        self.assertFalse(self.manifest.exists())
        self.assertEqual(self.target.observation_count, 0)

    def test_diagnostic_cannot_declare_final(self):
        with self.assertRaisesRegex(ValidationError, "cannot declare final"):
            self.take(diagnostic=True)
        self.assertFalse(self.manifest.exists())

    def test_existing_manifest_lock_is_never_removed(self):
        lock = self.manifest.with_suffix(".lock")
        lock.parent.mkdir(parents=True)
        lock.write_text("Another capture owns this lock")
        with self.assertRaises(FileExistsError):
            self.take()
        self.assertEqual(lock.read_text(), "Another capture owns this lock")
        self.assertFalse(self.manifest.exists())

    def test_history_remains_separate_when_final_source_changes(self):
        first = self.take()
        old = json.loads(self.manifest.read_text())
        self.apk.write_bytes(b"Second synthetic capture-test artifact")
        self.target.digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        self.target.pixels = fixture_png(63)
        (self.root / "docs/android-package-evidence.json").write_text(json.dumps({"artifacts": [self.digest, self.target.digest]}), encoding="utf-8")
        second = self.take(label="second-artifact")
        final = json.loads(self.manifest.read_text())
        self.assertEqual(len(final["sources"]), 2)
        self.assertEqual(final["sources"][first["source_id"]], old["sources"][first["source_id"]])
        self.assertEqual(final["final_source_id"], second["source_id"])
        self.assertEqual(len(final["captures"]), 2)


if __name__ == "__main__":
    unittest.main()
