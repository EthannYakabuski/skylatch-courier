"""Pure local mocked SDK tests; never native gameplay acceptance."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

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


OBS = ("exec-out", "run-as", qa.PACKAGE, "cat", qa.OBSERVATION)

class ObservationRetryTests(unittest.TestCase):
    setUp = NativeHelperTests.setUp
    mutations = NativeHelperTests.mutations

    def feed(self, outputs, on_second=None):
        fake = self.fake
        reads = []
        def runner(command, **kwargs):
            result = fake(command, **kwargs)
            if tuple(command[3:]) != OBS:
                return result
            reads.append(kwargs["timeout"])
            if len(reads) == 2:
                receipts = list((self.root / "build/native/observation-read-diagnostics").rglob("receipt.private.json"))
                self.assertEqual(len(receipts), 1, "durable exact first diagnostic must precede reread")
                evidence = json.loads(receipts[0].read_text())
                first = evidence["stdout"]
                raw = (self.root / first["raw_path"]).read_bytes()
                self.assertEqual(hashlib.sha256(raw).hexdigest(), first["sha256"])
                self.assertEqual(len(raw), first["bytes"])
                self.assertTrue(first["raw_complete"])
                if on_second: on_second()
            if outputs:
                item = outputs.pop(0)
                if isinstance(item, Exception): raise item
                if isinstance(item, tuple): return subprocess.CompletedProcess(command, *item)
                return subprocess.CompletedProcess(command, 0, item, b"")
            return result
        self.target.runner = runner
        return reads

    def test_empty_then_valid_keeps_single_input(self):
        reads = self.feed([b""])
        result = self.target.action("tap", self.args)
        self.assertTrue(result["dispatched"])
        self.assertEqual(reads, [20, 2])
        self.assertEqual(self.mutations(), [("shell", "input", "tap", "10", "20")])
        hashes = [a for a in self.fake.calls if a[:2] == ("shell", "sha256sum")]
        self.assertEqual(len(hashes), 2, "original and retry identity verification remain")

    def test_ascii_whitespace_preserved_exactly(self):
        raw = b" \t\r\n\v\f"
        reads = self.feed([raw])
        self.target.action("tap", self.args)
        evidence = json.loads(next((self.root / "build/native/observation-read-diagnostics").rglob("receipt.private.json")).read_text())
        self.assertEqual((self.root / evidence["stdout"]["raw_path"]).read_bytes(), raw)
        self.assertEqual(reads, [20, 2])

    def test_second_empty_is_terminal_without_input(self):
        reads = self.feed([b"", b"\n"])
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20, 2]); self.assertEqual(self.mutations(), [])

    def test_unknown_nonempty_and_truncated_json_never_retry(self):
        for raw in (b'{"screen":', b'{bad}', b'{}junk', b'Permission denied', b'\x00', b'\xef\xbb\xbf', b'\xc2\xa0', b'\xff'):
            with self.subTest(raw=raw):
                reads = self.feed([raw])
                with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
                self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_stderr_even_with_exit_zero_is_terminal(self):
        reads = self.feed([(0, b"", b"Security exception: denied")])
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])
        receipt = json.loads(next((self.root / "build/native/observation-read-diagnostics").rglob("receipt.private.json")).read_text())
        self.assertEqual((self.root / receipt["stderr"]["raw_path"]).read_bytes(), b"Security exception: denied")

    def test_nonzero_never_retry(self):
        reads = self.feed([(1, b"", b"permission denied")])
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_timeout_never_retry(self):
        reads = self.feed([subprocess.TimeoutExpired("mock", 20)])
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_bad_valid_documents_are_terminal(self):
        variants = [[], {**self.fake.observation, "utc_unix": 1},
                    {**self.fake.observation, "platform": "Web"},
                    {**self.fake.observation, "focused": False},
                    {**self.fake.observation, "fullscreen_ad": True},
                    {**self.fake.observation, "active_run": "true"}]
        for value in variants:
            with self.subTest(value=value):
                reads = self.feed([json.dumps(value).encode()])
                with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
                self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_second_read_semantic_failures_remain_terminal(self):
        variants = [{"utc_unix": 1}, {"capture_view": "home"},
                    {"focused": False}, {"fullscreen_ad": True}]
        for change in variants:
            with self.subTest(change=change):
                case = ObservationRetryTests("test_second_read_semantic_failures_remain_terminal")
                case.setUp(); self.addCleanup(case.doCleanups)
                case.args.expect_view = "active_gameplay"
                raw = json.dumps({**case.fake.observation, **change}).encode()
                reads = case.feed([b"", raw])
                with case.assertRaises(qa.QAError): case.target.action("tap", case.args)
                self.assertEqual(reads, [20, 2]); self.assertEqual(case.mutations(), [])

    def test_second_read_transport_failures_never_get_a_third_read(self):
        outputs = [subprocess.TimeoutExpired("mock", 2), (1, b"", b"denied"),
                   (0, b"", b"Security exception")]
        for output in outputs:
            with self.subTest(output=output):
                case = ObservationRetryTests("test_second_read_transport_failures_never_get_a_third_read")
                case.setUp(); self.addCleanup(case.doCleanups)
                reads = case.feed([b"", output])
                with case.assertRaises(qa.QAError): case.target.action("tap", case.args)
                self.assertEqual(reads, [20, 2]); self.assertEqual(case.mutations(), [])

    def test_identity_change_aborts_before_reread(self):
        reads = self.feed([b""])
        original = self.target._observation_diagnostic
        def persist_and_change(*args):
            original(*args)
            self.fake.boot = "different-boot"
        with mock.patch.object(self.target, "_observation_diagnostic", persist_and_change):
            with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_foreground_change_after_retry_is_terminal(self):
        reads = self.feed([b""], on_second=lambda: setattr(self.fake, "foreground", "other.package"))
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20, 2]); self.assertEqual(self.mutations(), [])

    def test_evidence_write_failure_prevents_retry(self):
        reads = self.feed([b""])
        with mock.patch.object(self.target, "_observation_diagnostic", side_effect=OSError("mock disk full")):
            with self.assertRaises(OSError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_unverified_read_does_not_acquire_retry_permission(self):
        reads = self.feed([b""])
        with self.assertRaises(qa.QAError): self.target.observation()
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

    def test_oversized_whitespace_does_not_retry(self):
        reads = self.feed([b" " * 65537])
        with self.assertRaises(qa.QAError): self.target.action("tap", self.args)
        self.assertEqual(reads, [20]); self.assertEqual(self.mutations(), [])

if __name__ == "__main__":
    unittest.main()
