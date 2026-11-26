"""Keep canonical project bytes around verified Godot commands.

Only the observed omission of the explicit default boot_splash/fullsize=true
is reversible here. Any other mutation is retained and fails verification.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_LINE = b"boot_splash/fullsize=true\n"
KNOWN_HOST_DIAGNOSTIC = "ERROR: Failed to read the root certificate store."
FAILURE = re.compile(
    r"SCRIPT ERROR|Parse Error|Assertion failed|^ERROR:|"
    r"ObjectDB instances leaked|resources still in use at exit|Pages in use exist at exit",
    re.IGNORECASE,
)


def diagnostics(stdout: str, stderr: str) -> list[str]:
    return [line for line in (stdout + "\n" + stderr).splitlines()
            if line.strip() != KNOWN_HOST_DIAGNOSTIC and FAILURE.search(line.strip())]


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def exclusive_bytes(path: Path, data: bytes) -> None:
    with path.open("xb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


class ProjectBytesGuard:
    def __init__(self, root: Path, output: Path, expected_sha: str | None = None,
                 *, git_runner=subprocess.run):
        self.root = root.resolve()
        self.project = self.root / "project.godot"
        self.output = output.resolve()
        if not self.output.is_relative_to(self.root / "build") or self.output == self.root / "build":
            raise ValueError("Preservation evidence must stay below this project's build directory")
        if self.project.is_symlink() or not self.project.is_file() or self.output.exists():
            raise ValueError("Regular project source and a new evidence directory are required")
        self.before = self.project.read_bytes()
        self.mode = stat.S_IMODE(self.project.stat().st_mode)
        # This is a byte-specific allowance, not a general INI normalizer.
        if b"\r" in self.before or self.before.count(DEFAULT_LINE) != 1:
            raise ValueError("Expected exactly one proven LF fullsize=true default line")
        section = None
        fullsize = []
        for line in self.before.decode("utf-8").splitlines():
            if line.startswith("[") and line.endswith("]"):
                section = line
            if re.match(r"\s*boot_splash/fullsize\s*=", line):
                fullsize.append((section, line))
        if fullsize != [("[application]", "boot_splash/fullsize=true")]:
            raise ValueError("The known default must occur once in the application section")
        if expected_sha is not None:
            if not re.fullmatch(r"[0-9a-f]{40}", expected_sha):
                raise ValueError("A full exact source commit is required")
            def git(*args: str) -> bytes:
                result = git_runner(["git", *args], cwd=self.root, capture_output=True, check=False)
                if result.returncode or result.stderr:
                    raise ValueError("Read-only Git source verification failed")
                return result.stdout
            if git("rev-parse", "HEAD").decode("ascii").strip() != expected_sha:
                raise ValueError("Source commit differs from --expected-sha")
            if git("status", "--porcelain", "--untracked-files=all").strip():
                raise ValueError("Engine preservation requires an initially clean source checkout")
            if git("show", expected_sha + ":project.godot") != self.before:
                raise ValueError("Working project bytes differ from the exact committed blob")
        self.normalized = self.before.replace(DEFAULT_LINE, b"", 1)
        self.output.mkdir(parents=True, exist_ok=False)
        exclusive_bytes(self.output / "project-before.bin", self.before)
        self.receipt = {
            "schema_version": 1, "source_commit": expected_sha,
            "file": "project.godot", "before_sha256": digest(self.before),
            "allowed_after_sha256": digest(self.normalized),
            "started_utc": datetime.now(timezone.utc).isoformat(),
            "status": "PREPARED_CHILD_NOT_COMPLETED", "source_restored": False,
            "allowance": "Only the single LF boot_splash/fullsize=true default line may be omitted",
        }
        self.save()

    def save(self) -> None:
        (self.output / "receipt.json").write_text(json.dumps(self.receipt, indent=2) + "\n", encoding="utf-8")

    def finish(self, successful: bool, outcome: str, returncode: int | None = None) -> None:
        self.receipt.update(child_outcome=outcome, child_returncode=returncode,
                            finished_utc=datetime.now(timezone.utc).isoformat(),
                            status="CHILD_RESULT_OBSERVED_SOURCE_PENDING")
        self.save()
        if self.project.is_symlink() or not self.project.is_file():
            self.receipt["status"] = "REJECTED_NONREGULAR_SOURCE_UNTOUCHED"
            self.save()
            raise ValueError("Project source is no longer a regular file")
        after = self.project.read_bytes()
        exclusive_bytes(self.output / "project-after.bin", after)
        self.receipt.update(after_sha256=digest(after), child_outcome=outcome,
                            child_returncode=returncode, finished_utc=datetime.now(timezone.utc).isoformat())
        if not successful:
            self.receipt["status"] = "CHILD_FAILED_SOURCE_UNTOUCHED"
            self.save()
            return
        if after == self.before:
            self.receipt["status"] = "UNCHANGED"
            self.save()
            return
        if after != self.normalized:
            self.receipt["status"] = "REJECTED_UNKNOWN_CHANGE_SOURCE_UNTOUCHED"
            self.save()
            raise ValueError("Godot changed project.godot beyond the one proven default omission")
        # Preserve evidence before replacement. Never overwrite a later edit.
        self.receipt["status"] = "KNOWN_OMISSION_OBSERVED_NOT_YET_RESTORED"
        self.save()
        staged = self.output / "project-restore.bin"
        exclusive_bytes(staged, self.before)
        os.chmod(staged, self.mode)
        if self.project.is_symlink() or self.project.read_bytes() != after:
            self.receipt["status"] = "CONCURRENT_SOURCE_CHANGE_UNTOUCHED"
            self.save()
            raise ValueError("Project source changed after the post-engine observation")
        os.replace(staged, self.project)
        restored = self.project.read_bytes()
        if restored != self.before:
            self.receipt["status"] = "RESTORATION_VERIFICATION_FAILED"
            self.save()
            raise ValueError("Canonical project-byte restoration did not verify")
        self.receipt.update(status="RESTORED_KNOWN_DEFAULT_OMISSION", source_restored=True,
                            restored_sha256=digest(restored))
        self.save()


def run_engine(command: list[str], *, root: Path, output: Path, timeout: int,
               expected_sha: str | None = None, env: dict[str, str] | None = None,
               runner=subprocess.run, git_runner=subprocess.run) -> subprocess.CompletedProcess:
    """Run one Godot process; retain its failure/timeout and never restore on it."""
    if not command or command.count("--log-file") != 1 or "--headless" not in command:
        raise ValueError("One explicit headless Godot command and engine log are required")
    if type(timeout) is not int or not 1 <= timeout <= 1200:
        raise ValueError("A bounded engine timeout is required")
    if command.count("--path") != 1 or command.index("--path") + 1 >= len(command):
        raise ValueError("One explicit Godot project path is required")
    if (root / command[command.index("--path") + 1]).resolve() != root.resolve():
        raise ValueError("Godot project path differs from the guarded source")
    log_index = command.index("--log-file") + 1
    if log_index >= len(command):
        raise ValueError("Missing engine log destination")
    log = Path(command[log_index]).resolve()
    if not log.is_relative_to(root.resolve() / "build"):
        raise ValueError("Engine log must stay inside the project's build directory")
    if log.exists() or log.is_symlink():
        raise ValueError("A new engine log is required; existing diagnostics cannot prove this child ran")
    guard = ProjectBytesGuard(root, output, expected_sha, git_runner=git_runner)
    try:
        result = runner(command, cwd=root, env=env, capture_output=True,
                        text=True, encoding="utf-8", errors="replace", timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as error:
        for name in ("stdout", "stderr"):
            raw = getattr(error, name, None)
            if raw is not None:
                raw = raw.encode("utf-8") if isinstance(raw, str) else raw
                try:
                    exclusive_bytes(guard.output / ("child." + name + ".partial.bin"), raw)
                    guard.receipt[name + "_partial"] = {"bytes": len(raw), "sha256": digest(raw)}
                except Exception as evidence_error:
                    error.add_note("Partial child output evidence also failed: " + str(evidence_error))
        try:
            guard.finish(False, type(error).__name__)
        except Exception as evidence_error:
            error.add_note("Project evidence also failed: " + str(evidence_error))
        raise
    evidence_errors = []
    for name, data in (("stdout", result.stdout), ("stderr", result.stderr)):
        try:
            (guard.output / ("child." + name + ".log")).write_text(data, encoding="utf-8")
        except OSError as error:
            evidence_errors.append(str(error))
    if result.returncode:
        try:
            guard.finish(False, "NONZERO_EXIT", result.returncode)
        except Exception as error:
            # Keep the original exit code; evidence failure never becomes a pass.
            evidence_errors.append(str(error))
        if evidence_errors:
            result.preservation_error = " | ".join(evidence_errors)
        return result
    try:
        if evidence_errors:
            guard.finish(False, "EVIDENCE_WRITE_FAILED", result.returncode)
            raise OSError("Child output evidence failed: " + " | ".join(evidence_errors))
        engine_output = log.read_text(encoding="utf-8", errors="replace") if log.is_file() else ""
        problems = diagnostics(result.stdout + "\n" + engine_output, result.stderr)
        if not engine_output.strip() or problems:
            guard.finish(False, "STRICT_ENGINE_DIAGNOSTICS_FAILED", result.returncode)
            raise ValueError("Godot log is missing/empty or strict diagnostics failed: " + " | ".join(problems))
        guard.finish(True, "ZERO_EXIT_STRICT_DIAGNOSTICS_PASS", result.returncode)
    except (OSError, ValueError) as error:
        error.engine_result = result
        raise
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path)
    parser.add_argument("--expected-sha", required=True)
    parser.add_argument("--receipt-dir", required=True, type=Path)
    parser.add_argument("--timeout", required=True, type=int)
    parser.add_argument("engine_args", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if not args.godot.is_file() or not 1 <= args.timeout <= 1200:
        parser.error("An installed Godot executable and bounded timeout are required")
    engine_args = args.engine_args[1:] if args.engine_args[:1] == ["--"] else args.engine_args
    try:
        result = run_engine([str(args.godot.resolve()), *engine_args], root=ROOT,
                            output=ROOT / args.receipt_dir, timeout=args.timeout, expected_sha=args.expected_sha)
    except subprocess.TimeoutExpired as error:
        for name, stream in (("stdout", sys.stdout), ("stderr", sys.stderr)):
            raw = getattr(error, name, None)
            if raw:
                print(raw.decode("utf-8", errors="replace") if isinstance(raw, bytes) else raw, end="", file=stream)
        print(str(error), file=sys.stderr)
        for note in getattr(error, "__notes__", []):
            print(note, file=sys.stderr)
        return 124
    except (OSError, ValueError) as error:
        result = getattr(error, "engine_result", None)
        if result is not None:
            print(result.stdout, end="")
            print(result.stderr, end="", file=sys.stderr)
        print(str(error), file=sys.stderr)
        for note in getattr(error, "__notes__", []):
            print(note, file=sys.stderr)
        return 1
    print(result.stdout, end="")
    print(result.stderr, end="", file=sys.stderr)
    if hasattr(result, "preservation_error"):
        print("Project evidence failed: " + result.preservation_error, file=sys.stderr)
    return result.returncode if result.returncode >= 0 else 128 - result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
