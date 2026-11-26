"""Pure mocked Android SDK checks. These tests are not native gameplay evidence."""
import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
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


class ResumeSequenceADB(SequenceADB):
    """The optional Resume tap changes no mocked delivery count."""
    def __init__(self, root, digest):
        super().__init__(root, digest)
        self.resume_inputs = 0
        self.on_resume = None
        self.observation.update(screen="pause", capture_view="pause", active_run=False, paused=True,
                                fullscreen_request={"active": False, "pending": False}, reward_request={},
                                buttons=[{"text": "Resume delivery", "disabled": False,
                                          "rect": [38, 196, 532, 58]}])

    def __call__(self, command, **kwargs):
        args = tuple(command[3:])
        if args[:3] != ("shell", "input", "tap"):
            return super().__call__(command, **kwargs)
        if self.on_call:
            self.on_call(args, self)
        result = FakeADB.__call__(self, command, **kwargs)
        if result.returncode == 0:
            self.resume_inputs += 1
            self.observation.update(screen="play", capture_view="active_gameplay", active_run=True,
                                    paused=False, frame=150, monotonic_msec=11000, utc_unix=1002,
                                    buttons=[{"rect": [480, 20, 90, 52]}])
            self.observation["run"]["time"] = 0.1
            if self.on_resume:
                self.on_resume(self)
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

    def set_daily(self):
        self.plan.update(mode="daily", route_index=-1, route_id="daily-2026-11-26")
        self.fake.observation["run"].update(mode="daily", route_index=-1, route_id="daily-2026-11-26")

    def test_explicit_daily_uses_same_guarded_gestures_and_settled_results(self):
        self.set_daily()
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(record["terminal_observation"]["run"]["mode"], "daily")
        self.assertEqual(len(self.input_calls()), 2)
        self.assertEqual(len([c for c in self.fake.calls if c[:2] == ("shell", "sha256sum")]), 4)
        self.assertEqual(record["evidence_class"], "scripted_native_touch_sequence")

    def test_restored_daily_integral_float_index_is_accepted(self):
        self.set_daily()
        self.fake.observation["run"]["route_index"] = -1.0
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(len(self.input_calls()), 2)

    def test_daily_plan_requires_exact_negative_one_integer(self):
        self.set_daily()
        for value in (0, 59, -2, -1.0, False, "-1"):
            with self.subTest(value=value), self.assertRaises(qa.QAError):
                plan = copy.deepcopy(self.plan)
                plan["route_index"] = value
                sequence.validate_plan(plan)
        self.assertEqual(self.fake.calls, [])

    def test_daily_wrong_runtime_index_never_dispatches(self):
        self.set_daily()
        for index, value in enumerate((0, 0.0, -2, -1.5, False, "-1", float("nan"), float("inf"))):
            with self.subTest(value=value):
                self.plan["label"] = "daily-invalid-index-" + str(index)
                self.fake.observation["run"]["route_index"] = value
                self.aborted(pattern="route index")

    def test_daily_wrong_mode_or_day_is_rejected_before_input(self):
        self.set_daily()
        for index, (mode, route) in enumerate((("campaign", "daily-2026-11-26"),
                                               ("endless", "daily-2026-11-26"),
                                               ("daily", "daily-2026-11-25"))):
            with self.subTest(mode=mode, route=route):
                self.plan["label"] = "daily-mismatch-" + str(index)
                self.fake.observation["run"].update(mode=mode, route_id=route)
                self.aborted(pattern="run or route")

    def test_endless_and_other_plan_modes_remain_rejected(self):
        for mode in ("endless", "practice", "Daily", "", None):
            with self.subTest(mode=mode), self.assertRaises(qa.QAError):
                plan = copy.deepcopy(self.plan)
                plan["mode"] = mode
                sequence.validate_plan(plan)
        with self.assertRaises(qa.QAError):
            sequence.check_observed_route_index(-1, -1, "endless")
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


class PausedResumeTests(unittest.TestCase):
    # Reuse only fixture helpers; the original suite is run once, unchanged.
    tick = SequenceTests.tick
    run_plan = SequenceTests.run_plan
    input_calls = SequenceTests.input_calls
    aborted = SequenceTests.aborted

    def setUp(self):
        SequenceTests.setUp(self)
        self.fake = ResumeSequenceADB(self.root, self.digest)
        self.target.runner = self.fake
        self.plan["resume_from_pause"] = True

    def claim_path(self):
        digest = hashlib.sha256((qa.PACKAGE + "\n" + self.digest + "\n" + self.plan["run_id"]).encode()).hexdigest()
        return self.root / "build/native/sequences/consumed-runs" / (digest + ".json")

    def test_resume_once_before_existing_full_hash_guarded_gestures(self):
        def check(args, fake):
            if args[:3] == ("shell", "input", "tap"):
                claim = json.loads(self.claim_path().read_text())
                self.assertEqual(claim["run_id"], self.plan["run_id"])
                self.assertTrue(claim["consumed_before_input"])
                self.assertRegex(claim["resume_invocation"], r"^[0-9a-f]{32}$")
                receipt = json.loads((self.root / "build/native/sequences/mock-route.json").read_text())
                self.assertEqual(receipt["resume"]["outcome"], "pending_or_uncertain")
                self.assertGreater(self.sync.call_count, 0)
        self.fake.on_call = check
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(self.input_calls(), [("shell", "input", "tap", "360", "314"),
                                             ("shell", "input", "swipe", "360", "600", "360", "600", "1350"),
                                             ("shell", "input", "swipe", "360", "600", "360", "600", "1150")])
        self.assertEqual(self.fake.resume_inputs, 1)
        self.assertEqual(len([c for c in self.fake.calls if c[:2] == ("shell", "sha256sum")]), 5)
        self.assertEqual(record["resume"]["outcome"], "observed_active_checkpoint")
        self.assertTrue(record["after"]["identity_matches_before"])

    def test_false_or_absent_option_preserves_default_paused_rejection(self):
        for value in (False, None):
            with self.subTest(value=value):
                self.plan["label"] += "x"
                if value is None:
                    self.plan.pop("resume_from_pause", None)
                else:
                    self.plan["resume_from_pause"] = value
                self.aborted(pattern="unpaused")

    def test_option_requires_boolean_without_sdk(self):
        for value in (0, 1, "true", None, [], {}):
            with self.subTest(value=value), self.assertRaises(qa.QAError):
                plan = copy.deepcopy(self.plan)
                plan["resume_from_pause"] = value
                sequence.validate_plan(plan)
        self.assertEqual(self.fake.calls, [])

    def test_preexisting_valid_partial_or_foreign_claim_blocks_resume(self):
        path = self.claim_path()
        path.parent.mkdir(parents=True)
        for raw in (b"", b"{", b'{"sequence":"mock-route.json","run_id":"mock-run","consumed_before_input":true}',
                    b'{"resume_invocation":"foreign"}'):
            with self.subTest(raw=raw):
                self.plan["label"] += "x"
                path.write_bytes(raw)
                self.aborted(pattern="consumed sequence")
                self.assertEqual(path.read_bytes(), raw)

    def test_claim_fsync_failure_leaves_claim_and_no_tap(self):
        # Receipt writes also fsync; limit failure to the first claim flush.
        failed = [False]
        def once(*args):
            if self.claim_path().exists() and not failed[0]:
                failed[0] = True
                raise OSError("mock claim fsync failure")
        self.sync.side_effect = once
        self.aborted(pattern="fsync failure")
        self.assertTrue(self.claim_path().exists())

    def test_claim_replacement_before_resume_blocks_tap(self):
        changed = [False]
        def replace(args, fake):
            if self.claim_path().exists() and not changed[0]:
                changed[0] = True
                self.claim_path().write_bytes(b'{"foreign":true}')
        self.fake.on_call = replace
        self.aborted(pattern="claim changed")

    def test_same_bytes_replacement_after_resume_is_not_owned(self):
        def replace(fake):
            path = self.claim_path()
            other = path.with_suffix(".replacement")
            other.write_bytes(path.read_bytes())
            other.replace(path)
        self.fake.on_resume = replace
        self.aborted(1, "claim changed")

    def test_file_identity_survives_windows_creation_timestamp_difference(self):
        actual = sequence.os.fstat
        def changed_timestamp(fd):
            stat = actual(fd)
            return SimpleNamespace(st_dev=stat.st_dev, st_ino=stat.st_ino,
                                   st_ctime_ns=stat.st_ctime_ns + 1000000)
        with mock.patch.object(sequence.os, "fstat", side_effect=changed_timestamp):
            record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(len(self.input_calls()), 3)

    def test_deleted_claim_after_resume_blocks_all_swipes(self):
        self.fake.on_resume = lambda f: self.claim_path().unlink()
        self.aborted(1)

    def test_resume_timeout_is_one_attempt_and_consumes_run(self):
        self.fake.timeout_input = True
        self.aborted(1, "did not complete")
        self.assertTrue(self.claim_path().exists())
        self.fake.timeout_input = False
        self.plan["label"] = "new-label-after-timeout"
        self.aborted(1, "consumed sequence")

    def test_resume_buttons_must_have_safe_unique_visible_bounds(self):
        original = copy.deepcopy(self.fake.observation)
        changes = [lambda o: o["buttons"].append(copy.deepcopy(o["buttons"][0])),
                   lambda o: o["buttons"][0].update(disabled=0),
                   lambda o: o["buttons"][0].update(rect=[38, 196, 532, 39]),
                   lambda o: o["buttons"][0].update(rect=[0, 196, 532, 58]),
                   lambda o: o["buttons"][0].update(rect=[38, 196, 600, 58]),
                   lambda o: o["buttons"][0].update(rect=[38, True, 532, 58]),
                   lambda o: o["buttons"][0].update(rect=[38, 196, float("nan"), 58]),
                   lambda o: o["buttons"].append({"rect": [200, 200, 200, 80]})]
        for index, change in enumerate(changes):
            with self.subTest(index=index):
                self.plan["label"] = "bad-resume-button-" + str(index)
                self.fake.observation = copy.deepcopy(original)
                change(self.fake.observation)
                self.aborted()

    def test_paused_state_and_pending_requests_block_resume(self):
        original = copy.deepcopy(self.fake.observation)
        changes = [lambda o: o.update(held=True), lambda o: o.update(pointer_id=0),
                   lambda o: o.update(active_run=True), lambda o: o["run"].update(grounded=False),
                   lambda o: o["run"].update(status="failed"), lambda o: o["run"].update(delivered=1),
                   lambda o: o["fullscreen_request"].update(pending=True),
                   lambda o: o.update(reward_request={"state": "earned", "run_id": "mock-run"})]
        for index, change in enumerate(changes):
            with self.subTest(index=index):
                self.plan["label"] = "bad-resume-state-" + str(index)
                self.fake.observation = copy.deepcopy(original)
                change(self.fake.observation)
                self.aborted()

    def test_resume_preflight_rechecks_identity_state_and_button(self):
        mutations = [lambda f: setattr(f, "digest", "0" * 64),
                     lambda f: setattr(f, "boot", "other-boot"),
                     lambda f: f.observation["run"].update(id="other-run"),
                     lambda f: f.observation["buttons"][0].update(rect=[40, 196, 532, 58]),
                     lambda f: f.observation["fullscreen_request"].update(pending=True)]
        for index, mutate in enumerate(mutations):
            with self.subTest(index=index):
                # Isolate each durable one-use claim in its own fake fixture.
                case = PausedResumeTests("test_resume_once_before_existing_full_hash_guarded_gestures")
                case.setUp()
                self.addCleanup(case.doCleanups)
                hashes = [0]
                def change(args, fake, mutate=mutate):
                    if args[:2] == ("shell", "sha256sum"):
                        hashes[0] += 1
                        if hashes[0] == 2:
                            mutate(fake)
                case.fake.on_call = change
                case.aborted()

    def test_button_drift_in_final_display_check_blocks_resume(self):
        displays = [0]
        def change(args, fake):
            if args == ("shell", "wm", "density"):
                displays[0] += 1
                if displays[0] == 2:
                    fake.observation["buttons"][0]["rect"][0] += 2
        self.fake.on_call = change
        self.aborted(pattern="geometry changed")

    def test_resume_must_advance_both_frame_and_monotonic(self):
        for field, value in (("frame", 100), ("monotonic_msec", 10000)):
            with self.subTest(field=field):
                case = PausedResumeTests("test_resume_once_before_existing_full_hash_guarded_gestures")
                case.setUp()
                self.addCleanup(case.doCleanups)
                case.fake.on_resume = lambda f, field=field, value=value: f.observation.update({field: value})
                case.aborted(1, "newer active")

    def test_failed_resume_or_changed_checkpoint_never_sends_hold(self):
        changes = [lambda f: f.observation.update(screen="pause", capture_view="pause", paused=True, active_run=False),
                   lambda f: f.observation["run"].update(id="other-run"),
                   lambda f: f.observation["run"].update(delivered=1),
                   lambda f: f.observation.update(held=True, pointer_id=0),
                   lambda f: f.observation["fullscreen_request"].update(pending=True)]
        for index, change in enumerate(changes):
            with self.subTest(index=index):
                case = PausedResumeTests("test_resume_once_before_existing_full_hash_guarded_gestures")
                case.setUp()
                self.addCleanup(case.doCleanups)
                case.fake.on_resume = change
                case.aborted(1)

    def test_budget_expiry_after_resume_prevents_hold(self):
        self.fake.on_resume = lambda f: self.tick(121)
        self.aborted(1, "elapsed-time")

    def test_budget_expiry_in_resume_display_prevents_tap(self):
        displays = [0]
        def delay(args, fake):
            if args == ("shell", "wm", "density"):
                displays[0] += 1
                if displays[0] == 2:
                    self.tick(121)
        self.fake.on_call = delay
        self.aborted(pattern="elapsed-time")

    def test_final_resume_guard_receipt_delay_prevents_tap(self):
        actual = sequence.atomic_json
        pending_saves = [0]
        def delayed(path, data):
            actual(path, data)
            resume = data.get("resume", {})
            if resume.get("outcome") == "pending_or_uncertain" and "dispatch_completed_at_utc" not in resume:
                pending_saves[0] += 1
                if pending_saves[0] == 3:
                    self.tick(121)
        with mock.patch.object(sequence, "atomic_json", side_effect=delayed):
            self.aborted(pattern="elapsed-time")

    def test_pending_ad_during_first_gesture_hash_stops_after_resume(self):
        hashes = [0]
        def change(args, fake):
            if args[:2] == ("shell", "sha256sum"):
                hashes[0] += 1
                if hashes[0] == 3:
                    fake.observation["fullscreen_request"]["pending"] = True
        self.fake.on_call = change
        self.aborted(1, "pending reward")


OBS = ("exec-out", "run-as", qa.PACKAGE, "cat", qa.OBSERVATION)

class PausedSequenceRetryTests(unittest.TestCase):
    setUp = PausedResumeTests.setUp
    tick = PausedResumeTests.tick
    run_plan = PausedResumeTests.run_plan
    input_calls = PausedResumeTests.input_calls
    aborted = PausedResumeTests.aborted
    claim_path = PausedResumeTests.claim_path

    def blank_once_after_resume(self, second=None, during_verify=None):
        fake = self.fake
        reads = []
        claim_bytes = []
        def runner(command, **kwargs):
            args = tuple(command[3:])
            if len(reads) == 1 and args[:2] == ("shell", "sha256sum") and during_verify:
                during_verify()
            result = fake(command, **kwargs)
            if args == OBS and fake.resume_inputs and len(reads) < 2:
                reads.append(kwargs["timeout"])
                self.assertEqual(fake.resume_inputs, 1)
                self.assertTrue(self.claim_path().is_file())
                claim_bytes.append(self.claim_path().read_bytes())
                if len(reads) == 1:
                    return subprocess.CompletedProcess(command, 0, b"", b"")
                self.assertEqual(claim_bytes[0], claim_bytes[1])
                receipts = list((self.root / "build/native/observation-read-diagnostics").rglob("receipt.private.json"))
                self.assertEqual(len(receipts), 1)
                evidence = json.loads(receipts[0].read_text())
                self.assertEqual((self.root / evidence["stdout"]["raw_path"]).read_bytes(), b"")
                self.assertGreater(self.sync.call_count, 0)
                if second:
                    return second(command, result)
            return result
        self.target.runner = runner
        return reads

    def test_blank_after_dispatched_resume_does_not_repeat_resume(self):
        reads = self.blank_once_after_resume()
        record, _ = self.run_plan()
        self.assertEqual(record["outcome"], "observed_terminal_win")
        self.assertEqual(reads, [20, 2])
        self.assertEqual(self.fake.resume_inputs, 1)
        self.assertEqual(self.fake.inputs, 2)
        hashes = [a for a in self.fake.calls if a[:2] == ("shell", "sha256sum")]
        self.assertEqual(len(hashes), 6, "all five original checks plus the retry identity check")

    def test_second_malformed_after_resume_preserves_claim_and_sends_no_hold(self):
        reads = self.blank_once_after_resume(lambda c, r: subprocess.CompletedProcess(c, 0, b"{", b""))
        self.aborted(1, "not valid JSON")
        self.assertEqual(reads, [20, 2])
        self.assertTrue(self.claim_path().is_file())
        self.assertEqual(self.fake.resume_inputs, 1)
        self.assertEqual(self.fake.inputs, 0)

    def test_wrong_run_after_resume_preserves_claim_and_sends_no_hold(self):
        def wrong_run(command, result):
            value = json.loads(result.stdout)
            value["run"]["id"] = "other-run"
            return subprocess.CompletedProcess(command, 0, json.dumps(value).encode(), b"")
        reads = self.blank_once_after_resume(wrong_run)
        self.aborted(1)
        self.assertEqual(reads, [20, 2])
        self.assertTrue(self.claim_path().is_file())
        self.assertEqual(self.fake.inputs, 0)

    def test_budget_expiring_in_retry_verification_blocks_all_holds(self):
        reads = self.blank_once_after_resume(during_verify=lambda: self.tick(121))
        self.aborted(1, "elapsed-time")
        self.assertEqual(reads, [20, 2])
        self.assertTrue(self.claim_path().is_file())
        self.assertEqual(self.fake.resume_inputs, 1)
        self.assertEqual(self.fake.inputs, 0)

if __name__ == "__main__":
    unittest.main()
