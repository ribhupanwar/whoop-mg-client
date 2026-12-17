#!/usr/bin/env python3
"""Verify the isolated reliability candidate without changing the checkout.

Archive the pinned classification checkpoint, validate and apply the four-file
research patch in a temporary directory, then execute the existing native
harnesses against those exact candidate files. Full iOS build/retained-night
replay remain the responsibility of the independent integration branch.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
NATIVE_TESTS = (
    "SleepNocturnalFragmentAdmissionTests.swift",
    "RespirationUnavailableReasonTests.swift",
    "SleepBathroomBreakMergingTests.swift",
    "SleepDetectInvalidMotionTests.swift",
)
EXPECTED_TESTS = 33


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def validate(path: Path, expected: str) -> None:
    actual = sha256(path)
    if actual != expected:
        raise ValueError(f"SHA-256 mismatch for {path}: expected {expected}, got {actual}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--swiftc", default=os.environ.get("SWIFTC") or shutil.which("swiftc"))
    parser.add_argument("--output", type=Path, default=HERE / "results")
    args = parser.parse_args()
    if not args.swiftc:
        parser.error("Swift compiler unavailable; use --swiftc or set SWIFTC")
    # Preserve the swiftc filename: its symlink target swift-driver dispatches by
    # invocation name and rejects direct execution under that target filename.
    compiler = os.path.abspath(args.swiftc)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((HERE / "CANDIDATE_MANIFEST.json").read_text())
    patch = HERE / "candidate.patch"
    validate(patch, manifest["patch_sha256"])
    for name, expected in manifest["tests"].items():
        validate(HERE / "tests" / name, expected)
    baseline = manifest["baseline_commit"]
    # Fail before creating a source tree if the exact baseline is unavailable.
    subprocess.run(["git", "cat-file", "-e", baseline + "^{commit}"], cwd=ROOT, check=True)
    summary = {
        "scope": "Isolated four-file research candidate; no current-checkout changes",
        "baseline_commit": baseline,
        "driver_checkout_commit": subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
        "patch_sha256": manifest["patch_sha256"],
        "candidate_source_sha256": {
            name: values["candidate_sha256"] for name, values in manifest["source_files"].items()},
        "bundled_test_sha256": manifest["tests"],
        "timezone_env": "UTC",
        "commands": [],
        "limitations": [
            "Synthetic software evidence, not hardware, retained-capture or PSG validation.",
            "33 native XCTest cases use exact Foundation-compatible source/dependency slices, not an iOS app build.",
            "13 timezone checks execute exact named source methods with explicit fixture-only dependency types.",
            "The six bundled HealthMonitorSessionTimezoneTests XCTest cases require independent iOS CI; this runner does not execute them.",
            "No session/cache version or migration change is included; integration must review invalidation and historical replay.",
        ],
    }
    summary_path = output / "summary.json"

    def record() -> None:
        summary_path.write_text(json.dumps(summary, indent=2, allow_nan=False) + "\n")

    def run(name: str, command: list[str], env: dict[str, str]) -> None:
        log = output / (name + ".log")
        print(f"Running {name}; log: {log}", flush=True)
        with log.open("w") as stream:
            result = subprocess.run(command, cwd=ROOT, env=env, stdout=stream, stderr=subprocess.STDOUT)
        summary["commands"].append({"name": name, "argv": command,
                                    "exit_code": result.returncode, "log": log.name})
        record()
        if result.returncode:
            raise RuntimeError(f"{name} failed with exit {result.returncode}; inspect {log}")

    record()
    with tempfile.TemporaryDirectory(prefix="strap-reliability-candidate-") as temporary:
        candidate = Path(temporary)
        archive = subprocess.Popen(["git", "archive", "--format=tar", baseline],
                                   cwd=ROOT, stdout=subprocess.PIPE)
        assert archive.stdout is not None
        with tarfile.open(fileobj=archive.stdout, mode="r|") as stream:
            stream.extractall(candidate, filter="data")
        archive.stdout.close()
        if archive.wait():
            raise RuntimeError("Could not archive pinned baseline")
        for name, values in manifest["source_files"].items():
            validate(candidate / name, values["baseline_sha256"])
        subprocess.run(["git", "apply", "--check", str(patch)], cwd=candidate, check=True)
        subprocess.run(["git", "apply", str(patch)], cwd=candidate, check=True)
        for name, values in manifest["source_files"].items():
            validate(candidate / name, values["candidate_sha256"])
        test_dir = candidate / "ios" / "StrapTests"
        for name in manifest["tests"]:
            shutil.copyfile(HERE / "tests" / name, test_dir / name)
        combined = candidate / "ReliabilityCandidateRegressionTests.swift"
        combined.write_bytes(b"\n".join((test_dir / name).read_bytes() for name in NATIVE_TESTS))
        summary["executed_xctest_files_sha256"] = {
            name: sha256(test_dir / name) for name in NATIVE_TESTS}
        summary["combined_test_sha256"] = sha256(combined)
        summary["driver_sha256"] = {
            name: sha256(ROOT / name) for name in (
                "tools/research/sleep_reliability_probe.py",
                "tools/research/signal_availability/native_timezone_repro.py")}
        environment = dict(os.environ, SWIFTC=compiler, TZ="UTC")
        reliability = ROOT / "tools/research/sleep_reliability_probe.py"
        run("native_regressions", [sys.executable, str(reliability),
            "--source-dir", str(candidate), "--test-file", str(combined),
            "--output", str(output / "native_regression_manifest.json")], environment)
        counts = [int(value) for value in re.findall(
            r"Executed (\d+) tests?, with 0 failures", (output / "native_regressions.log").read_text())]
        if max(counts, default=0) != EXPECTED_TESTS:
            raise RuntimeError(f"Expected {EXPECTED_TESTS} passing native tests; observed summaries {counts}")
        summary["native_xctest_passed"] = EXPECTED_TESTS
        run("native_probe", [sys.executable, str(reliability), "--source-dir", str(candidate),
            "--output", str(output / "native_probe.json")], environment)
        probe = json.loads((output / "native_probe.json").read_text())
        detected = probe["detector"]["detected"]
        if not (len(detected) == 1 and detected[0]["duration_seconds"] == 18000
                and detected[0]["start_unix"] == probe["detector"]["first_fragment_start"]):
            raise RuntimeError("Candidate did not retain the expected first fragment")
        summary["native_probe_detector"] = detected
        timezone = ROOT / "tools/research/signal_availability/native_timezone_repro.py"
        run("timezone_subset", [sys.executable, str(timezone), "--source-dir", str(candidate),
            "--swiftc", compiler, "--output", str(output / "timezone_subset.json")], environment)
        timezone_result = json.loads((output / "timezone_subset.json").read_text())
        if timezone_result["passed"] != 13 or timezone_result["total"] != 13:
            raise RuntimeError("Timezone subset did not execute all 13 expected checks")
        summary["timezone_subset_checks_passed"] = timezone_result["passed"]
        summary["completed"] = True
        record()
    print(json.dumps({"summary": str(summary_path), "native_xctest_passed": EXPECTED_TESTS,
                      "timezone_subset_checks_passed": 13, "completed": True}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
