#!/usr/bin/env python3
"""Summarize the supplied native XCTest logs; never substitute synthetic PSG labels."""
import hashlib
import json
from pathlib import Path
import re
import subprocess

audit_dir = Path(__file__).resolve().parent
repo_root = audit_dir.parents[2]
reference = "5ef3e32d442843d3a469af88110c03565fad90c8"
source_path = "ios/Strap/Analysis/SleepDetect.swift"
original = subprocess.check_output(["git", "show", f"{reference}:{source_path}"], cwd=repo_root)
assert (repo_root / source_path).read_bytes() == original, (
    "Working detector differs from the audited source; do not relabel these logs."
)

def read_result(filename):
    text = (audit_dir / filename).read_text()
    totals = re.findall(r"Executed (\d+) tests, with (\d+) failures?", text)
    assert totals, f"Missing executed XCTest result in {filename}"
    inputs = re.search(
        r"FRAGMENT_ENTRY_RESULT expectedStart=(\d+) actualStart=(\d+) "
        r"preSplitRejected=(true|false) periods=(\d+)", text
    )
    assert inputs, filename
    tests, failures = map(int, totals[-1])
    expected, actual, rejected, periods = inputs.groups()
    failed_tests = re.findall(r"Test Case '([^']+)' failed", text)
    assert len(failed_tests) == failures
    return {
        "log": filename,
        "tests": tests,
        "failures": failures,
        "passed": tests - failures,
        "failed_tests": failed_tests,
        "expected_contract_start_unix": int(expected),
        "observed_start_unix": int(actual),
        "onset_difference_seconds": int(actual) - int(expected),
        "pre_split_rejected": rejected == "true",
        "periods": int(periods),
    }

baseline = read_result("reference_existing_run.txt")
candidate = read_result("candidate_existing_run.txt")
assert (baseline["tests"], baseline["failures"]) == (29, 1)
assert (candidate["tests"], candidate["failures"]) == (29, 0)
assert baseline["failed_tests"] == [
    "SleepDetectFragmentEntryReproducer.testFiftyMinuteMotionDelimitedFirstFragmentReachesNocturnalMerge"
]
report = {
    "audited_commit": reference,
    "source_path": source_path,
    "source_sha256": hashlib.sha256(original).hexdigest(),
    "candidate_patch_sha256": hashlib.sha256(
        (audit_dir / "fragment_entry_candidate.patch").read_bytes()
    ).hexdigest(),
    "execution": "Swift 6.0.3 native Linux XCTest, TZ=UTC; synthetic fixture calendar Asia/Kolkata",
    "baseline": baseline,
    "candidate_temporary_source_copy": candidate,
    "existing_tests_unchanged": 27,
    "existing_tests_pass_in_both": True,
    "new_tests": 2,
    "production_detector_modified": False,
    "full_ios_test_suite_executed": False,
    "hardware_replay_performed": False,
    "psg_validation_performed": False,
    "interpretation": (
        "Native synthetic regression of documented fragment entry/merge behavior; "
        "not evidence of physiological accuracy or of the owner's installed-build cause."
    ),
}
(audit_dir / "validation_summary.json").write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
