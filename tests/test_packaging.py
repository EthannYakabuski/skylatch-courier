"""Adversarial packaging/provenance fixtures. These are not runtime screenshots."""
from __future__ import annotations

import binascii
import copy
import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import assemble_review as review
import assemble_site as site
import build_achievement_import as achievements
import validate_store as store


def fixture_png(seed: int, width: int = 320, height: int = 480) -> bytes:
    def chunk(kind: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", binascii.crc32(kind + body) & 0xffffffff)
    raw = (b"\x00" + bytes((seed, 80, 120, 255)) * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


class CaptureTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="skylatch-packaging-tests-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.shots = self.root / "marketing/screenshots"
        self.shots.mkdir(parents=True)
        (self.root / "docs").mkdir()
        self.apk = "a" * 64
        (self.root / "docs/build.json").write_text(json.dumps({"artifacts": {"apk": {"sha256": self.apk}}}), encoding="utf-8")
        source = {"kind": "android_apk", "package_name": store.PACKAGE, "apk_sha256": self.apk,
                  "build_evidence": "docs/build.json", "artifact_path": "build/android/test.apk"}
        captures = []
        for profile in sorted(store.PROFILES):
            for view in sorted(store.REQUIRED_VIEWS):
                name = f"{profile}-{view}.png"
                pixels = fixture_png(len(captures) + 1)
                (self.shots / name).write_bytes(pixels)
                digest = hashlib.sha256(pixels).hexdigest()
                captures.append({"path": "marketing/screenshots/" + name,
                    "sha256": digest, "raw_sha256": digest, "width": 320, "height": 480,
                    "profile": profile, "view": view, "source_id": "final", "description": f"Synthetic test fixture {view}",
                    "method": "Synthetic unit-test fixture; never native acceptance", "device_class": "fixture emulator",
                    "captured_at_utc": "2026-11-25T18:00:01+00:00", "capture_started_at_utc": "2026-11-25T18:00:00+00:00",
                    "capture_kind": "android_emulator", "physical_device": False, "pixels_modified": False,
                    "installed_apk_sha256": self.apk, "foreground_package": store.PACKAGE,
                    "state_evidence": {"screen": view, "active_run": view == "active_gameplay"}})
        self.manifest = {"schema_version": 2, "game": "Skylatch Courier", "final_source_id": "final",
                         "sources": {"final": source}, "captures": captures}

    def write(self):
        (self.shots / "provenance.json").write_text(json.dumps(self.manifest), encoding="utf-8")

    def validate(self, staging=False):
        self.write()
        return store.validate_captures(staging, self.root)

    def test_complete_final_coverage_integrity(self):
        result = self.validate()
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(result["final_apk_captures"], 18)

    def test_missing_manifest_never_passes_strict(self):
        with self.assertRaisesRegex(achievements.ValidationError, "missing"):
            store.validate_captures(False, self.root)
        self.assertEqual(store.validate_captures(True, self.root)["status"], "PENDING")

    def test_missing_view_is_not_replaced_by_other_sixth_frame(self):
        self.manifest["captures"][0]["view"] = "settings"
        with self.assertRaisesRegex(achievements.ValidationError, "Missing final-APK"):
            self.validate()
        self.assertEqual(self.validate(True)["status"], "PENDING")

    def test_old_apk_coverage_does_not_count_towards_final(self):
        self.manifest["sources"]["previous"] = copy.deepcopy(self.manifest["sources"]["final"])
        self.manifest["captures"][0]["source_id"] = "previous"
        with self.assertRaisesRegex(achievements.ValidationError, "Missing final-APK"):
            self.validate()

    def test_duplicate_pixels_rejected_even_different_file(self):
        first, second = self.manifest["captures"][:2]
        (self.root / second["path"]).write_bytes((self.root / first["path"]).read_bytes())
        second["sha256"] = second["raw_sha256"] = first["sha256"]
        with self.assertRaisesRegex(achievements.ValidationError, "Duplicate screenshot bytes"):
            self.validate()

    def test_hash_drift_rejected(self):
        self.manifest["captures"][0]["sha256"] = "f" * 64
        with self.assertRaisesRegex(achievements.ValidationError, "differs from captured"):
            self.validate()

    def test_raw_pixel_edit_rejected(self):
        for field, bad in (("raw_sha256", "0" * 64), ("pixels_modified", True)):
            with self.subTest(field=field):
                original = self.manifest["captures"][0][field]
                self.manifest["captures"][0][field] = bad
                with self.assertRaisesRegex(achievements.ValidationError, "unmodified"):
                    self.validate()
                self.manifest["captures"][0][field] = original

    def test_installed_package_identity_rejected(self):
        self.manifest["captures"][0]["installed_apk_sha256"] = "0" * 64
        with self.assertRaisesRegex(achievements.ValidationError, "Installed APK"):
            self.validate()

    def test_other_foreground_app_rejected(self):
        self.manifest["captures"][0]["foreground_package"] = "com.android.launcher"
        with self.assertRaisesRegex(achievements.ValidationError, "foreground"):
            self.validate()

    def test_desktop_render_rejected(self):
        self.manifest["captures"][0]["capture_kind"] = "desktop_runtime"
        with self.assertRaisesRegex(achievements.ValidationError, "Native runtime"):
            self.validate()

    def test_emulator_cannot_claim_physical_hardware(self):
        self.manifest["captures"][0]["physical_device"] = True
        with self.assertRaisesRegex(achievements.ValidationError, "Physical-device"):
            self.validate()

    def test_failure_cannot_be_active_gameplay(self):
        frame = next(c for c in self.manifest["captures"] if c["view"] == "active_gameplay")
        frame["state_evidence"]["active_run"] = False
        with self.assertRaisesRegex(achievements.ValidationError, "no active run"):
            self.validate()

    def test_active_run_cannot_be_settled_results(self):
        frame = next(c for c in self.manifest["captures"] if c["view"] == "results")
        frame["state_evidence"]["active_run"] = True
        with self.assertRaisesRegex(achievements.ValidationError, "still has an active run"):
            self.validate()

    def test_capture_timestamp_must_be_bounded_and_zoned(self):
        for bad in ("2026-11-25T18:00:01", "2026-11-25T18:10:01+00:00", "2026-11-25T17:59:01+00:00"):
            with self.subTest(value=bad):
                self.manifest["captures"][0]["captured_at_utc"] = bad
                with self.assertRaises(achievements.ValidationError):
                    self.validate()

    def test_public_private_path_rejected(self):
        self.manifest["captures"][0]["description"] = "Captured from C:/Users/private-owner/save.json"
        with self.assertRaisesRegex(achievements.ValidationError, "private machine path"):
            self.validate()

    def test_public_primary_source_urls_are_allowed(self):
        store.public_strings({"sources": ["https://developer.android.com/games/pgs/achievements"]})

    def test_path_traversal_rejected(self):
        for bad in ("../outside.png", "C:/external.png", "marketing\\shots.png", "./marketing/shots.png"):
            with self.subTest(path=bad), self.assertRaises(achievements.ValidationError):
                store.contained(self.root, bad)

    def test_hash_in_prose_is_not_build_evidence(self):
        (self.root / "docs/build.json").write_text(json.dumps({"note": "Perhaps " + self.apk}), encoding="utf-8")
        with self.assertRaisesRegex(achievements.ValidationError, "Exact APK hash absent"):
            self.validate()


class AchievementTests(unittest.TestCase):
    def test_archive_adversarial_suite(self):
        result = achievements.self_test()
        self.assertEqual(result["result"], "PASS")
        self.assertGreaterEqual(result["checks"], 33)

    def test_catalog_round_trip_preserves_actual_definitions(self):
        catalog = json.loads((ROOT / "game/catalog.json").read_bytes())
        achievements.validate_catalog(catalog)
        rows = achievements.csv_rows(achievements.metadata_files(catalog)[achievements.META], achievements.META, 7)
        self.assertEqual(len(rows), 20)
        for item, row in zip(catalog["achievements"], rows):
            self.assertEqual(row[0:2], [item["name"], item["description"]])
            self.assertEqual(row[2], "True" if item["type"] == "INCREMENTAL" else "False")
            self.assertEqual(row[3], str(item["steps"]) if item["type"] == "INCREMENTAL" else "")
            self.assertEqual(row[4], "Revealed" if item["revealed"] else "Hidden")
            self.assertEqual(int(row[5]), item["points"])

    def test_catalog_bad_targets_or_points_rejected(self):
        catalog = json.loads((ROOT / "game/catalog.json").read_bytes())
        for field, bad in (("steps", 9), ("points", 12), ("revealed", "true"), ("threshold", True)):
            candidate = copy.deepcopy(catalog)
            candidate["achievements"][1][field] = bad
            with self.subTest(field=field), self.assertRaises(achievements.ValidationError):
                achievements.validate_catalog(candidate)

    def test_worksheet_preserves_owner_ids(self):
        catalog = json.loads((ROOT / "game/catalog.json").read_bytes())
        with tempfile.TemporaryDirectory(prefix="skylatch-import-tests-") as temporary:
            folder = Path(temporary)
            achievements.write_metadata(catalog, folder)
            path = folder / "achievement-id-mapping-and-points.csv"
            contents = path.read_bytes().replace(b"first_post.png,\r\n", b"first_post.png,OWNER_SUPPLIED_ID\r\n")
            path.write_bytes(contents)
            with self.assertRaisesRegex(achievements.ValidationError, "owner-entered IDs"):
                achievements.write_metadata(catalog, folder)
            self.assertEqual(path.read_bytes(), contents)


class ReviewAndSiteTests(unittest.TestCase):
    def test_pending_review_has_no_fake_capture_or_hosting_claim(self):
        context = {"cards": [{"title": "Fixture", "body": "<script>unsafe</script>"}] * 3,
                   "captures": [], "integrity": {"status": "PENDING"}, "native": None,
                   "play_exists": False, "staging": True}
        html, manifest = review.render(context)
        self.assertIn("Native screenshot evidence is pending", html)
        self.assertNotIn("<script>unsafe</script>", html)
        self.assertIn("&lt;script&gt;unsafe&lt;/script&gt;", html)
        self.assertFalse(manifest["assembly_is_deployment"])

    def test_private_public_copy_filters(self):
        for name in (".env", "raw-logs/private.json", "secret.jks", "local.properties", "file.private.json", "__pycache__/item.pyc"):
            with self.subTest(path=name):
                self.assertFalse(site.allowed_public(Path(name)))
        self.assertTrue(site.allowed_public(Path("screenshots/provenance.json")))

    def test_site_assembly_preserves_all_web_bytes(self):
        with tempfile.TemporaryDirectory(prefix="skylatch-site-tests-") as temporary:
            root = Path(temporary)
            target = root / "build/site"
            (target / "play").mkdir(parents=True)
            original = {"index.html": b"<!doctype html>\r\nFixture Web export\n", "index.wasm": b"\0asm-test", "index.pck": b"game-test"}
            for name, contents in original.items():
                (target / "play" / name).write_bytes(contents)
            for folder in ("review", "marketing", "docs", "LICENSES", "game"):
                (root / folder).mkdir()
            for name in ("LICENSE", "NOTICE", "INITIAL_VECTOR_PROMPT.txt", "game/catalog.json"):
                (root / name).write_bytes(b"fixture")
            context = {"cards": [{"title": "A", "body": "B"}] * 3, "captures": [], "integrity": {"status": "PENDING"}, "native": None, "play_exists": True, "staging": True}
            with patch.object(site, "ROOT", root), patch.object(site, "source_identity", return_value={"source_identity": "fixture", "game": "Skylatch Courier"}), patch.object(site, "validate_captures"), patch.object(site, "prepare_context", return_value=context):
                result = site.assemble(target)
            for name, contents in original.items():
                self.assertEqual((target / "play" / name).read_bytes(), contents)
                self.assertEqual(result["web_export_sha256"]["play/" + name], hashlib.sha256(contents).hexdigest())
            self.assertTrue(result["web_bytes_preserved"])


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    if result.wasSuccessful():
        print(f"PACKAGING PASS checks={result.testsRun}")
    raise SystemExit(0 if result.wasSuccessful() else 1)
