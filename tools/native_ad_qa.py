"""Private native test-ad diagnostics and explicitly observed dismissal controls.

An AdActivity pauses Godot; this route never claims its game observation is fresh.
No ad CTA clicks, reward injection, store screenshots, or automatic input retries.
The coordinator must first verify the exact AdActivity in the final APK/runtime.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
from pathlib import Path
import re
import uuid

from build_achievement_import import validate_png
from native_qa import (ROOT, PACKAGE, PROFILE, QAError, add_target_arguments,
                       target_from_args, atomic_json, parse_json, relative_file,
                       utc_now, write_receipt)

AD_ACTIVITY = PACKAGE + "/com.google.android.libraries.ads.mobile.sdk.common.AdActivity"
PENDING = "files/skylatch_platform_pending_v1.json"
ARM_MAX_AGE = 900
FRAME_MAX_AGE = 60
MAX_PROFILE_REVISION = 2_000_000_000
MAX_CADENCE_ROUNDS = 1_000_000_000_000
MAX_CADENCE_IDS = 256


def need(condition, message):
    if not condition:
        raise QAError(message)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def json_integer(value, low: int, high: int, message: str) -> int:
    """Match the game's bounded integral JSON numbers, without coercing strings/bools."""
    need(type(value) in (int, float), message)
    if type(value) is float:
        need(math.isfinite(value) and value.is_integer(), message)
    need(low <= value <= high, message)
    return int(value)


def age(timestamp: str, maximum: int, label: str) -> None:
    try:
        stamp = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
        need(stamp.tzinfo is not None, f"{label} timestamp lacks timezone")
        seconds = (datetime.now(timezone.utc) - stamp).total_seconds()
        need(0 <= seconds <= maximum, f"{label} is stale or future-dated")
    except (ValueError, AttributeError) as error:
        raise QAError(f"Invalid {label} timestamp") from error


def identity(target) -> dict:
    return {"package_name": PACKAGE, "serial": target.serial,
            "emulator_boot_id": target.session.get("emulator_boot_id"),
            "apk_sha256": target.apk_sha256}


def verify_component(target) -> str:
    need(target.session.get("ad_activity_component") == AD_ACTIVITY
         and target.session.get("ad_component_verified_from") in ("final_apk_manifest", "final_apk_manifest_and_runtime"),
         "Coordinator must verify AdActivity against the final APK manifest first")
    component = target.foreground_component()
    need(component == AD_ACTIVITY, "The exact verified own-package Google AdActivity is not foreground")
    return component


def read_profile(target) -> tuple[dict, str]:
    raw = target.text("exec-out", "run-as", PACKAGE, "cat", PROFILE)
    envelope = parse_json(raw, "Profile envelope")
    need(envelope.get("format") == "skylatch-profile-v1" and isinstance(envelope.get("payload"), str), "Wrong profile envelope")
    payload = envelope["payload"]
    need(sha(payload.encode("utf-8")) == envelope.get("sha256"), "Profile payload SHA256 mismatch")
    data = parse_json(payload, "Profile payload")
    # Godot JSON roundtrips may serialize integral values with a decimal point.
    # Normalize only this parsed snapshot; the exact raw envelope remains hashed.
    data["schema"] = json_integer(data.get("schema"), 1, 1, "Wrong profile schema/revision")
    data["revision"] = json_integer(data.get("revision"), 0, MAX_PROFILE_REVISION, "Wrong profile schema/revision")
    for field in ("active", "reward", "settled"):
        need(isinstance(data.get(field), dict), f"Profile lacks {field}")
    return data, sha(raw.encode("utf-8"))


def read_cadence(target) -> tuple[dict, str]:
    raw = target.text("exec-out", "run-as", PACKAGE, "cat", PENDING)
    data = parse_json(raw, "Platform journal")
    cadence = data.get("ad_cadence")
    json_integer(data.get("schema_version"), 1, 1, "Invalid platform cadence journal")
    need(isinstance(cadence, dict), "Invalid platform cadence journal")
    cadence["round_count"] = json_integer(cadence.get("round_count"), 0, MAX_CADENCE_ROUNDS, "Invalid persisted cadence values")
    cadence["consumed_round"] = json_integer(cadence.get("consumed_round"), 0, cadence["round_count"], "Invalid persisted cadence values")
    completed = cadence.get("completed_ids")
    need(cadence["consumed_round"] % 3 == 0 and isinstance(completed, dict)
         and len(completed) <= MAX_CADENCE_IDS, "Invalid persisted cadence values")
    for run_id, ordinal in completed.items():
        need(isinstance(run_id, str) and 0 < len(run_id) <= 128, "Invalid persisted cadence run ID")
        completed[run_id] = json_integer(ordinal, 1, cadence["round_count"], "Invalid persisted cadence ordinal")
    return cadence, sha(raw.encode("utf-8"))


def frame_bytes(target, folder: Path, label: str) -> dict:
    display = target.display()
    started = utc_now()
    pixels = target.call("exec-out", "screencap", "-p", timeout=45)
    finished = utc_now()
    size = validate_png(pixels, "Private ad diagnostic", expected_size=None)
    need((size["width"], size["height"]) == (display["width"], display["height"]), "Diagnostic framebuffer differs from display")
    need(target.display() == display, "Display changed during ad diagnostic")
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / (label + ".png")
    with path.open("xb") as stream:
        stream.write(pixels)
    need(sha(path.read_bytes()) == sha(pixels), "Private framebuffer readback differs")
    return {"path": path.relative_to(target.root).as_posix(), "sha256": sha(pixels),
            "raw_sha256": sha(pixels), "pixels_modified": False, "width": size["width"],
            "height": size["height"], "display": display, "capture_started_at_utc": started,
            "captured_at_utc": finished, "physical_device": False,
            "capture_kind": "android_emulator", "store_evidence": False}


def arm(target, kind: str) -> dict:
    need(kind in ("rewarded", "interstitial"), "Unknown ad kind")
    target.verify(foreground=True)
    # The class itself is not assumed to be installed: the coordinator records
    # manifest and actual runtime verification before using this explicit route.
    need(target.session.get("ad_activity_component") == AD_ACTIVITY
         and target.session.get("ad_component_verified_from") in ("final_apk_manifest", "final_apk_manifest_and_runtime"),
         "Verify the final APK manifest AdActivity before arming an ad QA request")
    observed = target.game_observation()
    profile, profile_hash = read_profile(target)
    request = {"schema_version": 1, "kind": kind, "qa_arm_id": uuid.uuid4().hex,
               "identity": identity(target), "created_at_utc": utc_now(),
               "profile_revision_before": profile["revision"], "profile_sha256_before": profile_hash,
               "game_screen_before": observed["screen"], "godot_observation_fresh_before_ad": True,
               "notice": "Private pre-ad QA arm, not an SDK request token or proof of presentation"}
    if kind == "rewarded":
        active, reward = profile["active"], profile["reward"]
        need(active.get("status") == "failed" and isinstance(active.get("run_id"), str)
             and active["run_id"] and isinstance(active.get("checkpoint"), dict)
             and bool(active["checkpoint"]) and active.get("continuation_used") is False, "Rewarded QA requires a real failed checkpoint")
        need(reward.get("state") not in ("requested", "earned", "dismissed"), "An earlier rewarded request remains pending")
        request["run_id"] = active["run_id"]
    else:
        cadence, journal_hash = read_cadence(target)
        count = cadence["round_count"]
        need(count > 0 and count % 3 == 0 and cadence["consumed_round"] != count, "No fresh natural interstitial opportunity")
        matches = [run_id for run_id, ordinal in cadence["completed_ids"].items() if type(ordinal) is int and ordinal == count]
        need(len(matches) == 1 and matches[0] in profile["settled"] and profile["settled"][matches[0]].get("outcome") != "abandoned", "Cadence does not bind one durably settled run")
        need(observed["screen"] == "results", "Interstitial QA must start at a normal settled result")
        request.update(run_id=matches[0], round_count=count, consumed_round_before=cadence["consumed_round"], platform_journal_sha256_before=journal_hash)
    folder = target.root / "build/native/ads" / request["qa_arm_id"]
    request["pre_ad_frame"] = frame_bytes(target, folder, "before-ad")
    after = target.game_observation()
    need(after["screen"] == observed["screen"], "Game changed screen while arming ad QA")
    path = folder / "arm.json"
    request["arm_path"] = path.relative_to(target.root).as_posix()
    atomic_json(path, request)
    return request


def read_arm(target, path: Path) -> dict:
    path = relative_file(target.root, str(path), "build/native/ads")
    request = parse_json(path.read_text(encoding="utf-8"), "Ad QA arm")
    need(request.get("schema_version") == 1 and request.get("kind") in ("rewarded", "interstitial"), "Invalid ad QA arm")
    need(request.get("identity") == identity(target), "Ad arm session/boot/APK differs from current verified target")
    need(request.get("arm_path") == path.relative_to(target.root).as_posix(), "Ad arm path differs")
    need(isinstance(request.get("qa_arm_id"), str) and re.fullmatch(r"[a-f0-9]{32}", request["qa_arm_id"])
         and path.name == "arm.json" and path.parent.name == request["qa_arm_id"], "Ad arm identifier/path mismatch")
    pre_frame = request.get("pre_ad_frame", {})
    need(isinstance(pre_frame, dict) and isinstance(pre_frame.get("path"), str), "Ad arm lacks raw pre-ad diagnostic")
    pre_image = relative_file(target.root, pre_frame["path"], "build/native/ads")
    need(sha(pre_image.read_bytes()) == pre_frame.get("sha256") == pre_frame.get("raw_sha256")
         and pre_frame.get("pixels_modified") is False, "Pre-ad diagnostic raw pixel hash differs")
    age(request.get("created_at_utc"), ARM_MAX_AGE, "Ad arm")
    return request


def request_binding(target, request: dict) -> dict:
    profile, profile_hash = read_profile(target)
    if request["kind"] == "rewarded":
        reward, active = profile["reward"], profile["active"]
        token = reward.get("token")
        need(isinstance(token, str) and token.startswith(request["run_id"] + ":reward:"), "Actual persisted reward request token missing/mismatched")
        suffix = token.rsplit(":", 1)[-1]
        need(suffix.isdigit() and request["profile_revision_before"] < int(suffix) <= profile["revision"], "Reward token did not follow the armed state")
        need(reward.get("run_id") == request["run_id"] == active.get("run_id") and active.get("status") == "failed", "Reward request run differs")
        need(reward.get("state") in ("requested", "earned") and type(reward.get("earned")) is bool, "Reward request is terminal or malformed")
        need((reward["state"] == "earned") is reward["earned"], "Reward callback state is contradictory")
        return {"kind": "rewarded", "run_id": request["run_id"], "persisted_reward_token": token,
                "earned": reward["earned"], "state": reward["state"], "profile_sha256": profile_hash}
    cadence, journal_hash = read_cadence(target)
    count = request["round_count"]
    need(cadence["round_count"] == count and cadence["consumed_round"] == count
         and request["consumed_round_before"] != count and cadence["completed_ids"].get(request["run_id"]) == count,
         "Interstitial cadence did not advance from the armed settled run")
    need(request["run_id"] in profile["settled"] and profile["reward"].get("state") not in ("requested", "earned", "dismissed"), "Interstitial binding conflicts with profile/request state")
    return {"kind": "interstitial", "run_id": request["run_id"], "consumed_round": count,
            "platform_journal_sha256": journal_hash, "profile_sha256": profile_hash,
            "sdk_request_token": None, "notice": "Consumed cadence is durable opportunity evidence, not a fabricated SDK token or callback"}


def binding_identity(binding: dict) -> tuple:
    return (binding["kind"], binding["run_id"], binding.get("persisted_reward_token"), binding.get("consumed_round"))


def inspect_ad(target, arm_path: Path) -> dict:
    target.verify(foreground=True)
    initial_identity = identity(target)
    component = verify_component(target)
    request = read_arm(target, arm_path)
    before = request_binding(target, request)
    folder = target.root / "build/native/ads" / request["qa_arm_id"]
    label = "ad-" + uuid.uuid4().hex
    frame = frame_bytes(target, folder, label)
    target.verify(foreground=True)
    need(identity(target) == initial_identity, "APK/session identity changed during ad diagnostic")
    need(verify_component(target) == component, "Foreground AdActivity changed during diagnostic")
    after = request_binding(target, request)
    need(binding_identity(before) == binding_identity(after), "Ad request changed during diagnostic")
    frame.update(schema_version=1, identity=identity(target), arm_path=request["arm_path"],
                 qa_arm_id=request["qa_arm_id"], foreground_component=component,
                 binding_before=before, binding_after=after,
                 godot_observation_read=False, game_telemetry_freshness_claimed=False,
                 control_state="unused", accepted_as_gameplay=False)
    path = folder / (label + ".json")
    frame["frame_path"] = path.relative_to(target.root).as_posix()
    atomic_json(path, frame)
    return frame


def control_ad(target, action: str, frame_path: Path, x=None, y=None,
               observed_close: bool = False, require_earned: bool | None = None) -> dict:
    need(action in ("close", "stop"), "Only observed close or own-package stop is permitted")
    target.verify(foreground=True)
    verify_component(target)
    path = relative_file(target.root, str(frame_path), "build/native/ads")
    frame = parse_json(path.read_text(encoding="utf-8"), "Ad diagnostic frame")
    need(frame.get("schema_version") == 1 and frame.get("store_evidence") is False
         and frame.get("godot_observation_read") is False and frame.get("game_telemetry_freshness_claimed") is False,
         "Expected a private AdActivity diagnostic, not game/store evidence")
    need(frame.get("identity") == identity(target) and frame.get("foreground_component") == AD_ACTIVITY,
         "Diagnostic frame target/component differs")
    need(frame.get("frame_path") == path.relative_to(target.root).as_posix() and frame.get("control_state") == "unused", "Diagnostic frame has already been used for control")
    age(frame.get("captured_at_utc"), FRAME_MAX_AGE, "Ad diagnostic frame")
    image = relative_file(target.root, frame.get("path", ""), "build/native/ads")
    pixels = image.read_bytes()
    need(sha(pixels) == frame.get("sha256") == frame.get("raw_sha256") and frame.get("pixels_modified") is False, "Ad diagnostic raw pixel hash differs")
    validate_png(pixels, "Inspected ad frame", (frame.get("width"), frame.get("height")))
    request = read_arm(target, Path(frame["arm_path"]))
    binding = request_binding(target, request)
    need(binding_identity(binding) == binding_identity(frame["binding_after"]), "Current ad request differs from inspected frame")
    if require_earned is not None:
        need(binding["kind"] == "rewarded" and binding["earned"] is require_earned, "Persisted earned-callback state differs from requested test condition")
    display = target.display()
    need(display == frame["display"], "Display changed since the observed ad frame")
    if action == "close":
        need(observed_close is True, "Close coordinates must come from visually inspecting the fresh frame; never an ad CTA")
        need(type(x) is int and type(y) is int and 0 <= x < display["width"] and 0 <= y < display["height"], "Observed close coordinate lies outside the frame")
    # Recheck immediately before dispatch; earlier journal/profile reads do not
    # permit coordinates from an expired diagnostic or another resumed activity.
    age(frame.get("captured_at_utc"), FRAME_MAX_AGE, "Ad diagnostic frame")
    verify_component(target)
    # One control per inspected frame. Consume it durably before dispatch so a
    # timeout cannot silently be retried; root must inspect actual state again.
    frame.update(control_state="dispatch_pending_or_uncertain", control_action=action,
                 control_started_at_utc=utc_now(), binding_at_control=binding)
    atomic_json(path, frame)
    try:
        if action == "close":
            target.call("shell", "input", "tap", str(x), str(y))
        else:
            target.call("shell", "am", "force-stop", PACKAGE)
        frame["control_state"] = "command_completed_outcome_unverified"
    except Exception as error:
        frame.update(control_state="failed_or_uncertain_no_retry", control_error=str(error))
        atomic_json(path, frame)
        raise
    frame["control_completed_at_utc"] = utc_now()
    atomic_json(path, frame)
    return {"action": action, "frame_path": frame["frame_path"], "binding_before_control": binding,
            "dispatched": True, "dismissal_verified": False, "reward_granted_by_helper": False,
            "claim": "Command completion only; inspect actual dismissal/restart/profile outcome separately"}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_target_arguments(parser)
    sub = parser.add_subparsers(dest="action", required=True)
    arm_parser = sub.add_parser("arm")
    arm_parser.add_argument("--kind", choices=("rewarded", "interstitial"), required=True)
    inspect_parser = sub.add_parser("inspect")
    inspect_parser.add_argument("--arm", required=True, type=Path)
    for action in ("close", "stop"):
        child = sub.add_parser(action)
        child.add_argument("--frame", required=True, type=Path)
        conditions = child.add_mutually_exclusive_group()
        conditions.add_argument("--require-earned", action="store_true")
        conditions.add_argument("--require-unearned", action="store_true")
        if action == "close":
            child.add_argument("x", type=int)
            child.add_argument("y", type=int)
            child.add_argument("--observed-close-control", action="store_true")
    args = parser.parse_args()
    target = target_from_args(args)
    started = utc_now()
    try:
        if args.action == "arm":
            result = arm(target, args.kind)
        elif args.action == "inspect":
            result = inspect_ad(target, args.arm)
        else:
            condition = True if args.require_earned else False if args.require_unearned else None
            result = control_ad(target, args.action, args.frame, getattr(args, "x", None),
                                getattr(args, "y", None), getattr(args, "observed_close_control", False), condition)
        write_receipt(target, "ad-" + args.action, started, "completed", result=result)
        print(json.dumps(result, indent=2))
        return 0
    except Exception as error:
        write_receipt(target, "ad-" + args.action, started, "failed_or_uncertain", error=str(error))
        print(json.dumps({"ok": False, "error": str(error)}))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
