"""Pure local mocked SDK tests; never native gameplay acceptance."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import native_qa as qa


class FakeADB:
    def __init__(self, root, digest):
        self.root, self.digest = root, digest
        self.calls = []
        self.boot = "mock-boot-1"
        self.foreground = qa.PACKAGE
        self.activity = ".Main"
        self.extra = ""
        self.timeout_input = False
        self.fail_input = False
        self.observation = {"platform": "Android", "screen": "play", "capture_view": "active_gameplay", "utc_unix": 1000, "active_run": True, "focused": True, "paused": False, "fullscreen_ad": False, "run": {"id": "mock-run", "status": "playing"}}

    def __call__(self, command, **kwargs):
        assert command[:3] == ["mock-adb", "-s", "emulator-5558"]
        args = tuple(command[3:])
        self.calls.append(args)
        records = list((self.root / "build/native/commands").glob("*.json"))
        assert records, "dispatch must be journaled before execution"
        pending = json.loads(records[0].read_text())["commands"][-1]
        assert pending["args"] == list(args) and not pending["completed"]
        data = {
            ("get-state",): "device",
            ("shell", "getprop", "ro.kernel.qemu"): "1",
            ("emu", "avd", "name"): "MockAVD\nOK",
            ("shell", "cat", "/proc/sys/kernel/random/boot_id"): self.boot,
            ("shell", "pm", "path", qa.PACKAGE): "package:/data/app/mock/base.apk",
            ("shell", "sha256sum", "/data/app/mock/base.apk"): self.digest + "  /data/app/mock/base.apk",
            ("shell", "dumpsys", "activity", "activities"): "  mResumedActivity: ActivityRecord{abc u0 " + self.foreground + "/" + self.activity + " t1}\n" + self.extra,
            ("shell", "wm", "size"): "Physical size: 1080x1920\nOverride size: 720x1280",
            ("shell", "wm", "density"): "Physical density: 480\nOverride density: 320",
            ("exec-out", "run-as", qa.PACKAGE, "cat", qa.OBSERVATION): json.dumps(self.observation),
            ("shell", "date", "+%s"): "1001",
            ("exec-out", "run-as", qa.PACKAGE, "cat", qa.PROFILE): '{"version":1,"completed":[]}',
            ("shell", "cmd", "package", "resolve-activity", "--brief", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", qa.PACKAGE): qa.PACKAGE + "/.Main",
        }
        if args[:2] == ("shell", "input"):
            if self.timeout_input:
                raise subprocess.TimeoutExpired(command, kwargs["timeout"])
            if self.fail_input:
                return subprocess.CompletedProcess(command, 1, b"", b"mock failure")
            value = ""
        elif args[:3] in (("shell", "am", "force-stop"), ("shell", "am", "start")):
            value = "Success"
        elif args in data:
            value = data[args]
        else:
            raise AssertionError("Unexpected SDK request: " + repr(args))
        return subprocess.CompletedProcess(command, 0, value.encode(), b"")


class NativeHelperTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.apk = self.root / qa.APK_REL
        self.apk.parent.mkdir(parents=True)
        self.apk.write_bytes(b"Mock APK for pure local tests")
        self.digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        self.session_path = self.root / "build/native/emulator-session.json"
        self.session = {"schema_version": 1, "task": "skylatch-courier", "serial": "emulator-5558", "package_name": qa.PACKAGE, "task_owned": True, "read_only": True, "owner": "nov25-single-run", "avd_name": "MockAVD", "emulator_boot_id": "mock-boot-1", "created_at_utc": "2020-01-01T00:00:00Z"}
        qa.atomic_json(self.session_path, self.session)
        self.fake = FakeADB(self.root, self.digest)
        self.target = qa.AndroidTarget(self.root, "mock-adb", "emulator-5558", self.session_path, self.apk, runner=self.fake)
        self.args = argparse.Namespace(x=10, y=20, x2=30, y2=40, duration_ms=200, expect_view=None)

    def mutations(self):
        return [c for c in self.fake.calls if c[:2] in (("shell", "input"), ("shell", "am"))]

    def test_verified_tap_is_one_ordinary_event(self):
        result = self.target.action("tap", self.args)
        self.assertEqual(self.mutations(), [("shell", "input", "tap", "10", "20")])
        self.assertTrue(result["dispatched"])
        self.assertIn("Command completion only", result["acceptance"])
        journal = json.loads(self.target.journal_path.read_text())
        self.assertEqual(journal["commands"][-1]["outcome"], "succeeded")

    def test_wrong_session_blocks_even_read_commands(self):
        self.session["task_owned"] = 1
        qa.atomic_json(self.session_path, self.session)
        for action in ("tap", "background"):
            with self.subTest(action=action), self.assertRaises(qa.QAError):
                self.target.action(action, self.args)
        self.assertEqual(self.fake.calls, [])

    def test_real_device_serial_is_rejected(self):
        self.target.serial = "physical-device-id"
        with self.assertRaises(qa.QAError):
            self.target.verify()
        self.assertEqual(self.fake.calls, [])

    def test_new_boot_cannot_receive_input(self):
        self.fake.boot = "different-boot"
        for action in ("tap", "background"):
            with self.subTest(action=action), self.assertRaisesRegex(qa.QAError, "boot ID"):
                self.target.action(action, self.args)
        self.assertEqual(self.mutations(), [])

    def test_mismatched_installed_apk_cannot_receive_input(self):
        self.fake.digest = "0" * 64
        for action in ("tap", "background"):
            with self.subTest(action=action), self.assertRaisesRegex(qa.QAError, "Installed APK"):
                self.target.action(action, self.args)
        self.assertEqual(self.mutations(), [])

    def test_other_foreground_app_cannot_receive_input(self):
        self.fake.foreground = "com.example.unrelated"
        for action in ("tap", "background"):
            with self.subTest(action=action), self.assertRaisesRegex(qa.QAError, "foreground"):
                self.target.action(action, self.args)
        self.assertEqual(self.mutations(), [])

    def test_historical_resumed_activity_is_not_current(self):
        self.fake.extra = "  mLastResumedActivity: ActivityRecord{xyz u0 com.example.old/.Main t2}\n"
        self.assertEqual(self.target.verify(), self.digest)

    def test_fresh_gameplay_and_logical_display(self):
        self.assertTrue(self.target.observation("active_gameplay")["active_run"])
        display = self.target.display()
        self.assertEqual((display["width"], display["height"], display["density_dpi"]), (720, 1280, 320))
        self.assertIn("not a physical device", display["measurement"])

    def test_stale_observation_cannot_assert_capture_view(self):
        self.fake.observation["utc_unix"] = 980
        with self.assertRaisesRegex(qa.QAError, "stale"):
            self.target.observation("active_gameplay")

    def test_paused_gameplay_and_active_results_rejected(self):
        self.fake.observation["paused"] = True
        with self.assertRaisesRegex(qa.QAError, "unpaused"):
            self.target.observation("active_gameplay")
        self.fake.observation.update(paused=False, capture_view="results", screen="results")
        with self.assertRaisesRegex(qa.QAError, "Results"):
            self.target.observation("results")

    def test_wrong_view_prevents_targeted_input(self):
        self.args.expect_view = "home"
        with self.assertRaisesRegex(qa.QAError, "Expected live view"):
            self.target.action("tap", self.args)
        self.assertEqual(self.mutations(), [])

    def test_ordinary_controls_reject_stale_ui_without_expected_view(self):
        self.fake.observation["utc_unix"] = 980
        for action in ("tap", "swipe", "back", "background", "stop"):
            with self.subTest(action=action), self.assertRaisesRegex(qa.QAError, "stale"):
                self.target.action(action, self.args)
        self.assertEqual(self.mutations(), [])

    def test_ordinary_controls_reject_fullscreen_or_unfocused_ui(self):
        for field, value in (("fullscreen_ad", True), ("focused", False)):
            prior = self.fake.observation[field]
            self.fake.observation[field] = value
            for action in ("tap", "background"):
                with self.subTest(field=field, action=action), self.assertRaisesRegex(qa.QAError, "focused non-ad"):
                    self.target.action(action, self.args)
            self.fake.observation[field] = prior
        self.assertEqual(self.mutations(), [])

    def test_ordinary_input_rejects_same_package_ad_activity(self):
        self.fake.activity = "com.google.android.libraries.ads.mobile.sdk.common.AdActivity"
        for action in ("tap", "background"):
            with self.subTest(action=action), self.assertRaisesRegex(qa.QAError, "launcher foreground"):
                self.target.action(action, self.args)
        self.assertEqual(self.mutations(), [])

    def test_out_of_bounds_input_is_never_dispatched(self):
        self.args.x = 720
        with self.assertRaisesRegex(qa.QAError, "outside"):
            self.target.action("tap", self.args)
        self.assertEqual(self.mutations(), [])

    def test_unbounded_swipe_is_never_dispatched(self):
        self.args.duration_ms = 3001
        with self.assertRaisesRegex(qa.QAError, "duration"):
            self.target.action("swipe", self.args)
        self.assertEqual(self.mutations(), [])

    def test_bounded_swipe_at_3000ms_is_one_ordinary_event(self):
        self.args.duration_ms = 3000
        self.target.action("swipe", self.args)
        self.assertEqual(self.mutations(), [("shell", "input", "swipe", "10", "20", "30", "40", "3000")])

    def test_timeout_is_persisted_as_uncertain_without_retry(self):
        self.fake.timeout_input = True
        with self.assertRaisesRegex(qa.QAError, "do not automatically retry"):
            self.target.action("tap", self.args)
        self.assertEqual(len(self.mutations()), 1)
        record = json.loads(self.target.journal_path.read_text())["commands"][-1]
        self.assertEqual(record["outcome"], "uncertain")
        self.assertFalse(record["completed"])

    def test_sdk_error_is_recorded_as_failed(self):
        self.fake.fail_input = True
        with self.assertRaisesRegex(qa.QAError, "mock failure"):
            self.target.action("tap", self.args)
        record = json.loads(self.target.journal_path.read_text())["commands"][-1]
        self.assertEqual(record["outcome"], "failed")
        self.assertEqual(record["returncode"], 1)

    def test_background_sends_one_home_event_without_stopping_game(self):
        result = self.target.action("background", self.args)
        self.assertEqual(self.mutations(), [("shell", "input", "keyevent", "KEYCODE_HOME")])
        self.assertTrue(result["dispatched"])
        self.assertIn("Command completion only", result["acceptance"])

    def test_launch_returns_from_background_without_force_stop_or_resume_input(self):
        self.fake.foreground = "com.android.launcher3"
        self.target.action("launch", self.args)
        self.assertEqual(self.mutations(), [("shell", "am", "start", "-W", "-n",
                                            qa.PACKAGE + "/" + qa.PACKAGE + ".Main")])

    def test_background_timeout_is_uncertain_without_automatic_retry(self):
        self.fake.timeout_input = True
        with self.assertRaisesRegex(qa.QAError, "do not automatically retry"):
            self.target.action("background", self.args)
        self.assertEqual(self.mutations(), [("shell", "input", "keyevent", "KEYCODE_HOME")])
        record = json.loads(self.target.journal_path.read_text())["commands"][-1]
        self.assertEqual(record["outcome"], "uncertain")
        self.assertFalse(record["completed"])

    def test_restart_only_resolves_and_launches_verified_game(self):
        self.target.action("restart", self.args)
        self.assertEqual(self.mutations(), [("shell", "am", "force-stop", qa.PACKAGE), ("shell", "am", "start", "-W", "-n", qa.PACKAGE + "/" + qa.PACKAGE + ".Main")])

    def test_profile_is_read_only(self):
        self.assertEqual(self.target.action("profile", self.args)["profile"]["version"], 1)
        self.assertEqual(self.mutations(), [])

    def test_private_path_cannot_escape_project(self):
        with self.assertRaises(qa.QAError):
            qa.relative_file(self.root, "../outside.json", "build/native")
        with self.assertRaises(qa.QAError):
            qa.relative_file(self.root, "marketing/public.json", "build/native")


if __name__ == "__main__":
    unittest.main()
