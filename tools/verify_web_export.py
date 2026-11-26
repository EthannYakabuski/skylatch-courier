"""Check actual Web export bytes and Godot 4.5.1 PCK v3 entries, not browser play.

Format reference: Godot 4.5.1 core/io/file_access_pack.cpp (official source).
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct

RUNTIME_JSON_PATHS = ("game/catalog.json", "platform/config.json", "assets/audio/manifest.json")


def runtime_json_contract(source_root: Path, read_entry, names) -> dict:
    """Require exact runtime JSON bytes and actually packed manifest audio targets."""
    names = set(names)
    hashes = {}
    for path in RUNTIME_JSON_PATHS:
        if path not in names:
            raise ValueError("Missing runtime JSON: " + path)
        packed = read_entry(path)
        if packed != (source_root / path).read_bytes():
            raise ValueError("Packed runtime JSON differs from source bytes: " + path)
        json.loads(packed)
        hashes[path] = hashlib.sha256(packed).hexdigest()
    manifest = json.loads(read_entry("assets/audio/manifest.json"))
    audio_paths = []
    for section in ("music", "sfx"):
        if not isinstance(manifest.get(section), dict) or not manifest[section]:
            raise ValueError("Missing audio manifest section: " + section)
        for value in manifest[section].values():
            if not isinstance(value, str) or not value.startswith("res://assets/audio/") or ".." in Path(value).parts:
                raise ValueError("Invalid runtime audio path")
            path = value.removeprefix("res://")
            if path in names:
                audio_paths.append(path)
                continue
            metadata = next((path + extension for extension in (".import", ".remap") if path + extension in names), None)
            if metadata is None:
                raise ValueError("Missing packed audio resource: " + path)
            targets = re.findall(r'^path(?:\.[A-Za-z0-9_]+)?="res://([^"\r\n]+)"\r?$', read_entry(metadata).decode("utf-8"), re.M)
            if not targets or any(target not in names for target in targets):
                raise ValueError("Missing packed audio import target: " + path)
            audio_paths.append(path)
    return {"runtime_json_sha256": hashes, "packed_audio_resource_count": len(audio_paths), "audio_playback_or_listening_tested": False}


def unwanted_runtime_entry(path: str) -> bool:
    """Reject sources and private wrappers even through imported-resource names."""
    return (
        path.startswith(("build/", "tests/", "platform/tests/", "marketing/", "docs/", ".git/"))
        or ".private." in path
        or "app-icon-original.png" in path
        or path in {"assets/brand/art-manifest.json", "assets/brand/imagegen-provenance.json", "assets/brand/validation.json"}
        or path.endswith((".b64", ".apk", ".aab", ".keystore", ".jks", ".pfx", ".p12"))
    )


def check(folder: Path) -> dict:
    html = (folder / "index.html").read_text(encoding="utf-8")
    if not re.search(r"const GODOT_THREADS_ENABLED\s*=\s*false\s*;", html):
        raise ValueError("Export is not marked single-threaded")
    wasm = (folder / "index.wasm").read_bytes()
    if wasm[:8] != b"\0asm\x01\0\0\0":
        raise ValueError("Invalid WebAssembly header")
    blob = (folder / "index.pck").read_bytes()
    if blob[:4] != b"GDPC" or struct.unpack_from("<4I", blob, 4) != (3, 4, 5, 1):
        raise ValueError("Expected standalone PCK v3 from Godot 4.5.1")
    flags, file_base, directory = struct.unpack_from("<IQQ", blob, 20)
    if flags != 2 or not 112 <= file_base <= directory < len(blob) - 4:
        raise ValueError("Unexpected encrypted/sparse pack or invalid offsets")
    count = struct.unpack_from("<I", blob, directory)[0]
    position = directory + 4
    files = {}
    payloads = {}
    for _ in range(count):
        length = struct.unpack_from("<I", blob, position)[0]
        position += 4
        if not 0 < length <= 16384 or position + length + 36 > len(blob):
            raise ValueError("Invalid PCK directory entry")
        path = blob[position:position + length].rstrip(b"\0").decode("utf-8").removeprefix("res://")
        position += length
        offset, size = struct.unpack_from("<QQ", blob, position)
        position += 16
        expected = blob[position:position + 16]
        position += 16
        entry_flags = struct.unpack_from("<I", blob, position)[0]
        position += 4
        if path in files or ".." in Path(path).parts or entry_flags or file_base + offset + size > directory:
            raise ValueError(f"Invalid or duplicate pack path: {path}")
        data = blob[file_base + offset:file_base + offset + size]
        if hashlib.md5(data).digest() != expected:
            raise ValueError(f"PCK content checksum mismatch: {path}")
        files[path] = size
        if path in RUNTIME_JSON_PATHS or path.endswith((".import", ".remap")):
            payloads[path] = data
    required = [
        "project.binary", *RUNTIME_JSON_PATHS,
        "platform/services.gdc", "LICENSE", "NOTICE",
    ]
    source_root = Path(__file__).resolve().parents[1]
    project = (source_root / "project.godot").read_text(encoding="utf-8")
    scene_match = re.search(r'^run/main_scene="res://([^"\r\n]+)"$', project, re.MULTILINE)
    if not scene_match:
        raise ValueError("Source project must name its main scene with an explicit res:// path")
    main_scene = scene_match.group(1)
    if main_scene not in files and main_scene + ".remap" not in files:
        raise ValueError(f"Missing actual configured main scene: {main_scene}")
    if not any(path.startswith("game/") and path.endswith(".gdc") for path in files):
        raise ValueError("No compiled game scripts found")
    for path in required:
        if path not in files:
            raise ValueError(f"Missing runtime pack entry: {path}")
    unwanted = [path for path in files if unwanted_runtime_entry(path)]
    if unwanted:
        raise ValueError("Non-runtime/private payload in game pack: " + ", ".join(unwanted))
    runtime_data = runtime_json_contract(source_root, payloads.__getitem__, files)
    return {
        "result": "PASS - static exported-byte validation only", "godot": "4.5.1", "pck_version": 3,
        "pck_entries": count, "all_entry_checksums_verified": True, "web_threads": False,
        "required_entries": required, "configured_main_scene": main_scene,
        "unwanted_entries": unwanted, "browser_load_or_gameplay_tested": False,
        **runtime_data,
        "files": {path.name: {"bytes": path.stat().st_size, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()} for path in sorted(folder.iterdir()) if path.is_file()},
        "format_reference": "https://github.com/godotengine/godot/blob/4.5.1-stable/core/io/file_access_pack.cpp",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    result = check(args.folder)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
