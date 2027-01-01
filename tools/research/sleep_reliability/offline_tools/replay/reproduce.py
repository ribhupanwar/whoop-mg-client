#!/usr/bin/env python3
"""Run the actual replay shell against exact source copies and a synthetic CSV."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
INPUTS = [
    "ios/Strap/Analysis/AnalysisTypes.swift",
    "ios/Strap/Analysis/Hrv.swift",
    "ios/Strap/Analysis/SleepDetect.swift",
    "ios/Strap/Analysis/SleepStager.swift",
    "ios/Strap/Protocol/V18Record.swift",
    "ios/Strap/Protocol/Gen5Frame.swift",
    "ios/Strap/Protocol/BandChecksums.swift",
    "ios/Strap/Band/HistoricalCaptureRecovery.swift",
    "ios/Shared/ActivityKind.swift",
    "ios/Strap/Band/BandLink.swift",
    "ios/Strap/Band/BandHardwareEventDecoder.swift",
    "tools/replay_sleep_export.swift",
]
OPTIONAL = [
    "ios/Strap/Analysis/SleepStagerPersonalization.swift",
    "ios/Strap/Analysis/SleepStagerReplay.swift",
]


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def repository(explicit):
    if explicit:
        return Path(explicit).resolve()
    for parent in HERE.parents:
        if (parent / "ios/Strap/Analysis/SleepDetect.swift").is_file():
            return parent
    raise SystemExit("Supply --repo PATH when running outside a checkout.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["before", "after"])
    parser.add_argument("--repo")
    parser.add_argument("--source-ref", default="WORKTREE",
                        help="WORKTREE or an explicit Git revision for Swift inputs")
    parser.add_argument("--script", type=Path, help="patched replay shell; defaults to checkout script in after mode")
    parser.add_argument("--swiftc", default=os.environ.get("SWIFTC", "swiftc"))
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    root = repository(args.repo)
    compiler = shutil.which(args.swiftc)
    if not compiler:
        raise SystemExit("Swift compiler missing; put swiftc on PATH or supply --swiftc/SWIFTC.")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if any((output / name).exists() for name in ["manifest.json", "stdout.log", "stderr.log"]):
        raise SystemExit("Output already contains a run; use a new evidence directory.")
    ref = args.source_ref
    resolved = subprocess.check_output(["git", "rev-parse", "HEAD" if ref == "WORKTREE" else ref],
                                       cwd=root, text=True).strip()

    def read(path):
        if ref == "WORKTREE":
            return (root / path).read_bytes()
        return subprocess.check_output(["git", "show", f"{resolved}:{path}"], cwd=root)

    def exists(path):
        if ref == "WORKTREE":
            return (root / path).is_file()
        return subprocess.run(["git", "cat-file", "-e", f"{resolved}:{path}"], cwd=root,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0

    inputs = {path: read(path) for path in INPUTS + [p for p in OPTIONAL if exists(p)]}
    script_path = HERE / "baseline_replay_sleep_export.sh" if args.mode == "before" else (
        args.script.resolve() if args.script else root / "tools/replay_sleep_export.sh")
    script = script_path.read_bytes()
    fixture = HERE / "synthetic_context.csv"
    manifest = {
        "started_at_utc": datetime.now(timezone.utc).isoformat(),
        "mode": args.mode,
        "source_ref": ref,
        "resolved_commit_or_worktree_head": resolved,
        "working_tree_note": "Per-file hashes, not HEAD alone, identify uncommitted inputs." if ref == "WORKTREE" else None,
        "swift_version": subprocess.check_output([compiler, "--version"], text=True).strip(),
        "compiler_binary_sha256": sha256(Path(compiler).read_bytes()),
        "script_sha256": sha256(script),
        "fixture_sha256": sha256(fixture.read_bytes()),
        "fixture": {"records": 8, "spacing_seconds": 1800, "synthetic": True,
                    "independent_sleep_labels": False, "expected_sleep_windows": 0},
        "TZ": "UTC",
        "sources": {path: sha256(data) for path, data in inputs.items()},
        "optional_shadow_sources": [path for path in OPTIONAL if path in inputs],
        "repository_mutated_by_runner": False,
        "app_swift_changed_by_fix": False,
        "full_ios_build": False,
        "device_or_psg_validation": False,
    }
    # Record the exact helper prefix used after the shell fix. This is also
    # recorded for before mode to identify the one relevant archive method.
    archive = inputs["ios/Strap/Band/HistoricalCaptureRecovery.swift"]
    marker = b"    static func decodeLine"
    if archive.count(marker) != 1:
        raise SystemExit("Archive source extraction marker changed; review the shell slice.")
    prefix = archive[:archive.index(marker)]
    manifest["merged_helper_selection"] = {
        "original_path": "ios/Strap/Band/HistoricalCaptureRecovery.swift",
        "first_line": 1,
        "last_line": prefix.count(b"\n"),
        "appended_suffix": "}\n",
        "compiled_sha256_after_fix": sha256(prefix + b"}\n"),
        "used_by_before_script": False,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    with tempfile.TemporaryDirectory(prefix="strap-replay-smoke-") as temporary:
        checkout = Path(temporary)
        for path, data in inputs.items():
            target = checkout / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        shell = checkout / "tools/replay_sleep_export.sh"
        shell.write_bytes(script)
        env = dict(os.environ, SWIFTC=compiler, TZ="UTC")
        print(f"Running native {args.mode} smoke, Swift inputs={ref}, optional shadow files={len(manifest['optional_shadow_sources'])}", flush=True)
        result = subprocess.run(["bash", str(shell), str(fixture)], cwd=checkout,
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        (output / "stdout.log").write_text(result.stdout)
        (output / "stderr.log").write_text(result.stderr)
        manifest["exit_code"] = result.returncode
        manifest["finished_at_utc"] = datetime.now(timezone.utc).isoformat()
        manifest["stdout_sha256"] = sha256(result.stdout.encode())
        manifest["stderr_sha256"] = sha256(result.stderr.encode())
        if result.returncode == 0:
            records = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
            captures = [row for row in records if row.get("kind") == "capture"]
            sleeps = [row for row in records if row.get("kind") == "sleep"]
            manifest["observed_records"] = captures[0]["records"] if len(captures) == 1 else None
            manifest["observed_sleep_windows"] = len(sleeps)
            manifest["smoke_assertions_passed"] = len(captures) == 1 and captures[0]["records"] == 8 and not sleeps
        else:
            manifest["smoke_assertions_passed"] = False
        (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        if result.stdout:
            print(result.stdout, end="")
        if result.stderr:
            print(result.stderr, end="", file=sys.stderr)
        if result.returncode == 0 and not manifest["smoke_assertions_passed"]:
            print("Unexpected sparse replay result; inspect saved native output.", file=sys.stderr)
            return 2
        return result.returncode


if __name__ == "__main__":
    sys.exit(main())
