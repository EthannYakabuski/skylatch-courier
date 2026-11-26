"""Capture raw task-owned Android framebuffer evidence; no input or image editing.

Uses native_qa's verified SDK/session boundary. Ordinary input is recorded by the
separate QA helper. This tool does not turn a screenshot into gameplay acceptance.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import uuid

from build_achievement_import import require, validate_png
from validate_store import PACKAGE, PROFILES, REQUIRED_VIEWS, OPTIONAL_VIEWS, public_strings, validate_source

ROOT = Path(__file__).resolve().parents[1]


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def validate_observed_state(observation: dict, expected_view: str) -> dict:
    require(isinstance(observation, dict), "Missing live Android state observation")
    require(observation.get("schema") == 1 and observation.get("platform") == "Android", "Not an Android UI observation")
    require(observation.get("capture_view") == expected_view, "Observed UI view differs from requested capture")
    require(isinstance(observation.get("screen"), str) and bool(observation["screen"]), "Missing UI screen")
    require(observation.get("focused") is True and observation.get("fullscreen_ad") is False, "Capture requires focused gameplay UI without a fullscreen ad")
    require(type(observation.get("active_run")) is bool, "Missing active-run observation")
    require(expected_view != "active_gameplay" or observation["active_run"] and observation.get("paused") is False, "Gameplay capture requires an active unpaused run")
    require(expected_view != "results" or not observation["active_run"], "Results capture cannot contain an active run")
    run = observation.get("run", {})
    require(isinstance(run, dict), "Malformed observed run")
    return {"screen": observation["screen"], "active_run": observation["active_run"],
            "capture_view": expected_view, "run_id": run.get("id"), "run_status": run.get("status"),
            "focused": True, "fullscreen_ad": False, "paused": observation.get("paused")}


def verify_display(display: dict, profile: str, size: dict) -> None:
    require(isinstance(display, dict), "Missing Android display observation")
    require(size["width"] == display.get("width") and size["height"] == display.get("height"), "Framebuffer/display dimensions differ")
    diagonal = display.get("logical_diagonal_inches")
    require(type(diagonal) in (int, float) and 0 < diagonal < 30, "Missing logical display diagonal")
    intervals = {"phone": (0, 6.5), "tablet7": (6.0, 8.25), "tablet10": (8.75, 11.5)}
    low, high = intervals[profile]
    require(low <= diagonal <= high, f"Logical display does not match {profile} capture label")
    require(type(display.get("density_dpi")) is int and display["density_dpi"] > 0, "Missing Android logical density")


@contextmanager
def exclusive_manifest_lock(path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        os.write(fd, b"Skylatch capture manifest write in progress\n")
        os.close(fd)
        fd = -1
        yield
    finally:
        if fd >= 0:
            os.close(fd)
        path.unlink(missing_ok=True)


def atomic_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    try:
        temporary.write_bytes(data)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def record_capture(target, *, label: str, profile: str, view: str, description: str,
                   apk_path: Path, final: bool = False, diagnostic: bool = False,
                   root: Path = ROOT, build_evidence: str = "docs/android-package-evidence.json") -> dict:
    from native_qa import atomic_json, utc_now
    require(bool(re.fullmatch(r"[a-z0-9][a-z0-9-]*", label)), "Use a lowercase hyphenated capture label")
    require(profile in PROFILES and view in REQUIRED_VIEWS | OPTIONAL_VIEWS, "Unknown capture profile/view")
    require(isinstance(description, str) and bool(description.strip()), "Accurate capture description required")
    public_strings(description)
    require(not (final and diagnostic), "A rendering diagnostic cannot declare final store evidence")
    root = root.resolve()
    apk_path = apk_path.resolve()
    require(apk_path.is_file() and apk_path.is_relative_to(root / "build/android"), "Capture APK must be this project's Android artifact")
    folder = root / ("build/native/observations" if diagnostic else f"marketing/screenshots/android-{profile}")
    image_path = folder / (label + ".png")
    sidecar = image_path.with_suffix(".json")
    require(not image_path.exists() and not sidecar.exists(), "Capture label already exists; retain previous observations")
    apk_hash = target.verify(foreground=True)
    require(apk_hash == digest(apk_path.read_bytes()), "Verified installed APK does not match the supplied artifact")
    source_id = "android-" + apk_hash[:16]
    source = {"kind": "android_apk", "apk_sha256": apk_hash, "package_name": PACKAGE,
              "build_evidence": build_evidence, "artifact_path": apk_path.relative_to(root).as_posix()}
    if not diagnostic:
        validate_source(source, source_id, root)
    display_before = target.display()
    before = validate_observed_state(target.observation(view), view) if not diagnostic else None
    started = utc_now()
    pixels = target.call("exec-out", "screencap", "-p", timeout=45)
    finished = utc_now()
    size = validate_png(pixels, "Android framebuffer", expected_size=None)
    verify_display(display_before, profile, size)
    foreground = target.foreground_package()
    require(foreground == PACKAGE, "Game lost foreground during framebuffer acquisition")
    require(target.verify(foreground=True) == apk_hash, "Installed APK identity changed during capture")
    require(target.display() == display_before, "Display changed during framebuffer acquisition")
    after = validate_observed_state(target.observation(view), view) if not diagnostic else None
    require(before == after, "UI/run state changed during capture; take a fresh observation")
    image_hash = digest(pixels)
    observation = {
        "path": image_path.relative_to(root).as_posix(), "sha256": image_hash, "raw_sha256": image_hash,
        "width": size["width"], "height": size["height"], "profile": profile, "view": view,
        "description": description, "method": "ADB exec-out screencap -p; unmodified full Android framebuffer; input acceptance recorded separately",
        "device_class": "Android emulator; logical display profile, not physical hardware",
        "physical_device": False, "capture_kind": "android_emulator", "source_id": source_id,
        "capture_started_at_utc": started, "captured_at_utc": finished,
        "installed_apk_sha256": apk_hash, "foreground_package": foreground, "pixels_modified": False,
        "display": display_before, "state_evidence": before,
        "diagnostic_only": diagnostic,
    }
    public_strings(observation)
    if diagnostic:
        atomic_bytes(image_path, pixels)
        atomic_json(sidecar, observation)
        return observation
    manifest_path = root / "marketing/screenshots/provenance.json"
    with exclusive_manifest_lock(manifest_path.with_suffix(".lock")):
        manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.exists() else {
            "game": "Skylatch Courier", "schema_version": 2, "sources": {}, "captures": []}
        require(manifest.get("schema_version") == 2 and manifest.get("game") == "Skylatch Courier", "Unexpected existing capture manifest")
        require(isinstance(manifest.get("captures"), list) and isinstance(manifest.get("sources"), dict), "Malformed existing capture manifest")
        require(all(item.get("path") != observation["path"] and item.get("sha256") != image_hash for item in manifest["captures"]), "Duplicate screenshot pixels or path")
        existing = manifest["sources"].get(source_id)
        require(existing is None or existing.get("apk_sha256") == apk_hash, "Source identifier collision")
        manifest["sources"].setdefault(source_id, source)
        if final:
            manifest["final_source_id"] = source_id
        manifest["captures"].append(observation)
        public_strings(manifest)
        # Persist pixels first. A failed manifest write can leave an explicitly
        # unreferenced observation, but can never certify a missing/edited PNG.
        atomic_bytes(image_path, pixels)
        require(digest(image_path.read_bytes()) == image_hash, "Raw capture readback mismatch")
        atomic_json(sidecar, observation)
        atomic_json(manifest_path, manifest)
    return observation


def main() -> int:
    from native_qa import add_target_arguments, target_from_args, relative_file, write_receipt, utc_now
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("label")
    parser.add_argument("--profile", choices=sorted(PROFILES), required=True)
    parser.add_argument("--view", choices=sorted(REQUIRED_VIEWS | OPTIONAL_VIEWS), required=True)
    parser.add_argument("--description", required=True)
    parser.add_argument("--final", action="store_true", help="Declare this APK the final capture source; completeness remains independently checked")
    parser.add_argument("--diagnostic", action="store_true", help="Keep rendering observation outside public screenshot evidence")
    parser.add_argument("--build-evidence", default="docs/android-package-evidence.json")
    add_target_arguments(parser)
    args = parser.parse_args()
    target = target_from_args(args)
    started = utc_now()
    try:
        result = record_capture(target, label=args.label, profile=args.profile, view=args.view,
            description=args.description, apk_path=relative_file(ROOT, args.apk, "build/android"),
            final=args.final, diagnostic=args.diagnostic, build_evidence=args.build_evidence)
        write_receipt(target, "capture", started, "completed", result=result)
        print(json.dumps(result, indent=2))
        return 0
    except Exception as error:
        write_receipt(target, "capture", started, "failed", error=str(error))
        raise


if __name__ == "__main__":
    raise SystemExit(main())
