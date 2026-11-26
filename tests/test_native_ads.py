"""Mocked AdActivity boundaries; no SDK, emulator input or ad acceptance."""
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
import native_ad_qa as ad
from native_qa import PACKAGE, PROFILE, QAError, atomic_json
from test_packaging import fixture_png


class FakeAdTarget:
    def __init__(self, root):
        self.root = root
        self.serial = "emulator-5558"
        self.apk_sha256 = "a" * 64
        self.session = {"emulator_boot_id": "fixture-boot", "ad_activity_component": ad.AD_ACTIVITY,
                        "ad_component_verified_from": "final_apk_manifest"}
        self.component = PACKAGE + "/com.godot.game.GodotApp"
        self.game_view = "failed"
        self.refuse_game_observation = False
        self.state = {"schema": 1, "revision": 5, "active": {"run_id": "route-1", "status": "failed",
                      "checkpoint": {"x": 1}, "continuation_used": False}, "reward": {},
                      "settled": {"run-3": {"outcome": "completed"}}}
        self.cadence = {"round_count": 3, "consumed_round": 0, "completed_ids": {"run-3": 3}}
        self.pending_schema = 1
        self.corrupt_profile = False
        self.inputs = []
        self.timeout_input = False
        self.display_value = {"width": 320, "height": 480, "density_dpi": 120,
                              "logical_diagonal_inches": 4.807, "measurement": "Mock fixture only"}

    def verify(self, foreground=True):
        return self.apk_sha256

    def foreground_component(self):
        return self.component

    def game_observation(self):
        if self.refuse_game_observation:
            raise AssertionError("Paused Godot telemetry must not be read during AdActivity")
        return {"screen": self.game_view, "focused": True, "fullscreen_ad": False}

    def display(self):
        return copy.deepcopy(self.display_value)

    def text(self, *args):
        if args == ("exec-out", "run-as", PACKAGE, "cat", PROFILE):
            payload = json.dumps(self.state)
            digest = "f" * 64 if self.corrupt_profile else hashlib.sha256(payload.encode()).hexdigest()
            return json.dumps({"format": "skylatch-profile-v1", "payload": payload, "sha256": digest})
        if args == ("exec-out", "run-as", PACKAGE, "cat", ad.PENDING):
            return json.dumps({"schema_version": self.pending_schema, "ad_cadence": self.cadence})
        raise AssertionError("Unexpected mocked read: " + repr(args))

    def call(self, *args, timeout=20):
        if args == ("exec-out", "screencap", "-p"):
            return fixture_png(51 if self.component == ad.AD_ACTIVITY else 52)
        if args[:2] == ("shell", "input") or args[:3] == ("shell", "am", "force-stop"):
            records = list((self.root / "build/native/ads").glob("*/ad-*.json"))
            assert any(json.loads(p.read_text()).get("control_state") == "dispatch_pending_or_uncertain" for p in records), "Control must be durably consumed before dispatch"
            self.inputs.append(args)
            if self.timeout_input:
                raise QAError("Mock SDK timeout; outcome uncertain")
            return b""
        raise AssertionError("Unexpected mocked command: " + repr(args))


class NativeAdTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="skylatch-ad-fixtures-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.target = FakeAdTarget(self.root)

    def prepare(self, kind="rewarded"):
        if kind == "interstitial":
            self.target.game_view = "results"
            self.target.state["active"] = {}
        request = ad.arm(self.target, kind)
        self.arm_path = self.root / request["arm_path"]
        if kind == "rewarded":
            self.target.state["revision"] = 6
            self.target.state["reward"] = {"token": "route-1:reward:6", "run_id": "route-1", "state": "requested", "earned": False}
        else:
            self.target.cadence["consumed_round"] = 3
        self.target.component = ad.AD_ACTIVITY
        self.target.refuse_game_observation = True
        return request

    def frame(self, kind="rewarded"):
        self.prepare(kind)
        result = ad.inspect_ad(self.target, self.arm_path)
        self.frame_path = self.root / result["frame_path"]
        return result

    def close(self, **changes):
        arguments = {"x": 300, "y": 20, "observed_close": True}
        arguments.update(changes)
        return ad.control_ad(self.target, "close", self.frame_path, **arguments)

    def alter_json(self, path, **changes):
        value = json.loads(path.read_text())
        value.update(changes)
        atomic_json(path, value)

    def test_private_raw_ad_frame_without_godot_freshness_claim(self):
        frame = self.frame()
        self.assertFalse(frame["godot_observation_read"])
        self.assertFalse(frame["game_telemetry_freshness_claimed"])
        self.assertFalse(frame["store_evidence"])
        self.assertEqual((self.root / frame["path"]).read_bytes(), fixture_png(51))
        self.assertFalse((self.root / "marketing/screenshots/provenance.json").exists())
        self.assertEqual(self.target.inputs, [])

    def test_godot_integral_number_reward_request_roundtrip(self):
        # Synthetic JSON fixture matching Godot's numeric representation, not an
        # engine/native acceptance claim. The checksum covers the decimal bytes.
        self.target.state = json.loads(json.dumps(self.target.state), parse_int=float)
        self.target.state["revision"] = 48.0
        before = self.target.text("exec-out", "run-as", PACKAGE, "cat", PROFILE)
        request = ad.arm(self.target, "rewarded")
        self.assertEqual(request["profile_revision_before"], 48)
        self.assertIs(type(request["profile_revision_before"]), int)
        self.assertEqual(request["profile_sha256_before"], ad.sha(before.encode()))
        self.assertEqual(self.target.text("exec-out", "run-as", PACKAGE, "cat", PROFILE), before)
        self.target.state["revision"] = 49.0
        self.target.state["reward"] = {"token": "route-1:reward:49", "run_id": "route-1", "state": "requested", "earned": False}
        self.assertFalse(ad.request_binding(self.target, request)["earned"])
        self.target.state["reward"].update(state="earned", earned=True)
        self.assertTrue(ad.request_binding(self.target, request)["earned"])
        self.assertEqual(self.target.inputs, [])

    def test_godot_integral_number_interstitial_roundtrip(self):
        self.target.state = json.loads(json.dumps(self.target.state), parse_int=float)
        self.target.cadence = json.loads(json.dumps(self.target.cadence), parse_int=float)
        self.target.pending_schema = 1.0
        self.target.game_view = "results"
        self.target.state["active"] = {}
        before = self.target.text("exec-out", "run-as", PACKAGE, "cat", ad.PENDING)
        request = ad.arm(self.target, "interstitial")
        self.assertIs(type(request["round_count"]), int)
        self.assertEqual(request["platform_journal_sha256_before"], ad.sha(before.encode()))
        self.assertEqual(self.target.text("exec-out", "run-as", PACKAGE, "cat", ad.PENDING), before)
        self.target.cadence["consumed_round"] = 3.0
        binding = ad.request_binding(self.target, request)
        self.assertEqual(binding["consumed_round"], 3)
        self.assertEqual(binding["run_id"], "run-3")
        self.assertIsNone(binding["sdk_request_token"])
        self.assertEqual(self.target.inputs, [])

    def test_observed_unearned_close_sends_exactly_one_tap(self):
        self.frame()
        result = self.close(require_earned=False)
        self.assertEqual(self.target.inputs, [("shell", "input", "tap", "300", "20")])
        self.assertFalse(result["dismissal_verified"])
        self.assertFalse(result["reward_granted_by_helper"])

    def test_earned_stop_only_targets_own_package(self):
        self.frame()
        self.target.state["reward"].update(state="earned", earned=True)
        result = ad.control_ad(self.target, "stop", self.frame_path, require_earned=True)
        self.assertEqual(self.target.inputs, [("shell", "am", "force-stop", PACKAGE)])
        self.assertTrue(result["binding_before_control"]["earned"])

    def test_same_package_wrong_activity_rejected(self):
        self.frame()
        self.target.component = PACKAGE + "/com.example.OtherActivity"
        with self.assertRaisesRegex(QAError, "AdActivity"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_other_package_ad_activity_rejected(self):
        self.frame()
        self.target.component = "com.example.other/com.google.android.libraries.ads.mobile.sdk.common.AdActivity"
        with self.assertRaisesRegex(QAError, "AdActivity"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_legacy_manifest_component_rejected_before_arm(self):
        self.target.session["ad_activity_component"] = PACKAGE + "/com.google.android.gms.ads.AdActivity"
        with self.assertRaisesRegex(QAError, "manifest"):
            ad.arm(self.target, "rewarded")
        self.assertEqual(self.target.inputs, [])

    def test_legacy_runtime_component_rejected_before_inspect_and_close(self):
        self.prepare()
        self.target.component = PACKAGE + "/com.google.android.gms.ads.AdActivity"
        with self.assertRaisesRegex(QAError, "AdActivity"):
            ad.inspect_ad(self.target, self.arm_path)
        self.target.component = ad.AD_ACTIVITY
        frame = ad.inspect_ad(self.target, self.arm_path)
        self.assertEqual(frame["foreground_component"],
                         PACKAGE + "/com.google.android.libraries.ads.mobile.sdk.common.AdActivity")
        self.frame_path = self.root / frame["frame_path"]
        self.target.component = PACKAGE + "/com.google.android.gms.ads.AdActivity"
        with self.assertRaisesRegex(QAError, "AdActivity"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_same_package_lookalike_activity_names_rejected(self):
        self.frame()
        for component in (ad.AD_ACTIVITY + "Alias", ad.AD_ACTIVITY + "$Nested",
                          PACKAGE + "/com.example.AdActivity",
                          PACKAGE + "/com.godot.game.GodotApp"):
            self.target.component = component
            with self.subTest(component=component), self.assertRaisesRegex(QAError, "AdActivity"):
                self.close()
        self.assertEqual(self.target.inputs, [])

    def test_unverified_manifest_component_rejected(self):
        self.target.session["ad_component_verified_from"] = "guessed"
        with self.assertRaisesRegex(QAError, "manifest"):
            ad.arm(self.target, "rewarded")
        self.assertEqual(self.target.inputs, [])

    def test_stale_arm_rejected(self):
        self.prepare()
        self.alter_json(self.arm_path, created_at_utc="2000-01-01T00:00:00Z")
        with self.assertRaisesRegex(QAError, "stale"):
            ad.inspect_ad(self.target, self.arm_path)
        self.assertEqual(self.target.inputs, [])

    def test_changed_boot_serial_or_apk_rejected(self):
        self.frame()
        for attribute, value in (("serial", "emulator-5566"), ("apk_sha256", "b" * 64)):
            old = getattr(self.target, attribute)
            setattr(self.target, attribute, value)
            with self.subTest(attribute=attribute), self.assertRaisesRegex(QAError, "differs"):
                self.close()
            setattr(self.target, attribute, old)
        self.target.session["emulator_boot_id"] = "other-boot"
        with self.assertRaisesRegex(QAError, "differs"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_corrupt_profile_envelope_rejected(self):
        self.frame()
        self.target.corrupt_profile = True
        with self.assertRaisesRegex(QAError, "SHA256"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_changed_reward_run_rejected(self):
        self.frame()
        self.target.state["active"]["run_id"] = "another-run"
        with self.assertRaisesRegex(QAError, "run differs"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_changed_reward_token_rejected(self):
        self.frame()
        self.target.state["revision"] = 7
        self.target.state["reward"]["token"] = "route-1:reward:7"
        with self.assertRaisesRegex(QAError, "request differs"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_terminal_reward_rejected(self):
        self.frame()
        for state in ("dismissed", "consumed", "cancelled"):
            self.target.state["reward"]["state"] = state
            with self.subTest(state=state), self.assertRaisesRegex(QAError, "terminal"):
                self.close()
        self.assertEqual(self.target.inputs, [])

    def test_interstitial_uses_cadence_not_invented_sdk_token(self):
        frame = self.frame("interstitial")
        self.assertIsNone(frame["binding_after"]["sdk_request_token"])
        self.assertEqual(frame["binding_after"]["consumed_round"], 3)
        self.close()
        self.assertEqual(len(self.target.inputs), 1)

    def test_interstitial_without_cadence_transition_rejected(self):
        self.prepare("interstitial")
        self.target.cadence["consumed_round"] = 0
        with self.assertRaisesRegex(QAError, "did not advance"):
            ad.inspect_ad(self.target, self.arm_path)
        self.assertEqual(self.target.inputs, [])

    def test_interstitial_wrong_completed_run_rejected(self):
        self.frame("interstitial")
        self.target.cadence["completed_ids"] = {"different-run": 3}
        with self.assertRaisesRegex(QAError, "settled run"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_reward_request_cannot_be_mistaken_for_interstitial(self):
        self.frame("interstitial")
        self.target.state["reward"] = {"state": "requested"}
        with self.assertRaisesRegex(QAError, "conflicts"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_stale_frame_rejected(self):
        self.frame()
        self.alter_json(self.frame_path, captured_at_utc="2000-01-01T00:00:00Z")
        with self.assertRaisesRegex(QAError, "stale"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_modified_frame_bytes_rejected(self):
        frame = self.frame()
        (self.root / frame["path"]).write_bytes(fixture_png(53))
        with self.assertRaisesRegex(QAError, "pixel hash"):
            self.close()
        self.assertEqual(self.target.inputs, [])

    def test_unknown_close_or_outside_coordinates_rejected(self):
        self.frame()
        for changes in ({"observed_close": False}, {"x": 320}, {"y": -1}):
            with self.subTest(changes=changes), self.assertRaises(QAError):
                self.close(**changes)
        self.assertEqual(self.target.inputs, [])

    def test_unearned_state_cannot_pass_earned_stop_condition(self):
        self.frame()
        with self.assertRaisesRegex(QAError, "earned-callback"):
            ad.control_ad(self.target, "stop", self.frame_path, require_earned=True)
        self.assertEqual(self.target.inputs, [])

    def test_used_frame_cannot_send_second_input(self):
        self.frame()
        self.close()
        with self.assertRaisesRegex(QAError, "already been used"):
            self.close()
        self.assertEqual(len(self.target.inputs), 1)

    def test_timeout_consumes_frame_without_retry(self):
        self.frame()
        self.target.timeout_input = True
        with self.assertRaisesRegex(QAError, "uncertain"):
            self.close()
        self.assertEqual(json.loads(self.frame_path.read_text())["control_state"], "failed_or_uncertain_no_retry")
        with self.assertRaisesRegex(QAError, "already been used"):
            self.close()
        self.assertEqual(len(self.target.inputs), 1)


class NativeAdNumberTests(unittest.TestCase):
    """Read-only parser fixtures: no device calls, screenshots, or journal writes."""
    INVALID_NUMBERS = (None, True, False, "1", "1.0", 0.5, float("nan"),
                       float("inf"), float("-inf"), 2**53, float(2**53), 10**400)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="skylatch-ad-numbers-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.target = FakeAdTarget(self.root)

    def tearDown(self):
        self.assertEqual(self.target.inputs, [])
        self.assertEqual(list(self.root.iterdir()), [])

    def test_profile_integral_bounds_and_raw_bytes_preserved(self):
        for value in (0, 0.0, 48, 48.0, 2_000_000_000, 2_000_000_000.0):
            with self.subTest(value=value):
                self.target.state.update(schema=1.0, revision=value)
                before = self.target.text("exec-out", "run-as", PACKAGE, "cat", PROFILE)
                profile, digest = ad.read_profile(self.target)
                self.assertIs(type(profile["schema"]), int)
                self.assertIs(type(profile["revision"]), int)
                self.assertEqual(profile["revision"], value)
                self.assertEqual(digest, ad.sha(before.encode()))
                self.assertEqual(self.target.text("exec-out", "run-as", PACKAGE, "cat", PROFILE), before)

    def test_profile_schema_rejects_nonintegral_or_wrong_numbers(self):
        for value in (*self.INVALID_NUMBERS, -1, 0, 2, 1.5):
            with self.subTest(value=value):
                self.target.state["schema"] = value
                with self.assertRaisesRegex(QAError, "schema/revision"):
                    ad.read_profile(self.target)

    def test_profile_revision_rejects_nonintegral_or_out_of_range(self):
        for value in (*self.INVALID_NUMBERS, -1, -1.0, 2_000_000_001, 2_000_000_001.0):
            with self.subTest(value=value):
                self.target.state["revision"] = value
                with self.assertRaisesRegex(QAError, "schema/revision"):
                    ad.read_profile(self.target)

    def test_platform_schema_rejects_nonintegral_or_wrong_numbers(self):
        for value in (*self.INVALID_NUMBERS, -1, 0, 2, 1.5):
            with self.subTest(value=value):
                self.target.pending_schema = value
                with self.assertRaisesRegex(QAError, "cadence journal"):
                    ad.read_cadence(self.target)

    def test_cadence_integral_bounds_and_raw_bytes_preserved(self):
        for count in (0, 0.0, 3, 3.0, 1_000_000_000_000, 1_000_000_000_000.0):
            with self.subTest(count=count):
                self.target.pending_schema = 1.0
                self.target.cadence = {"round_count": count, "consumed_round": float(int(count) // 3 * 3),
                                       "completed_ids": {"run-3": float(count)} if count else {}}
                before = self.target.text("exec-out", "run-as", PACKAGE, "cat", ad.PENDING)
                cadence, digest = ad.read_cadence(self.target)
                self.assertIs(type(cadence["round_count"]), int)
                self.assertIs(type(cadence["consumed_round"]), int)
                for ordinal in cadence["completed_ids"].values():
                    self.assertIs(type(ordinal), int)
                self.assertEqual(digest, ad.sha(before.encode()))
                self.assertEqual(self.target.text("exec-out", "run-as", PACKAGE, "cat", ad.PENDING), before)

    def test_cadence_count_rejects_nonintegral_or_out_of_range(self):
        for value in (*self.INVALID_NUMBERS, -1, -1.0, 1_000_000_000_001, 1_000_000_000_001.0):
            with self.subTest(value=value):
                self.target.cadence["round_count"] = value
                with self.assertRaisesRegex(QAError, "cadence values"):
                    ad.read_cadence(self.target)

    def test_consumed_round_requires_bounded_integral_multiple_of_three(self):
        for value in (*self.INVALID_NUMBERS, -1, -1.0, 1, 1.0, 2, 4, 6):
            with self.subTest(value=value):
                self.target.cadence["consumed_round"] = value
                with self.assertRaisesRegex(QAError, "cadence values"):
                    ad.read_cadence(self.target)

    def test_every_completed_ordinal_requires_bounded_integral_number(self):
        for value in (*self.INVALID_NUMBERS, -1, 0, 0.0, 4, 4.0):
            with self.subTest(value=value):
                self.target.cadence["completed_ids"] = {"run-3": 3.0, "earlier-run": value}
                with self.assertRaisesRegex(QAError, "cadence ordinal"):
                    ad.read_cadence(self.target)

    def test_cadence_completed_id_shape_matches_runtime_contract(self):
        for completed in (None, [], {"": 1}, {"x" * 129: 1}, {str(i): 1 for i in range(257)}):
            with self.subTest(completed=completed):
                self.target.cadence["completed_ids"] = completed
                with self.assertRaisesRegex(QAError, "cadence"):
                    ad.read_cadence(self.target)
        self.target.cadence["completed_ids"] = {str(i): 1.0 for i in range(255)} | {"x" * 128: 3.0}
        self.assertEqual(len(ad.read_cadence(self.target)[0]["completed_ids"]), 256)


if __name__ == "__main__":
    unittest.main()
