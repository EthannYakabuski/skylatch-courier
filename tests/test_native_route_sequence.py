"""Pure mocked Android SDK checks. These tests are not native gameplay evidence."""
import copy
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
import native_route_sequence as sequence
from test_native_helpers import FakeADB


class SequenceADB(FakeADB):
    def __init__(self, root, digest):
        super().__init__(root, digest)
        self.inputs = 0
        self.on_input = None
        self.on_call = None
        self.outputs = {}
        self.observation.update(held=False, pointer_id=-1, frame=100, monotonic_msec=10000,
                                viewport=[608.0, 960.0], buttons=[{"rect": [480, 20, 90, 52]}])
        self.observation["run"].update(route_id="route-01", route_index=0, mode="campaign",
                                       delivered=0, grounded=True, time=0.0)

    def __call__(self, command, **kwargs):
        args = tuple(command[3:])
        if self.on_call:
            self.on_call(args, self)
        result = super().__call__(command, **kwargs)
        if args in self.outputs:
            result = subprocess.CompletedProcess(command, 0, self.outputs[args].encode(), b"")
        if args[:2] == ("shell", "input"):
            self.inputs += 1
            self.observation.update(frame=100 + self.inputs * 100, monotonic_msec=10000 + self.inputs * 2000, utc_unix=1002)
            self.observation["run"].update(delivered=self.inputs, time=self.inputs * 2.0)
            if self.inputs == 2:
                self.observation.update(screen="results", capture_view="results", active_run=False, paused=True)
                self.observation["run"]["status"] = "won"
            if self.on_input:
                self.on_input(self)
        return result


class SequenceTests(unittest.TestCase):
    def setUp(self):
        # Verify the fsync calls and pre-dispatch contents without forcing a
        # physical disk flush for thousands of pure mocked SDK observations.
        sync_patch = mock.patch("native_qa.os.fsync")
        self.sync = sync_patch.start()
        self.addCleanup(sync_patch.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        content = b"Mock immutable APK for local mocked tests only"
        self.digest = hashlib.sha256(content).hexdigest()
        self.apk = self.root / "build/android/history" / self.digest / "game.apk"
        self.apk.parent.mkdir(parents=True)
        self.apk.write_bytes(content)
        self.session_path = self.root / "build/native/emulator-session.json"
        self.session = {"schema_version": 1, "task": "skylatch-courier", "serial": "emulator-5558", "package_name": qa.PACKAGE,
                        "task_owned": True, "read_only": True, "owner": "nov25-single-run", "avd_name": "MockAVD",
                        "emulator_boot_id": "mock-boot-1", "created_at_utc": "2020-01-01T00:00:00Z"}
        qa.atomic_json(self.session_path, self.session)
        self.fake = SequenceADB(self.root, self.digest)
        self.target = sequence.SequenceTarget(self.root, "mock-adb", "emulator-5558", self.session_path, self.apk, runner=self.fake)
        self.plan = {"schema_version": 1, "label": "mock-route", "apk_sha256": self.digest,
                     "run_id": "mock-run", "route_id": "route-01", "route_index": 0, "mode": "campaign",
                     "display": {"width": 720, "height": 1280, "density_dpi": 320},
                     "viewport": [608, 960], "content_rect": [0, 48, 720, 1136], "initial_delivered": 0,
                     "max_elapsed_seconds": 120, "checkpoint_timeout_seconds": 4,
                     "gestures": [{"x": 360, "y": 600, "hold_ms": 1350, "expect_delivered": 1},
                                  {"x": 360, "y": 600, "hold_ms": 1150, "expect_delivered": 2}]}
        self.elapsed = 0.0

    def tick(self, seconds):
        self.elapsed += seconds

    def run_plan(self):
        return sequence.run_sequence(self.target, self.plan, clock=lambda: self.elapsed, sleep=self.tick)

    def input_calls(self):
        return [args for args in self.fake.calls if args[:2] == ("shell", "input")]

    def aborted(self, expected_inputs=0, pattern=None):
        record, path = self.run_plan()
        self.assertEqual(record["outcome"], "aborted_or_uncertain")
        self.assertEqual(len(self.input_calls()), expected_inputs)
        self.assertTrue(path.is_file())
        if pattern:
            self.assertRegex(record.get("error", "") + record.get("final_identity_error", ""), pattern)
        return record

    def test_actual_command_shape_boundary_hashes_and_fresh_checkpoints(self):
        record, path = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(self.input_calls(), [("shell", "input", "swipe", "360", "600", "360", "600", "1350"),
                                             ("shell", "input", "swipe", "360", "600", "360", "600", "1150")])
        hashes = [c for c in self.fake.calls if c[:2] == ("shell", "sha256sum")]
        self.assertEqual(len(hashes), 4)
        self.assertTrue(record["after"]["identity_matches_before"])
        self.assertEqual(record["evidence_class"], "scripted_native_touch_sequence")
        self.assertIn("before EVERY gesture", record["artifact_verification_scope"])
        self.assertEqual(record["unused_gestures"], 0)
        self.assertEqual(json.loads(path.read_text())["outcome"], record["outcome"])

    def test_wrong_session_blocks_all_sdk(self):
        self.session["task_owned"] = 1
        qa.atomic_json(self.session_path, self.session)
        self.aborted(pattern="task_owned")
        self.assertEqual(self.fake.calls, [])

    def test_wrong_boot_and_hash_fail_before_input(self):
        self.fake.boot = "different-boot"
        self.aborted(pattern="boot ID")

    def test_wrong_hash_fails_before_input(self):
        self.fake.digest = "0" * 64
        self.aborted(pattern="Installed APK")

    def test_wrong_component_fails_before_input(self):
        self.fake.activity = ".AdActivity"
        self.aborted(pattern="launcher")

    def test_stale_observation_fails_before_input(self):
        self.fake.observation["utc_unix"] = 980
        self.aborted(pattern="stale")

    def test_current_display_change_is_rejected(self):
        self.fake.outputs[("shell", "wm", "size")] = "Physical size: 721x1280"
        self.aborted(pattern="Display differs")

    def test_run_change_during_per_gesture_hash_is_rejected(self):
        hashes = [0]
        def change(args, fake):
            if args[:2] == ("shell", "sha256sum"):
                hashes[0] += 1
                if hashes[0] == 2:
                    fake.observation["run"]["id"] = "new-run-during-verify"
        self.fake.on_call = change
        self.aborted(pattern="run or route")

    def test_ad_component_change_during_per_gesture_hash_is_rejected(self):
        hashes = [0]
        def change(args, fake):
            if args[:2] == ("shell", "sha256sum"):
                hashes[0] += 1
                if hashes[0] == 2:
                    fake.activity = ".AdActivity"
        self.fake.on_call = change
        self.aborted(pattern="launcher")

    def test_ad_flag_change_during_per_gesture_hash_is_rejected(self):
        hashes = [0]
        def change(args, fake):
            if args[:2] == ("shell", "sha256sum"):
                hashes[0] += 1
                if hashes[0] == 2:
                    fake.observation["fullscreen_ad"] = True
        self.fake.on_call = change
        self.aborted(pattern="unpaused|non-ad")

    def test_paused_state_fails_before_input(self):
        self.fake.observation["paused"] = True
        self.aborted(pattern="unpaused")

    def test_fullscreen_ad_fails_before_input(self):
        self.fake.observation["fullscreen_ad"] = True
        self.aborted(pattern="non-ad")

    def test_wrong_run_fails_before_input(self):
        self.fake.observation["run"]["id"] = "another-run"
        self.aborted(pattern="run or route")

    def test_wrong_route_fails_before_input(self):
        self.fake.observation["run"]["route_index"] = 1
        self.aborted(pattern="run or route")

    def test_restored_integral_float_route_index_retains_all_gesture_guards(self):
        self.fake.observation["run"]["route_index"] = 0.0
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(len(self.input_calls()), 2)
        self.assertEqual(len([c for c in self.fake.calls if c[:2] == ("shell", "sha256sum")]), 4)

    def test_observed_route_index_numeric_boundaries(self):
        for value, expected in ((0, 0), (0.0, 0), (59, 59), (59.0, 59)):
            with self.subTest(value=value, expected=expected):
                sequence.check_observed_route_index(value, expected)

    def test_invalid_restored_route_indices_never_dispatch_input(self):
        values = (False, True, "0", "0.0", None, 0.5, float("nan"), float("inf"),
                  float("-inf"), -1, 60.0, 1.0, 10**400)
        for index, value in enumerate(values):
            with self.subTest(value=value):
                self.plan["label"] = "invalid-restored-index-" + str(index)
                self.fake.observation["run"]["route_index"] = value
                self.aborted(pattern="route index")

    def test_plan_route_index_remains_strict_integer(self):
        for value in (0.0, 59.0, False, "0"):
            with self.subTest(value=value), self.assertRaises(qa.QAError):
                plan = copy.deepcopy(self.plan)
                plan["route_index"] = value
                sequence.validate_plan(plan)
        self.assertEqual(self.fake.calls, [])

    def test_missed_landing_aborts_without_retry(self):
        self.fake.on_input = lambda f: f.observation["run"].update(delivered=0)
        record = self.aborted(1, "Landed without")
        self.assertTrue(record["after"]["identity_matches_before"])

    def test_native_failure_aborts_without_another_touch(self):
        self.fake.on_input = lambda f: f.observation["run"].update(status="failed")
        self.aborted(1, "Actual native route failed")

    def test_won_but_unsettled_save_retry_is_not_success(self):
        def unsettled(fake):
            fake.observation.update(screen="save_retry", capture_view="save_retry", active_run=False, paused=True)
            fake.observation["run"]["status"] = "won"
        self.fake.on_input = unsettled
        self.aborted(1, "settled results")

    def test_input_timeout_is_uncertain_and_final_hash_still_checked_once(self):
        self.fake.timeout_input = True
        record = self.aborted(1, "do not automatically retry")
        self.assertTrue(record["after"]["identity_matches_before"])
        self.assertEqual(len([c for c in self.fake.calls if c[:2] == ("shell", "sha256sum")]), 3)
        journal = json.loads(self.target.journal_path.read_text())
        self.assertEqual([c for c in journal["commands"] if c["args"][:2] == ["shell", "input"]][0]["outcome"], "uncertain")

    def test_guard_and_sequence_receipts_exist_before_input(self):
        def check(args, fake):
            if args[:2] == ("shell", "input"):
                record = json.loads((self.root / "build/native/sequences/mock-route.json").read_text())
                self.assertEqual(record["steps"][-1]["outcome"], "pending_or_uncertain")
                self.assertEqual(len(list((self.root / "build/native/sequences/consumed-runs").glob("*.json"))), 1)
                self.assertGreater(self.sync.call_count, 0)
        self.fake.on_call = check
        self.run_plan()

    def test_label_and_run_cannot_be_replayed(self):
        self.run_plan()
        previous = len(self.input_calls())
        with self.assertRaisesRegex(qa.QAError, "label already used"):
            self.run_plan()
        self.assertEqual(len(self.input_calls()), previous)
        self.plan["label"] = "second-label"
        self.fake.observation.update(screen="play", capture_view="active_gameplay", active_run=True, paused=False)
        self.fake.observation["run"].update(status="playing", delivered=0)
        self.aborted(previous, "consumed sequence")

    def test_final_installed_hash_mismatch_invalidates_terminal_win(self):
        self.fake.on_input = lambda f: setattr(f, "digest", "0" * 64) if f.inputs == 2 else None
        record = self.aborted(2, "Installed APK")
        self.assertIn("final_identity_error", record)

    def test_session_change_after_touch_aborts(self):
        def change(fake):
            self.session["created_at_utc"] = "2021-01-01T00:00:00Z"
            qa.atomic_json(self.session_path, self.session)
        self.fake.on_input = change
        self.aborted(1, "session")

    def test_boot_change_after_touch_aborts(self):
        self.fake.on_input = lambda f: setattr(f, "boot", "rebooted")
        self.aborted(1, "boot")

    def test_no_extra_gesture_after_early_win(self):
        def win(fake):
            fake.observation.update(screen="results", capture_view="results", active_run=False, paused=True)
            fake.observation["run"]["status"] = "won"
        self.fake.on_input = win
        record, _ = self.run_plan()
        self.assertEqual(len(self.input_calls()), 1)
        self.assertEqual(record["unused_gestures"], 1)
        self.assertEqual(record["outcome"], "observed_terminal_win")

    def test_no_extra_touch_after_progress_skip(self):
        self.fake.on_input = lambda f: f.observation["run"].update(delivered=2)
        self.aborted(1, "skipped")

    def test_release_observation_must_postdate_sdk_completion(self):
        self.fake.on_input = lambda f: f.observation.update(utc_unix=1000, held=True, pointer_id=0)
        self.aborted(1, "observation limit|timed out")

    def test_bounded_readonly_poll_then_grounded_checkpoint(self):
        polls = [0]
        def input_event(fake):
            if fake.inputs == 1:
                fake.observation.update(utc_unix=1000, held=True, pointer_id=0)
        def observed(args, fake):
            if fake.inputs == 1 and args[:2] == ("exec-out", "run-as"):
                polls[0] += 1
                if polls[0] == 2:
                    fake.observation.update(utc_unix=1002, held=False, pointer_id=-1)
        self.fake.on_input, self.fake.on_call = input_event, observed
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(len(record["steps"][0]["observations"]), 2)

    def test_pointer_still_held_in_new_observation_aborts(self):
        self.fake.on_input = lambda f: f.observation.update(held=True, pointer_id=0)
        self.aborted(1, "pointer remains held")

    def test_global_time_budget_aborts_no_later_touch(self):
        self.fake.on_input = lambda f: self.tick(121)
        self.aborted(1, "elapsed-time")

    def test_budget_expiring_during_final_display_check_prevents_input(self):
        displays = [0]
        def delay(args, fake):
            if args == ("shell", "wm", "density"):
                displays[0] += 1
                if displays[0] == 2:
                    self.tick(121)
        self.fake.on_call = delay
        self.aborted(pattern="elapsed-time")

    def test_delayed_matching_checkpoint_cannot_trigger_next_touch(self):
        def delay(args, fake):
            if fake.inputs == 1 and args[:2] == ("exec-out", "run-as"):
                self.tick(5)
        self.fake.on_call = delay
        self.aborted(1, "checkpoint timed out")

    def test_exhausted_plan_does_not_claim_win(self):
        self.plan["gestures"] = self.plan["gestures"][:1]
        self.aborted(1, "exhausted")

    def test_visible_ui_button_is_excluded(self):
        self.fake.observation["buttons"].append({"rect": [280, 440, 100, 100]})
        self.aborted(pattern="UI button")

    def test_physical_hud_point_is_excluded(self):
        self.plan["gestures"][0]["y"] = 100
        self.aborted(pattern="physical center")

    def test_viewport_change_is_rejected(self):
        self.fake.observation["viewport"] = [540, 960]
        self.aborted(pattern="Viewport differs")

    def test_unknown_and_unsafe_schema_fields_are_rejected_without_sdk(self):
        mutations = [lambda p: p.update(solver=True), lambda p: p.update(mode="endless"),
                     lambda p: p.update(max_elapsed_seconds=151), lambda p: p.update(schema_version=True),
                     lambda p: p["gestures"][0].update(x=True), lambda p: p["gestures"][0].update(hold_ms=3001),
                     lambda p: p["gestures"][0].update(expect_delivered=2), lambda p: p["gestures"][0].update(kind="tap"),
                     lambda p: p.update(gestures=p["gestures"] * 9), lambda p: p.update(content_rect=[0, 0, 720, 1280])]
        for mutate in mutations:
            plan = copy.deepcopy(self.plan)
            mutate(plan)
            with self.subTest(plan=plan), self.assertRaises(qa.QAError):
                sequence.validate_plan(plan)
        self.assertEqual(self.fake.calls, [])

    def test_duplicate_and_nonfinite_json_rejected(self):
        path = self.root / "bad.json"
        for data in ('{"schema_version":1,"schema_version":1}', '{"x":NaN}', '{"x":Infinity}'):
            path.write_text(data)
            with self.subTest(data=data), self.assertRaises(qa.QAError):
                sequence.read_plan(path)

    def test_mutable_apk_location_is_rejected_without_sdk(self):
        self.target.apk = self.root / qa.APK_REL
        with self.assertRaisesRegex(qa.QAError, "immutable"):
            self.run_plan()
        self.assertEqual(self.fake.calls, [])


if __name__ == "__main__":
    unittest.main()
