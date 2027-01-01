#!/usr/bin/env python3
"""Summarize supplied real XCTest logs without reclassifying them as device data."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def read_result(relative_path):
    text = (HERE / relative_path).read_text()
    totals = re.findall(r"Executed (\d+) tests, with (\d+) failures?", text)
    if not totals:
        raise ValueError(f"Missing executed XCTest results: {relative_path}")
    values = re.search(
        r"FRAGMENT_ENTRY_RESULT expectedStart=(\d+) actualStart=(\d+) "
        r"preSplitRejected=(true|false) periods=(\d+)", text)
    if not values:
        raise ValueError(f"Missing native fixture observation: {relative_path}")
    tests, failures = map(int, totals[-1])
    expected, actual, rejected, periods = values.groups()
    failed = re.findall(r"Test Case '([^']+)' failed", text)
    assert len(failed) == failures
    return {
        "raw_log": relative_path,
        "tests": tests,
        "failures": failures,
        "passed": tests - failures,
        "failed_tests": failed,
        "expected_contract_start_unix": int(expected),
        "observed_start_unix": int(actual),
        "onset_difference_seconds": int(actual) - int(expected),
        "pre_split_rejected": rejected == "true",
        "periods": int(periods),
    }


def sha256(data):
    return hashlib.sha256(data).hexdigest()


snapshot_dir = HERE / "reference_sources"
snapshot = json.loads((snapshot_dir / "snapshot_manifest.json").read_text())
for name, source in snapshot["sources"].items():
    assert sha256((snapshot_dir / name).read_bytes()) == source["compiled_sha256"], name
for name, source in snapshot["tests"].items():
    assert sha256((snapshot_dir / "ios/StrapTests" / name).read_bytes()) == source["sha256"], name

baseline = read_result("evidence/historical_5ef/reference_existing_run.txt")
candidate = read_result("evidence/historical_5ef/candidate_existing_run.txt")
integrated = read_result("evidence/integrated_main/test.log")
assert (baseline["tests"], baseline["failures"]) == (29, 1)
assert (candidate["tests"], candidate["failures"]) == (29, 0)
assert (integrated["tests"], integrated["failures"]) == (29, 0)
assert baseline["failed_tests"] == [
    "SleepDetectFragmentEntryReproducer.testFiftyMinuteMotionDelimitedFirstFragmentReachesNocturnalMerge"
]
integrated_manifest = json.loads((HERE / "evidence/integrated_main/manifest.json").read_text())
assert integrated_manifest["compile_exit_code"] == integrated_manifest["test_exit_code"] == 0
with tempfile.TemporaryDirectory(prefix="strap-detector-summary-") as directory:
    detector = Path(directory) / "SleepDetect.swift"
    detector.write_bytes((snapshot_dir / "SleepDetect.swift").read_bytes())
    subprocess.run(["patch", "--batch", "--forward", str(detector),
                    str(HERE / "fragment_entry_candidate.patch")],
                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True)
    patched_hash = sha256(detector.read_bytes())
assert patched_hash == integrated_manifest["compiled_detector_sha256"], (
    "Integrated detector used for evidence is not exactly the reference plus supplied patch"
)

report = {
    "historical_reference_commit": snapshot["reference_commit"],
    "integrated_base_commit": integrated_manifest["integration_base"],
    "integrated_working_checkout_head": integrated_manifest["working_checkout_head"],
    "reference_detector_sha256": snapshot["sources"]["SleepDetect.swift"]["compiled_sha256"],
    "candidate_and_integrated_detector_sha256": patched_hash,
    "candidate_patch_sha256": sha256((HERE / "fragment_entry_candidate.patch").read_bytes()),
    "baseline_historical_native_run": baseline,
    "candidate_historical_temporary_source_run": candidate,
    "integrated_main_based_working_source_run": integrated,
    "dependency_scope": (
        "Historical before/after compiled 5ef source and staging dependencies; integrated run compiled "
        "current main-based production dependencies. Source/test hashes and selected line ranges are supplied."
    ),
    "existing_tests_unchanged": 27,
    "existing_tests_pass_in_all_three": True,
    "new_contract_tests": 2,
    "runner_edits_production": False,
    "full_ios_suite_executed_by_this_harness": False,
    "full_publication_path_executed_by_this_harness": False,
    "hardware_replay_performed_by_this_harness": False,
    "psg_validation_performed_by_this_harness": False,
    "interpretation": (
        "Native synthetic regression of the existing nocturnal fragment entry/merge contract. "
        "The expected start is a software contract assertion, not an independently measured sleep label. "
        "The results do not prove the owner's installed-build cause or physiological accuracy."
    ),
}
(HERE / "validation_summary.json").write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
