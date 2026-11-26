"""Validate store materials and exact-APK native capture provenance.

Default CI requires six distinct screen views on each native display profile.
--staging may inspect incomplete work but never reports final acceptance.
Image integrity is not gameplay acceptance; the separate native test receipt is
the authority for interactions, ad callbacks, save/restart and observed defects.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path, PurePosixPath
import re

from build_achievement_import import ValidationError, require, validate_catalog, validate_png

ROOT = Path(__file__).resolve().parents[1]
HASH = re.compile(r"[a-f0-9]{64}\Z")
PACKAGE = "com.piledrivegames.skylatchcourier"
PROFILES = {"phone", "tablet7", "tablet10"}
REQUIRED_VIEWS = {"home", "route_map", "active_gameplay", "results", "workshop", "journal"}
OPTIONAL_VIEWS = {"settings", "daily", "endless", "about", "pause"}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_store_eligible(capture: dict) -> bool:
    """Eligibility curates store views; it never exempts retained raw evidence."""
    eligible = capture.get("store_eligible", True)
    require(type(eligible) is bool, f"Capture store_eligible must be a boolean: {capture.get('path')}")
    return eligible


def read_json(path: Path) -> dict:
    require(path.is_file(), f"Missing JSON: {path.name}")
    value = json.loads(path.read_text(encoding="utf-8-sig"))
    require(isinstance(value, dict), f"JSON object required: {path.name}")
    return value


def contained(base: Path, name: str) -> Path:
    require(isinstance(name, str) and bool(name), "Empty/non-text relative path")
    relative = PurePosixPath(name)
    require(not relative.is_absolute() and ".." not in relative.parts and "\\" not in name
            and ":" not in name and relative.as_posix() == name,
            f"Noncanonical relative path: {name}")
    path = (base / name).resolve()
    require(path.is_relative_to(base.resolve()) and not (base / name).is_symlink(),
            f"Path leaves allowed root: {name}")
    return path


def verify_file_hash(path: Path, expected: str, label: str) -> None:
    require(isinstance(expected, str) and bool(HASH.fullmatch(expected)), f"Invalid SHA256: {label}")
    require(path.is_file(), f"Missing file: {label}")
    require(sha256(path.read_bytes()) == expected, f"File differs from captured bytes: {label}")


def public_strings(value: object) -> None:
    """Reject machine/user paths and obvious private tokens in public evidence."""
    if isinstance(value, dict):
        for key, entry in value.items():
            public_strings(key)
            public_strings(entry)
    elif isinstance(value, list):
        for entry in value:
            public_strings(entry)
    elif isinstance(value, str):
        require(not re.search(r"(?<![A-Za-z0-9])[A-Za-z]:[\\/]|/(?:Users|home)/|\\\\", value),
                "Public evidence contains an absolute/private machine path")
        require(not re.search(r"gh[pousr]_[A-Za-z0-9]{20}|github_pat_|BEGIN [A-Z ]*PRIVATE KEY", value),
                "Public evidence contains a credential-shaped value")


def validate_source(source: dict, label: str, root: Path = ROOT) -> str:
    require(isinstance(source, dict) and source.get("kind") == "android_apk", f"Native APK source required: {label}")
    require(source.get("package_name") == PACKAGE, f"Wrong APK package: {label}")
    apk_hash = source.get("apk_sha256", "")
    require(isinstance(apk_hash, str) and bool(HASH.fullmatch(apk_hash)), f"Missing APK hash: {label}")
    if source.get("artifact_path"):
        path = contained(root, source["artifact_path"])
        require(source["artifact_path"].startswith("build/") and path.suffix == ".apk",
                f"APK must be a build artifact: {label}")
        if path.exists():
            verify_file_hash(path, apk_hash, label)
    require(bool(source.get("build_evidence")), f"APK needs public build evidence: {label}")
    receipt = read_json(contained(root, source["build_evidence"]))
    public_strings(receipt)
    # Search structured values, never a substring in free prose or a key.
    def has_hash(value: object) -> bool:
        if isinstance(value, str):
            return value == apk_hash
        if isinstance(value, dict):
            return any(has_hash(item) for item in value.values())
        return isinstance(value, list) and any(has_hash(item) for item in value)
    require(has_hash(receipt), f"Exact APK hash absent from build evidence: {label}")
    files = source.get("files", [])
    require(isinstance(files, list), f"Invalid source file list: {label}")
    names = set()
    for item in files:
        require(isinstance(item, dict), "Invalid source file record")
        name = item.get("path")
        require(name not in names, f"Duplicate captured source: {name}")
        names.add(name)
        verify_file_hash(contained(root, name), item.get("sha256"), name)
    return apk_hash


def validate_captures(staging: bool = False, root: Path = ROOT) -> dict:
    capture_root = root / "marketing/screenshots"
    manifest_path = capture_root / "provenance.json"
    empty = {profile: sorted(REQUIRED_VIEWS) for profile in sorted(PROFILES)}
    if not manifest_path.is_file():
        require(staging, "Runtime capture provenance is missing; final store acceptance is pending")
        return {"status": "PENDING", "captures": 0, "final_apk_captures": 0,
                "store_eligible_final_apk_captures": 0, "store_ineligible_paths": [], "missing_final_views": empty,
                "claim": "No native capture evidence recorded."}
    manifest = read_json(manifest_path)
    public_strings(manifest)
    require(manifest.get("schema_version") == 2, "Unsupported screenshot provenance schema")
    require(manifest.get("game") == "Skylatch Courier", "Wrong capture game identity")
    sources, captures = manifest.get("sources"), manifest.get("captures")
    require(isinstance(sources, dict) and isinstance(captures, list), "Invalid capture sources/records")
    final_source = manifest.get("final_source_id")
    require(staging or final_source in sources, "No declared final APK source")
    validated_sources = {}
    paths, hashes = set(), set()
    final_views = {profile: set() for profile in PROFILES}
    final_count = 0
    eligible_final_count = 0
    excluded_paths = []
    for capture in captures:
        require(isinstance(capture, dict), "Capture record must be an object")
        eligible = is_store_eligible(capture)
        name = capture.get("path")
        path = contained(root, name)
        require(path.is_relative_to(capture_root.resolve()), f"Capture outside screenshot directory: {name}")
        require(name not in paths, f"Duplicate screenshot path: {name}")
        paths.add(name)
        image_hash = capture.get("sha256")
        verify_file_hash(path, image_hash, name)
        require(image_hash not in hashes, f"Duplicate screenshot bytes: {name}")
        hashes.add(image_hash)
        require(capture.get("raw_sha256") == image_hash and capture.get("pixels_modified") is False,
                f"Capture must retain the exact unmodified framebuffer bytes: {name}")
        width, height = capture.get("width"), capture.get("height")
        require(type(width) is int and type(height) is int, f"Noninteger capture dimensions: {name}")
        validate_png(path.read_bytes(), name, (width, height))
        require(320 <= min(width, height) and max(width, height) <= 3840
                and max(width, height) <= 2 * min(width, height), f"Invalid store screenshot size: {name}")
        for key in ("description", "method", "device_class", "captured_at_utc", "capture_started_at_utc"):
            require(isinstance(capture.get(key), str) and bool(capture[key].strip()), f"Missing {key}: {name}")
        start = datetime.fromisoformat(capture["capture_started_at_utc"].replace("Z", "+00:00"))
        end = datetime.fromisoformat(capture["captured_at_utc"].replace("Z", "+00:00"))
        require(start.tzinfo is not None and end.tzinfo is not None and 0 <= (end - start).total_seconds() <= 120,
                f"Invalid bounded framebuffer acquisition time: {name}")
        profile, view, source_id = capture.get("profile"), capture.get("view"), capture.get("source_id")
        require(profile in PROFILES, f"Unknown display profile: {name}")
        require(view in REQUIRED_VIEWS | OPTIONAL_VIEWS, f"Unknown view: {name}")
        require(source_id in sources, f"Unknown APK source: {name}")
        if source_id not in validated_sources:
            validated_sources[source_id] = validate_source(sources[source_id], source_id, root)
        require(capture.get("installed_apk_sha256") == validated_sources[source_id],
                f"Installed APK differs from capture source: {name}")
        require(capture.get("foreground_package") == PACKAGE, f"Game was not foreground at capture: {name}")
        kind = capture.get("capture_kind")
        require(kind in ("android_emulator", "physical_android"), f"Native runtime capture required: {name}")
        require(capture.get("physical_device") is (kind == "physical_android"), f"Physical-device claim differs: {name}")
        require(kind != "android_emulator" or "emulator" in capture["device_class"].lower(),
                f"Emulator evidence must be labelled: {name}")
        state = capture.get("state_evidence", {})
        require(isinstance(state, dict) and isinstance(state.get("screen"), str)
                and type(state.get("active_run")) is bool, f"Missing observed screen/save state: {name}")
        require(view != "active_gameplay" or state["active_run"] is True,
                f"Gameplay frame has no active run: {name}")
        require(view != "results" or state["active_run"] is False,
                f"Results frame still has an active run: {name}")
        if not eligible:
            excluded_paths.append(name)
        if source_id == final_source:
            final_count += 1
            if eligible:
                final_views[profile].add(view)
                eligible_final_count += 1
    require(staging or set(sources) == set(validated_sources), "Unreferenced capture source")
    missing = {profile: sorted(REQUIRED_VIEWS - views) for profile, views in sorted(final_views.items())}
    incomplete = any(missing.values())
    require(staging or not incomplete, "Missing final-APK native views: " + json.dumps(missing, sort_keys=True))
    return {"status": "PENDING" if incomplete else "PASS", "captures": len(captures),
            "final_apk_captures": final_count, "final_source_id": final_source,
            "store_eligible_final_apk_captures": eligible_final_count,
            "store_ineligible_paths": sorted(excluded_paths),
            "final_apk_sha256": validated_sources.get(final_source), "missing_final_views": missing,
            "source_identities": len(validated_sources), "android_profiles": sorted(p for p, v in final_views.items() if v),
            "claim": "All retained captures passed raw-image and source integrity checks. Final APK capture count includes excluded QA evidence; required store views count only store-eligible final captures. Separate native acceptance records actual interaction and ad tests."}


def validate(staging: bool = False, root: Path = ROOT) -> dict:
    listing = read_json(root / "marketing/store/listing-en-US.json")
    for key, limit in (("title", 30), ("short_description", 80), ("long_description", 4000)):
        require(isinstance(listing.get(key), str) and 0 < len(listing[key]) <= limit, f"Invalid store {key} length")
    require(listing["title"] == "Skylatch Courier" and listing.get("package_name") == PACKAGE, "Wrong store identity")
    require(listing.get("release_ready") is False, "Prototype cannot claim production readiness")
    require(listing.get("no_data_collected_claim") is False, "Local saves do not imply no SDK data collection")
    require(listing.get("locale") == "en-US", "Expected default English store copy")
    require(bool(listing.get("category")) and isinstance(listing.get("tags"), list) and bool(listing["tags"]), "Missing category/tags")
    for name, size in (("app-icon-512.png", (512, 512)), ("feature-graphic-1024x500.png", (1024, 500)), ("splash-1080x1920.png", (1080, 1920))):
        path = root / "marketing" / name
        require(path.is_file(), f"Missing artwork: {name}")
        validate_png(path.read_bytes(), name, size)
    catalog = read_json(root / "game/catalog.json")
    validate_catalog(catalog)
    art = read_json(root / "assets/brand/art-manifest.json")
    public_strings(art)
    expected_icons = {(kind, item["id"]): item for kind in ("achievements", "leaderboards") for item in catalog[kind]}
    manifest_icons = art.get("icons", [])
    require(isinstance(manifest_icons, list) and len(manifest_icons) == len(expected_icons), "Art manifest icon inventory differs from catalog")
    seen_icons = set()
    for icon in manifest_icons:
        require(isinstance(icon, dict), "Invalid art manifest icon record")
        key = (icon.get("kind"), icon.get("id"))
        require(key in expected_icons and key not in seen_icons, "Unknown/repeated art manifest icon")
        seen_icons.add(key)
        item = expected_icons[key]
        require(icon.get("name") == item["name"] and icon.get("description") == item["description"], "Stale art manifest catalog text")
        require(icon.get("dimensions") == [512, 512], "Wrong manifest icon dimensions")
        require(icon.get("path") == f"assets/{key[0]}/{key[1]}.png" and icon.get("marketing_path") == f"marketing/{key[0]}/{key[1]}.png", "Unexpected icon manifest path")
        verify_file_hash(contained(root, icon["path"]), icon.get("sha256"), icon["path"])
        verify_file_hash(contained(root, icon["marketing_path"]), icon.get("sha256"), icon["marketing_path"])
        require(contained(root, icon.get("source_svg")).is_file(), "Missing authored icon source")
    expected_exports = {"marketing/app-icon-512.png": [512, 512], "marketing/feature-graphic-1024x500.png": [1024, 500], "marketing/splash-1080x1920.png": [1080, 1920]}
    store_exports = art.get("store_exports", [])
    require(isinstance(store_exports, list) and len(store_exports) == 3, "Missing store artwork export provenance")
    seen_exports = set()
    for item in store_exports:
        require(isinstance(item, dict) and item.get("path") in expected_exports and item["path"] not in seen_exports, "Invalid/duplicate store export provenance")
        seen_exports.add(item["path"])
        require(item.get("dimensions") == expected_exports[item["path"]], "Store export dimensions differ")
        verify_file_hash(contained(root, item["path"]), item.get("sha256"), item["path"])
        verify_file_hash(contained(root, item.get("original")), item.get("original_sha256"), "Generated artwork original")
        require(isinstance(item.get("operation"), str) and bool(item["operation"].strip()), "Missing artwork transformation description")
    image_hashes = set()
    for kind in ("achievements", "leaderboards"):
        for item in catalog[kind]:
            name = f"{item['id']}.png"
            path = root / "assets" / kind / name
            data = path.read_bytes()
            validate_png(data, name)
            require(sha256(data) not in image_hashes, f"Repeated icon image bytes: {name}")
            image_hashes.add(sha256(data))
            require((root / "marketing" / kind / name).read_bytes() == data, f"Marketing/runtime icon differs: {name}")
    for name in ("privacy-data-draft.md", "store-notes.md", "story-and-dlc.md", "selling-cards.json"):
        require((root / "marketing/store" / name).is_file(), f"Missing store material: {name}")
    for name in ("LICENSE", "NOTICE", "review/index.html", "docs/ACHIEVEMENT_IMPORT.md", "docs/NATIVE_TEST_PLAN.md"):
        require((root / name).is_file(), f"Missing delivery material: {name}")
    captures = validate_captures(staging, root)
    return {"result": "INCOMPLETE - local staging only" if staging else "PASS - static store/capture integrity",
            "game": listing["title"], "staging": staging, "final_acceptance_claimed": False,
            "store_text_lengths": {key: len(listing[key]) for key in ("title", "short_description", "long_description")},
            "achievement_icons": len(catalog["achievements"]), "leaderboard_icons": len(catalog["leaderboards"]),
            "screenshots": captures, "console_upload_or_publication_performed": False}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staging", action="store_true", help="Inspect incomplete local materials; never final acceptance")
    args = parser.parse_args()
    try:
        print(json.dumps(validate(args.staging), indent=2))
        return 0
    except (ValidationError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"FAIL: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
