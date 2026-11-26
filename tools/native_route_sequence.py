#!/usr/bin/env python3
"""Finite, explicitly declared campaign touches on the coordinator-owned emulator.

No solver, route selection, menu/ad input, retries, save writes, or clock changes.
This separate E2E method invokes the unchanged native_qa.py action for every
gesture, preserving its full installed APK verification each time. It adds
fixed-route checks and stops at observed checkpoints. This is scripted native
touch evidence, never manual play or model proof.
Root must hold the exclusive SDK/install lease and review the plan before use.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import sys
import time

from native_qa import (AndroidTarget, PACKAGE, QAError, add_target_arguments,
                       atomic_json, relative_file, sha256_file, target_from_args,
                       utc_now)

MAX_ACTIONS = 16
MAX_SECONDS = 150
MAX_POLLS = 20


class SequenceTarget(AndroidTarget):
    """Only adds stricter observations to inherited, unchanged action/verify/call."""
    before_gesture = None
    before_input_budget = None
    pinned_launcher = None
    pinned_display = None

    def launcher_component(self):
        value = super().launcher_component()
        if self.pinned_launcher is not None and value != self.pinned_launcher:
            raise QAError("Resolved launcher changed during sequence")
        return value

    def display(self):
        value = super().display()
        if self.pinned_display is not None and any(value[k] != v for k, v in self.pinned_display.items()):
            raise QAError("Display differs from the explicitly observed plan")
        if self.before_input_budget is not None:
            self.before_input_budget()
        return value

    def game_observation(self, expected_view=None):
        value = super().game_observation(expected_view)
        if self.before_gesture is not None:
            self.before_gesture(value)
        return value


def exact_keys(value, keys, label):
    if not isinstance(value, dict) or set(value) != set(keys):
        raise QAError(label + " has missing or unsupported fields")


def integer(value, low, high, label):
    if type(value) is not int or not low <= value <= high:
        raise QAError(label + " must be an integer in the permitted range")
    return value


def finite(value, label):
    if type(value) not in (int, float) or not math.isfinite(value):
        raise QAError(label + " must be a finite number")
    return float(value)


def check_observed_route_index(value, expected):
    # Godot JSON restore can encode an integral route index as 0.0. Accept that
    # representation only; do not coerce strings/bools or round a different index.
    if (type(value) not in (int, float) or not 0 <= value <= 59
            or not math.isfinite(value) or value != int(value) or value != expected):
        raise QAError("Runtime run or route changed: invalid or mismatched route index")


def read_plan(path: Path) -> dict:
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise QAError("Duplicate plan key: " + key)
            result[key] = value
        return result
    try:
        plan = json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=unique,
                          parse_constant=lambda value: (_ for _ in ()).throw(QAError("Non-finite plan number")))
    except (ValueError, UnicodeError) as exc:
        raise QAError("Invalid sequence JSON") from exc
    return validate_plan(plan)


def validate_plan(plan: dict) -> dict:
    exact_keys(plan, {"schema_version", "label", "apk_sha256", "run_id", "route_id", "route_index",
                      "mode", "display", "viewport", "content_rect", "initial_delivered", "max_elapsed_seconds",
                      "checkpoint_timeout_seconds", "gestures"}, "Plan")
    integer(plan["schema_version"], 1, 1, "schema_version")
    if not isinstance(plan["label"], str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,79}", plan["label"]):
        raise QAError("Use a unique lowercase sequence label")
    if not isinstance(plan["apk_sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", plan["apk_sha256"]):
        raise QAError("Expected explicit lowercase APK SHA-256")
    for key in ("run_id", "route_id"):
        if not isinstance(plan[key], str) or not 1 <= len(plan[key]) <= 160 or any(ord(c) < 32 for c in plan[key]):
            raise QAError("Invalid " + key)
    integer(plan["route_index"], 0, 59, "route_index")
    if plan["mode"] != "campaign":
        raise QAError("Only campaign routes are supported")
    exact_keys(plan["display"], {"width", "height", "density_dpi"}, "Display")
    for key in plan["display"]:
        integer(plan["display"][key], 1, 8192, "display " + key)
    if not isinstance(plan["viewport"], list) or len(plan["viewport"]) != 2:
        raise QAError("Explicit observed viewport is required")
    for value in plan["viewport"]:
        integer(value, 1, 8192, "viewport")
    if not isinstance(plan["content_rect"], list) or len(plan["content_rect"]) != 4:
        raise QAError("Explicit observed physical game-content rectangle is required")
    cx, cy, cw, ch = plan["content_rect"]
    for value in (cx, cy):
        integer(value, 0, 8192, "content rectangle origin")
    for value in (cw, ch):
        integer(value, 1, 8192, "content rectangle size")
    if cx + cw > plan["display"]["width"] or cy + ch > plan["display"]["height"]:
        raise QAError("Content rectangle exceeds physical display")
    vw, vh = plan["viewport"]
    if abs(cw / ch - vw / vh) > 1.0 / min(vw, vh):
        raise QAError("Content rectangle/viewport aspect mismatch")
    previous = integer(plan["initial_delivered"], 0, 15, "initial_delivered")
    integer(plan["max_elapsed_seconds"], 1, MAX_SECONDS, "max_elapsed_seconds")
    integer(plan["checkpoint_timeout_seconds"], 1, 12, "checkpoint_timeout_seconds")
    gestures = plan["gestures"]
    if not isinstance(gestures, list) or not 1 <= len(gestures) <= MAX_ACTIONS:
        raise QAError("Sequence must declare 1-16 gestures")
    for gesture in gestures:
        exact_keys(gesture, {"x", "y", "hold_ms", "expect_delivered"}, "Gesture")
        integer(gesture["x"], 0, plan["display"]["width"] - 1, "x")
        integer(gesture["y"], 0, plan["display"]["height"] - 1, "y")
        integer(gesture["hold_ms"], 40, 3000, "hold_ms")
        integer(gesture["expect_delivered"], previous + 1, previous + 1, "expect_delivered")
        previous += 1
    return plan


def run_sequence(target: AndroidTarget, plan: dict, *, clock=time.monotonic, sleep=time.sleep) -> tuple[dict, Path]:
    """Run one reviewed plan. Tests inject only a fake AndroidTarget runner/clock."""
    validate_plan(plan)
    if not isinstance(target, SequenceTarget):
        raise QAError("Sequence requires its strict additive SequenceTarget adapter")
    expected_parent = (target.root / "build/android/history" / plan["apk_sha256"]).resolve()
    if target.apk.resolve().parent != expected_parent:
        raise QAError("Sequence APK must use its immutable build/android/history/<sha256>/ location")
    folder = target.root / "build/native/sequences"
    folder.mkdir(parents=True, exist_ok=True)
    output = folder / (plan["label"] + ".json")
    # Atomic exclusive creation makes a label single-use even after interruption.
    try:
        with output.open("x", encoding="utf-8") as stream:
            stream.write('{"outcome":"reserved_pending_or_uncertain"}\n')
            stream.flush()
            import os
            os.fsync(stream.fileno())
    except FileExistsError as exc:
        raise QAError("Sequence label already used; inspect its receipt, never retry blindly") from exc
    record = {"schema_version": 1, "evidence_class": "scripted_native_touch_sequence",
              "physical_device": False, "package_name": PACKAGE, "serial": target.serial,
              "plan": plan, "started_at_utc": utc_now(), "steps": [], "outcome": "pending",
              "artifact_verification_scope": "Unchanged AndroidTarget.action verifies installed/local APK SHA-256 before EVERY gesture, plus whole-sequence before/after verification",
              "notice": "Actual SDK touches with read-only telemetry; not manual play, model simulation, full acceptance, or ad verification"}
    start = clock()
    verified = False
    initial_session = None
    session_hash = None
    installed_path = None
    launcher = None
    last_stamp = None
    last_frame = None
    last_time = None

    def save():
        record["command_journal"] = target.journal_path.relative_to(target.root).as_posix()
        atomic_json(output, record)

    def budget():
        if clock() - start >= plan["max_elapsed_seconds"]:
            raise QAError("Sequence elapsed-time limit reached; no further input")

    def fixed_identity():
        budget()
        if sha256_file(target.session_path) != session_hash:
            raise QAError("Coordinator session receipt changed")
        if target.text("shell", "cat", "/proc/sys/kernel/random/boot_id") != initial_session["emulator_boot_id"]:
            raise QAError("Emulator boot changed during sequence")

    def validate_observed(observed):
        nonlocal last_stamp, last_frame, last_time
        budget()
        run = observed.get("run")
        if not isinstance(run, dict):
            raise QAError("Runtime run evidence is missing")
        expected = {"id": plan["run_id"], "route_id": plan["route_id"], "mode": "campaign"}
        if any(type(run.get(k)) is not type(v) or run.get(k) != v for k, v in expected.items()):
            raise QAError("Runtime run or route changed")
        check_observed_route_index(run.get("route_index"), plan["route_index"])
        integer(run.get("delivered"), 0, 32, "observed deliveries")
        stamp = finite(observed.get("monotonic_msec"), "runtime monotonic timestamp")
        frame = integer(observed.get("frame"), 0, 2**63 - 1, "runtime frame")
        run_time = finite(run.get("time"), "run time")
        if last_stamp is not None and (stamp < last_stamp or frame < last_frame or run_time < last_time):
            raise QAError("Runtime clock/frame regressed")
        last_stamp, last_frame, last_time = stamp, frame, run_time
        if type(run.get("grounded")) is not bool:
            raise QAError("Runtime grounded state is invalid")
        return observed

    def observe():
        fixed_identity()
        return validate_observed(target.game_observation())

    def active(observed, delivered):
        run = observed["run"]
        if (observed.get("screen") != "play" or observed.get("capture_view") != "active_gameplay"
                or observed.get("active_run") is not True or observed.get("paused") is not False
                or run.get("status") != "playing" or run.get("grounded") is not True
                or observed.get("held") is not False or observed.get("pointer_id") != -1
                or run["delivered"] != delivered):
            raise QAError("Expected active unpaused grounded delivery checkpoint")

    def safe_point(observed, gesture):
        viewport = observed.get("viewport")
        if not isinstance(viewport, list) or len(viewport) != 2:
            raise QAError("Viewport is missing")
        vw, vh = (finite(v, "viewport") for v in viewport)
        w, h = plan["display"]["width"], plan["display"]["height"]
        if [vw, vh] != plan["viewport"]:
            raise QAError("Viewport differs from the explicitly observed plan")
        cx, cy, cw, ch = plan["content_rect"]
        if not (0.2 * w <= gesture["x"] <= 0.8 * w and 0.35 * h <= gesture["y"] <= 0.65 * h):
            raise QAError("Touch is outside the conservative physical center")
        x, y = (gesture["x"] - cx) * vw / cw, (gesture["y"] - cy) * vh / ch
        # Central conservative interior excludes the top HUD and bottom controls.
        if not (0.2 * vw <= x <= 0.8 * vw and max(220, 0.35 * vh) <= y <= min(vh - 190, 0.65 * vh)):
            raise QAError("Touch is outside the conservative central playfield")
        buttons = observed.get("buttons")
        if not isinstance(buttons, list):
            raise QAError("Visible button bounds are missing")
        for button in buttons:
            rect = button.get("rect") if isinstance(button, dict) else None
            if not isinstance(rect, list) or len(rect) != 4:
                raise QAError("Malformed visible button bounds")
            bx, by, bw, bh = (finite(v, "button bounds") for v in rect)
            if bw <= 0 or bh <= 0:
                raise QAError("Invalid visible button size")
            if bx - 12 <= x <= bx + bw + 12 and by - 12 <= y <= by + bh + 12:
                raise QAError("Touch intersects a visible UI button")

    save()
    try:
        digest = target.verify()
        if digest != plan["apk_sha256"]:
            raise QAError("Verified APK differs from the explicitly declared plan")
        verified = True
        initial_session = dict(target.session)
        session_hash = sha256_file(target.session_path)
        installed_path = target.text("shell", "pm", "path", PACKAGE)
        launcher = target.launcher_component()
        target.pinned_launcher = launcher
        target.pinned_display = plan["display"]
        target.display()
        record["before"] = {"apk_sha256": digest, "session": initial_session, "launcher": launcher,
                            "installed_path": installed_path, "verified_at_utc": utc_now()}
        save()
        before = observe()
        active(before, plan["initial_delivered"])
        # A run can be consumed only once, even using a different plan/label.
        claim = hashlib.sha256((PACKAGE + "\n" + digest + "\n" + plan["run_id"]).encode()).hexdigest()
        claim_path = folder / "consumed-runs" / (claim + ".json")
        claim_path.parent.mkdir(parents=True, exist_ok=True)
        try:
            with claim_path.open("x", encoding="utf-8") as stream:
                json.dump({"sequence": output.name, "run_id": plan["run_id"], "consumed_before_input": True}, stream)
                stream.flush()
                import os
                os.fsync(stream.fileno())
        except FileExistsError as exc:
            raise QAError("This run already has a consumed sequence; do not retry") from exc
        previous = plan["initial_delivered"]
        for index, gesture in enumerate(plan["gestures"]):
            active(before, previous)
            safe_point(before, gesture)
            budget()
            step = {"index": index, "gesture": gesture, "before": before,
                    "dispatch_started_at_utc": utc_now(), "outcome": "pending_or_uncertain", "observations": []}
            record["steps"].append(step)
            save()
            def before_dispatch(observed):
                nonlocal before
                if (target.apk_sha256 != plan["apk_sha256"] or target.session != initial_session
                        or sha256_file(target.session_path) != session_hash):
                    raise QAError("Identity changed in the pre-input verification")
                before = validate_observed(observed)
                active(before, previous)
                safe_point(before, gesture)
                step["before"] = before
                step["per_gesture_verified_apk_sha256"] = target.apk_sha256
                save()
            target.before_gesture = before_dispatch
            def gesture_budget():
                budget()
                if clock() - start + gesture["hold_ms"] / 1000 >= plan["max_elapsed_seconds"]:
                    raise QAError("Insufficient elapsed-time budget for the declared hold")
            target.before_input_budget = gesture_budget
            try:
                # Inherited action retains full APK/session/freshness/coordinate
                # checks and its journal before this one ordinary hold/release.
                target.action("swipe", argparse.Namespace(x=gesture["x"], y=gesture["y"],
                              x2=gesture["x"], y2=gesture["y"], duration_ms=gesture["hold_ms"],
                              expect_view="active_gameplay"))
            finally:
                target.before_gesture = None
                target.before_input_budget = None
            step["dispatch_completed_at_utc"] = utc_now()
            release_second = finite(float(target.text("shell", "date", "+%s")), "Android release timestamp")
            checkpoint_start = clock()
            for _ in range(MAX_POLLS):
                after = observe()
                step["observations"].append(after)
                save()
                if clock() - checkpoint_start >= plan["checkpoint_timeout_seconds"]:
                    raise QAError("Declared delivery checkpoint timed out; no retry")
                run = after["run"]
                if not previous <= run["delivered"] <= gesture["expect_delivered"]:
                    raise QAError("Delivery count skipped or regressed")
                if run["status"] == "failed":
                    raise QAError("Actual native route failed; no further input")
                newer = (after["monotonic_msec"] > before["monotonic_msec"] and after["frame"] > before["frame"]
                         and after["utc_unix"] >= release_second + 1)
                if run["status"] == "won":
                    if not newer:
                        if clock() - checkpoint_start >= plan["checkpoint_timeout_seconds"]:
                            raise QAError("Fresh terminal observation timed out")
                        sleep(0.15)
                        continue
                    if run["delivered"] != gesture["expect_delivered"]:
                        raise QAError("Unexpected terminal delivery count")
                    if (after.get("screen") != "results" or after.get("capture_view") != "results"
                            or after.get("active_run") is not False or after.get("held") is not False
                            or after.get("paused") is not True
                            or after.get("pointer_id") != -1):
                        raise QAError("Terminal win did not reach released settled results")
                    record["outcome"] = "observed_terminal_win"
                    record["unused_gestures"] = len(plan["gestures"]) - index - 1
                    record["terminal_observation"] = after
                    step["outcome"] = "terminal_win_no_further_input"
                    break
                if (after.get("active_run") is not True or after.get("paused") is not False
                        or after.get("screen") != "play" or after.get("capture_view") != "active_gameplay"
                        or run.get("status") != "playing"):
                    raise QAError("Route no longer active and unpaused")
                if newer and (after.get("held") is not False or after.get("pointer_id") != -1):
                    raise QAError("A pointer remains held after completed release")
                if newer and run.get("grounded") is True:
                    if run["delivered"] != gesture["expect_delivered"]:
                        raise QAError("Landed without the declared delivery; no adaptive retry")
                    step["outcome"] = "observed_delivery_checkpoint"
                    previous = run["delivered"]
                    before = after
                    break
                if clock() - checkpoint_start >= plan["checkpoint_timeout_seconds"]:
                    raise QAError("Declared delivery checkpoint timed out; no retry")
                sleep(0.15)
            else:
                raise QAError("Read-only checkpoint observation limit reached")
            save()
            if record["outcome"] == "observed_terminal_win":
                break
        if record["outcome"] != "observed_terminal_win":
            raise QAError("Declared sequence exhausted before observed native success")
    except Exception as exc:
        record.update(outcome="aborted_or_uncertain", error=str(exc))
    finally:
        target.before_gesture = None
        target.before_input_budget = None
        # Read-only identity check is attempted once after every verified batch,
        # including input timeout/failure. It is never an input or verify retry.
        if verified:
            try:
                after_digest = target.verify(foreground=False)
                if after_digest != plan["apk_sha256"] or sha256_file(target.session_path) != session_hash:
                    raise QAError("Final APK/session identity differs from batch start")
                if target.text("shell", "pm", "path", PACKAGE) != installed_path:
                    raise QAError("Final installed package path changed")
                record["after"] = {"apk_sha256": after_digest, "verified_at_utc": utc_now(), "identity_matches_before": True}
            except Exception as exc:
                record["final_identity_error"] = str(exc)
                record["outcome"] = "aborted_or_uncertain"
        record["ended_at_utc"] = utc_now()
        record["elapsed_seconds"] = round(clock() - start, 3)
        record["acceptance"] = "Inspect actual observations, final identity, resulting save and raw images; no automatic overall acceptance"
        save()
        target.pinned_launcher = None
        target.pinned_display = None
    return record, output


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_target_arguments(parser)
    parser.add_argument("--plan", required=True, help="Reviewed explicit JSON under build/native; no generated solver policy")
    parser.add_argument("--exclusive-sdk-lease", action="store_true", help="Coordinator confirms no concurrent SDK input/install")
    args = parser.parse_args()
    if not args.exclusive_sdk_lease:
        parser.error("Root's exclusive SDK/install lease is required")
    try:
        plain = target_from_args(args)
        target = SequenceTarget(plain.root, plain.adb, plain.serial, plain.session_path, plain.apk)
        plan = read_plan(relative_file(target.root, args.plan, "build/native"))
        record, path = run_sequence(target, plan)
    except Exception as exc:
        print(json.dumps({"ok": False, "error": str(exc), "retry": "Do not retry without inspecting actual state"}), file=sys.stderr)
        return 1
    okay = record["outcome"] == "observed_terminal_win" and record.get("after", {}).get("identity_matches_before") is True
    print(json.dumps({"ok": okay, "outcome": record["outcome"], "error": record.get("error"),
                      "final_identity_error": record.get("final_identity_error"), "steps": len(record["steps"]),
                      "unused_gestures": record.get("unused_gestures"), "private_receipt": str(path),
                      "evidence_class": record["evidence_class"]}, indent=2))
    return 0 if okay else 1


if __name__ == "__main__":
    raise SystemExit(main())
