#!/usr/bin/env python3
"""Bounded ordinary Android QA, scoped to a verified task-owned emulator.
No save writes, gameplay automation, reward injection, time acceleration,
emulator configuration, production credentials, or acceptance fabrication.
Private dispatch journals are written before each Android command.
"""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.piledrivegames.skylatchcourier"
APK_REL = "build/android/skylatch-courier-test.apk"
PROFILE = "files/skylatch-v1/profile.json"
OBSERVATION = "files/skylatch-v1/runtime-observation.json"
VIEWS = {"home", "route_map", "active_gameplay", "results", "workshop", "journal", "settings", "daily", "endless", "about", "pause"}

class QAError(RuntimeError):
    pass

def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")

def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()

def atomic_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp-" + os.urandom(8).hex())
    try:
        with temporary.open("x", encoding="utf-8", newline="\n") as stream:
            json.dump(data, stream, indent=2, ensure_ascii=False, allow_nan=False)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)

def relative_file(root: Path, value: str, prefix: str | None = None) -> Path:
    path = (root / value).resolve()
    try:
        relative = path.relative_to(root.resolve())
    except ValueError as exc:
        raise QAError("Path must remain within the project") from exc
    if prefix and relative.parts[:len(Path(prefix).parts)] != Path(prefix).parts:
        raise QAError(f"Path must remain in {prefix}")
    return path

def parse_json(text: str, label: str) -> dict:
    try:
        data = json.loads(text)
    except (ValueError, TypeError) as exc:
        raise QAError(f"{label} is not valid JSON") from exc
    if not isinstance(data, dict):
        raise QAError(f"{label} must be an object")
    return data

class AndroidTarget:
    def __init__(self, root: Path, adb: str, serial: str, session: Path, apk: Path, runner=subprocess.run):
        self.root = root.resolve()
        self.adb, self.serial, self.session_path, self.apk = adb, serial, session, apk
        self.runner = runner
        self.commands: list[dict] = []
        self.apk_sha256 = ""
        self.session: dict = {}
        self._last_observation_result = None
        name = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ") + "-" + os.urandom(4).hex() + ".json"
        self.journal_path = self.root / "build/native/commands" / name

    def _journal(self):
        atomic_json(self.journal_path, {"schema_version": 1, "task": "skylatch-courier", "serial": self.serial, "package_name": PACKAGE, "commands": self.commands, "notice": "Private command attempts; not runtime acceptance"})

    def call(self, *args: str, timeout: int = 20) -> bytes:
        command = [self.adb, "-s", self.serial, *args]
        record = {"args": list(args), "started_at_utc": utc_now(), "dispatch_attempted": True, "completed": False, "outcome": "pending_or_uncertain"}
        self.commands.append(record)
        self._journal()
        try:
            result = self.runner(command, capture_output=True, timeout=timeout, check=False)
        except (subprocess.TimeoutExpired, OSError) as exc:
            record.update(error=str(exc), outcome="uncertain", ended_at_utc=utc_now())
            self._journal()
            raise QAError(f"ADB command did not complete; do not automatically retry: {exc}") from exc
        record.update(completed=True, returncode=result.returncode, ended_at_utc=utc_now())
        if args == ("exec-out", "run-as", PACKAGE, "cat", OBSERVATION):
            # Only this ephemeral debug file is eligible for a bounded reread.
            # Retain both streams even when adb exits zero; stderr is never ignored.
            self._last_observation_result = {"command_index": len(self.commands) - 1,
                "args": list(args), "returncode": result.returncode,
                "stdout": result.stdout, "stderr": result.stderr}
        if result.returncode:
            detail = result.stderr.decode("utf-8", "replace")[:1500]
            record.update(outcome="failed", stderr=detail)
            self._journal()
            raise QAError(f"ADB returned {result.returncode}: {detail}")
        record["outcome"] = "succeeded"
        self._journal()
        return result.stdout

    def text(self, *args: str, timeout: int = 20) -> str:
        return self.call(*args, timeout=timeout).decode("utf-8", "strict").strip()

    def verify(self, foreground: bool = True) -> str:
        if not re.fullmatch(r"emulator-[0-9]+", self.serial):
            raise QAError("Only an explicitly named Android emulator serial is permitted")
        self.session = parse_json(self.session_path.read_text(encoding="utf-8-sig"), "Session receipt")
        expected = {"schema_version": 1, "task": "skylatch-courier", "serial": self.serial, "package_name": PACKAGE, "task_owned": True, "read_only": True, "owner": "nov25-single-run"}
        for key, value in expected.items():
            if type(self.session.get(key)) is not type(value) or self.session.get(key) != value:
                raise QAError(f"Session receipt has invalid {key}")
        for key in ("avd_name", "emulator_boot_id", "created_at_utc"):
            if not isinstance(self.session.get(key), str) or not self.session[key].strip():
                raise QAError(f"Session receipt is missing {key}")
        try:
            created = datetime.fromisoformat(self.session["created_at_utc"].replace("Z", "+00:00"))
            if created.tzinfo is None or created > datetime.now(timezone.utc):
                raise ValueError("invalid session time")
        except ValueError as exc:
            raise QAError("Session creation time must be a past timezone-aware timestamp") from exc
        if self.text("get-state") != "device":
            raise QAError("The target emulator is not online")
        if self.text("shell", "getprop", "ro.kernel.qemu") != "1":
            raise QAError("The target does not identify as an Android emulator")
        avd_lines = self.text("emu", "avd", "name").splitlines()
        if not avd_lines or avd_lines[0].strip() != self.session["avd_name"]:
            raise QAError("The emulator AVD differs from the coordinator's session receipt")
        if self.text("shell", "cat", "/proc/sys/kernel/random/boot_id") != self.session["emulator_boot_id"]:
            raise QAError("The emulator boot ID differs; coordinator must verify the new session")
        self.apk_sha256 = sha256_file(self.apk)
        paths = [line.removeprefix("package:") for line in self.text("shell", "pm", "path", PACKAGE).splitlines() if line.startswith("package:")]
        if len(paths) != 1 or not paths[0].startswith("/data/app/") or not paths[0].endswith(".apk"):
            raise QAError("Expected exactly one installed base APK for this package")
        values = self.text("shell", "sha256sum", paths[0]).split()
        if not values or values[0].lower() != self.apk_sha256:
            raise QAError("Installed APK bytes do not match the local APK; no native action dispatched")
        if foreground:
            self.foreground_package()
        return self.apk_sha256

    @staticmethod
    def canonical_component(component: str) -> str:
        if not re.fullmatch(re.escape(PACKAGE) + r"/[A-Za-z0-9_.$]+", component):
            raise QAError("The foreground component does not belong to the target package")
        package, activity = component.split("/", 1)
        return package + "/" + (package + activity if activity.startswith(".") else activity)

    def foreground_component(self) -> str:
        state = self.text("shell", "dumpsys", "activity", "activities")
        names = re.findall(r"^\s*(?:topResumedActivity|mResumedActivity|ResumedActivity):[^\n]*?\s([A-Za-z0-9_.]+/[^\s}]+)", state, re.MULTILINE)
        if not names:
            raise QAError("The target game is not the sole resumed foreground package")
        components = {self.canonical_component(name) for name in names}
        if len(components) != 1:
            raise QAError("The target game is not the sole resumed foreground component")
        return components.pop()

    def foreground_package(self) -> str:
        self.foreground_component()
        return PACKAGE

    def launcher_component(self) -> str:
        output = self.text("shell", "cmd", "package", "resolve-activity", "--brief", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", PACKAGE).splitlines()
        if not output:
            raise QAError("Could not resolve the verified game's launcher activity")
        return self.canonical_component(output[-1])

    def game_observation(self, expected_view: str | None = None) -> dict:
        if self.foreground_component() != self.launcher_component():
            raise QAError("Ordinary game input requires the verified launcher foreground component")
        observed = self.observation(expected_view)
        if observed.get("focused") is not True or observed.get("fullscreen_ad") is not False:
            raise QAError("Ordinary game input requires a fresh focused non-ad UI observation")
        return observed

    def _observation_diagnostic(self, result: dict, reason: str, eligible: bool, attempt: int) -> None:
        folder = self.root / "build/native/observation-read-diagnostics" / self.journal_path.stem / ("command-%04d" % result["command_index"])
        folder.mkdir(parents=True, exist_ok=False)
        record = {"schema_version": 1, "scope": "PRIVATE ephemeral telemetry read; not gameplay acceptance",
                  "command_journal": self.journal_path.relative_to(self.root).as_posix(),
                  "command_index": result["command_index"], "args": result["args"],
                  "returncode": result["returncode"], "reason": reason, "attempt": attempt,
                  "eligible_for_single_reread": eligible, "recorded_at_utc": utc_now()}
        for name in ("stdout", "stderr"):
            data = result[name]
            entry = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            # Preserve exact eligible bytes. Oversized invalid output is terminal,
            # with length/hash retained instead of unbounded private artifacts.
            if len(data) <= 65536:
                path = folder / (name + ".private.bin")
                with path.open("xb") as stream:
                    stream.write(data)
                    stream.flush()
                    os.fsync(stream.fileno())
                entry["raw_path"] = path.relative_to(self.root).as_posix()
                entry["raw_complete"] = True
            else:
                entry["raw_complete"] = False
                entry["raw_omitted_reason"] = "over 65536-byte diagnostic bound; no retry"
            record[name] = entry
        # If any evidence write fails, propagate the error before any reread.
        atomic_json(folder / "receipt.private.json", record)
        self.commands[result["command_index"]]["observation_diagnostic"] = (folder / "receipt.private.json").relative_to(self.root).as_posix()
        self._journal()

    def _observation_document(self) -> dict:
        verified_session = dict(self.session)
        verified_apk = self.apk_sha256
        session_hash = sha256_file(self.session_path) if verified_session and verified_apk else None
        for attempt in range(2):
            self._last_observation_result = None
            raw = self.call("exec-out", "run-as", PACKAGE, "cat", OBSERVATION, timeout=20 if attempt == 0 else 2)
            result = self._last_observation_result
            if (not isinstance(result, dict) or result.get("returncode") != 0
                    or result.get("stdout") != raw or result.get("args") != ["exec-out", "run-as", PACKAGE, "cat", OBSERVATION]):
                raise QAError("Runtime observation lacks a completed exact-command receipt; no retry")
            if result["stderr"]:
                self._observation_diagnostic(result, "nonempty stderr; no retry", False, attempt)
                raise QAError("Runtime observation command returned stderr; stop without retry")
            try:
                decoded = raw.decode("utf-8", "strict")
            except UnicodeDecodeError as exc:
                self._observation_diagnostic(result, "invalid UTF-8; no retry", False, attempt)
                raise QAError("Runtime observation is not strict UTF-8; no retry") from exc
            try:
                data = json.loads(decoded)
            except json.JSONDecodeError as exc:
                empty = not raw.strip(b" \t\r\n\v\f")
                eligible = attempt == 0 and empty and len(raw) <= 65536 and session_hash is not None
                self._observation_diagnostic(result, "empty/ASCII-whitespace" if empty else "nonempty malformed JSON; no retry", eligible, attempt)
                if not eligible:
                    raise QAError("Runtime observation is not valid JSON; no further read") from exc
                # A successful command with empty telemetry can coincide with the
                # debug writer's truncate/write. Recheck identity and foreground,
                # never an action/profile/claim, before ONE identical file reread.
                if sha256_file(self.session_path) != session_hash or self.session != verified_session:
                    raise QAError("Session changed before telemetry reread")
                if self.verify(foreground=False) != verified_apk or self.session != verified_session or sha256_file(self.session_path) != session_hash:
                    raise QAError("APK/session identity changed before telemetry reread")
                if self.foreground_component() != self.launcher_component():
                    raise QAError("Foreground changed before telemetry reread")
                continue
            if not isinstance(data, dict):
                raise QAError("Runtime observation must be an object")
            if attempt and self.foreground_component() != self.launcher_component():
                raise QAError("Foreground changed during telemetry reread")
            return data
        raise QAError("Runtime observation reread exhausted")

    def observation(self, expected_view: str | None = None) -> dict:
        data = self._observation_document()
        if data.get("platform") != "Android":
            raise QAError("Observation platform is not Android")
        device_now = float(self.text("shell", "date", "+%s"))
        stamp = data.get("utc_unix")
        if isinstance(stamp, bool) or not isinstance(stamp, (int, float)) or not -1 <= device_now - stamp <= 5:
            raise QAError("Runtime observation is missing or stale (maximum age 5 seconds)")
        if expected_view and data.get("capture_view") != expected_view:
            raise QAError(f"Expected live view {expected_view}, observed {data.get('capture_view')!r}")
        if not isinstance(data.get("active_run"), bool) or not isinstance(data.get("screen"), str):
            raise QAError("Runtime observation lacks screen/active_run evidence")
        if expected_view == "active_gameplay" and (not data["active_run"] or data.get("paused") or data.get("fullscreen_ad") or not data.get("focused")):
            raise QAError("Gameplay capture requires an active, focused, unpaused run without a fullscreen ad")
        if expected_view == "results" and data["active_run"]:
            raise QAError("Results capture cannot describe an active run")
        return data

    def display(self) -> dict:
        size = self.text("shell", "wm", "size")
        density = self.text("shell", "wm", "density")
        sizes = re.findall(r"(?:Physical|Override) size:\s*(\d+)x(\d+)", size)
        densities = re.findall(r"(?:Physical|Override) density:\s*(\d+)", density)
        if not sizes or not densities:
            raise QAError("Unable to read emulator logical display size and density")
        width, height = map(int, sizes[-1])
        dpi = int(densities[-1])
        if min(width, height, dpi) <= 0:
            raise QAError("Invalid Android display dimensions or density")
        return {"width": width, "height": height, "density_dpi": dpi, "logical_diagonal_inches": round((width ** 2 + height ** 2) ** .5 / dpi, 3), "measurement": "Android logical display; not a physical device measurement"}

    def action(self, kind: str, args: argparse.Namespace) -> dict:
        self.verify(foreground=kind not in {"launch", "restart", "profile"})
        if kind == "inspect":
            return {"observation": self.observation(), "display": self.display(), "apk_sha256": self.apk_sha256}
        if kind == "profile":
            return {"profile": parse_json(self.text("exec-out", "run-as", PACKAGE, "cat", PROFILE), "Profile")}
        if kind in {"tap", "swipe", "back", "background", "stop"}:
            self.game_observation(getattr(args, "expect_view", None))
        if kind in {"tap", "swipe"}:
            display = self.display()
            points = [(args.x, args.y)] if kind == "tap" else [(args.x, args.y), (args.x2, args.y2)]
            if any(not (0 <= x < display["width"] and 0 <= y < display["height"]) for x, y in points):
                raise QAError("Input coordinate lies outside the observed emulator display")
            if kind == "tap":
                self.call("shell", "input", "tap", str(args.x), str(args.y))
            else:
                if not 40 <= args.duration_ms <= 3000:
                    raise QAError("Swipe duration must be between 40 and 3000 milliseconds")
                self.call("shell", "input", "swipe", str(args.x), str(args.y), str(args.x2), str(args.y2), str(args.duration_ms))
        elif kind == "back":
            self.call("shell", "input", "keyevent", "KEYCODE_BACK")
        elif kind == "background":
            self.call("shell", "input", "keyevent", "KEYCODE_HOME")
        elif kind == "stop":
            self.call("shell", "am", "force-stop", PACKAGE)
        elif kind in {"launch", "restart"}:
            component = self.launcher_component()
            if kind == "restart":
                self.call("shell", "am", "force-stop", PACKAGE)
            self.call("shell", "am", "start", "-W", "-n", component, timeout=30)
        else:
            raise QAError(f"Unsupported action: {kind}")
        return {"action": kind, "dispatched": True, "apk_sha256": self.apk_sha256, "acceptance": "Command completion only; inspect actual runtime outcome separately"}

def add_target_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--adb", default="adb", help="Supported Android SDK adb executable")
    parser.add_argument("--serial", required=True)
    parser.add_argument("--session", default="build/native/emulator-session.json")
    parser.add_argument("--apk", default=APK_REL)

def target_from_args(args: argparse.Namespace) -> AndroidTarget:
    return AndroidTarget(ROOT, args.adb, args.serial, relative_file(ROOT, args.session, "build/native"), relative_file(ROOT, args.apk, "build/android"))

def write_receipt(target: AndroidTarget, action: str, started: str, outcome: str, result: dict | None = None, error: str | None = None) -> Path:
    receipt = {"schema_version": 1, "task": "skylatch-courier", "action": action, "started_at_utc": started, "ended_at_utc": utc_now(), "outcome": outcome, "serial": target.serial, "package_name": PACKAGE, "commands": target.commands, "result": result, "error": error, "notice": "Private QA command record; never a substitute for observed runtime acceptance"}
    path = target.root / "build/native/steps" / (datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ") + "-" + os.urandom(4).hex() + ".json")
    atomic_json(path, receipt)
    return path

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_target_arguments(parser)
    sub = parser.add_subparsers(dest="action", required=True)
    for name in ("inspect", "profile", "back", "background", "stop", "launch", "restart"):
        sub.add_parser(name)
    for name in ("tap", "swipe"):
        action = sub.add_parser(name)
        action.add_argument("x", type=int)
        action.add_argument("y", type=int)
        action.add_argument("--expect-view", choices=sorted(VIEWS))
        if name == "swipe":
            action.add_argument("x2", type=int)
            action.add_argument("y2", type=int)
            action.add_argument("--duration-ms", type=int, default=250)
    args = parser.parse_args()
    started = utc_now()
    target = target_from_args(args)
    try:
        result = target.action(args.action, args)
    except Exception as exc:
        receipt = write_receipt(target, args.action, started, "failed_or_uncertain", error=str(exc))
        print(json.dumps({"ok": False, "error": str(exc), "private_receipt": str(receipt)}), file=sys.stderr)
        return 1
    receipt = write_receipt(target, args.action, started, "completed", result=result)
    print(json.dumps({"ok": True, "result": result, "private_receipt": str(receipt)}, indent=2))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
