#!/usr/bin/env python3
"""Validate saved native replay evidence and create its portable hash inventory."""
import argparse
import hashlib
import json
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--check", action="store_true", help="verify existing summary and inventory without rewriting")
args = parser.parse_args()
root = Path(__file__).resolve().parent


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def read_run(name):
    folder = root / "evidence" / name
    run = json.loads((folder / "manifest.json").read_text())
    for stream in ["stdout", "stderr"]:
        assert sha256((folder / (stream + ".log")).read_bytes()) == run[stream + "_sha256"], (name, stream)
    assert run["fixture_sha256"] == sha256((root / "synthetic_context.csv").read_bytes())
    return run


before = read_run("before_main")
after = read_run("after_main")
shadow = read_run("after_shadow_5ef")
assert before["exit_code"] != 0
failure = (root / "evidence/before_main/stderr.log").read_text()
assert "cannot find type 'HistoryDatabase' in scope" in failure
assert "cannot find 'autoreleasepool' in scope" in failure
assert not (root / "evidence/before_main/stdout.log").read_text().strip()
assert before["sources"] == after["sources"], "Main before/after inputs changed beyond the shell"
assert before["script_sha256"] == sha256((root / "baseline_replay_sleep_export.sh").read_bytes())
patched = sha256((root / "patched_replay_sleep_export.sh").read_bytes())
for name, run in [("after_main", after), ("after_shadow_5ef", shadow)]:
    assert run["script_sha256"] == patched
    assert run["exit_code"] == 0 and run["smoke_assertions_passed"]
    records = [json.loads(line) for line in (root / "evidence" / name / "stdout.log").read_text().splitlines()]
    assert records == [{"kind": "capture", "records": 8, "timezone": "GMT"}]
    assert run["observed_records"] == 8 and run["observed_sleep_windows"] == 0
assert after["optional_shadow_sources"] == []
assert shadow["optional_shadow_sources"] == [
    "ios/Strap/Analysis/SleepStagerPersonalization.swift",
    "ios/Strap/Analysis/SleepStagerReplay.swift",
]
summary = {
    "finding": "Standalone replay shell compiled unrelated archive I/O with unavailable app/Darwin dependencies",
    "classification": "confirmed source/tool compile defect; native synthetic smoke verification",
    "main_based_head": before["resolved_commit_or_worktree_head"],
    "main_swift_sources_identical_before_after": True,
    "shadow_layout_reference": shadow["resolved_commit_or_worktree_head"],
    "baseline_shell_sha256": before["script_sha256"],
    "patched_shell_sha256": patched,
    "replay_swift_body_unchanged_sha256": after["sources"]["tools/replay_sleep_export.swift"],
    "fixture_sha256": after["fixture_sha256"],
    "before": {"exit_code": before["exit_code"], "runtime_executed": False,
               "errors": ["HistoryDatabase unavailable", "autoreleasepool unavailable"]},
    "after_main": {"exit_code": after["exit_code"], "records": 8, "sleep_windows": 0,
                   "optional_shadow_files_compiled": 0},
    "after_shadow": {"exit_code": shadow["exit_code"], "records": 8, "sleep_windows": 0,
                     "optional_shadow_files_compiled": 2},
    "actual_runs": ["evidence/before_main", "evidence/after_main", "evidence/after_shadow_5ef"],
    "app_swift_changed_by_fix": False,
    "replay_algorithm_body_changed": False,
    "runtime_nonempty_staging_tested": False,
    "hardware_or_psg_accuracy_established": False,
    "full_ios_build_tested_here": False,
}
summary_text = json.dumps(summary, indent=2) + "\n"
summary_path = root / "validation_summary.json"
if args.check:
    assert summary_path.read_text() == summary_text, "Saved summary differs from raw evidence"
else:
    summary_path.write_text(summary_text)

inventory = root / "MANIFEST_SHA256.txt"
files = sorted(p for p in root.rglob("*") if p.is_file() and p != inventory
               and "__pycache__" not in p.parts and p.suffix != ".pyc")
hashes = "".join(sha256(path.read_bytes()) + "  " + path.relative_to(root).as_posix() + "\n" for path in files)
if args.check:
    assert inventory.read_text() == hashes, "Package manifest mismatch"
    print(f"Verified {len(files)} package files and all three actual native run records.")
else:
    inventory.write_text(hashes)
    print(f"Saved native evidence summary and hashes for {len(files)} files.")
