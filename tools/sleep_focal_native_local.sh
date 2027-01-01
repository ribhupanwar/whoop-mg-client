#!/usr/bin/env bash
# On the owner's Mac: bash tools/sleep_focal_native_local.sh SNAPSHOT.json DEVICE_TYPE_ID RUNTIME_ID
# Requires Xcode 26.2, xcodegen, Python 3.10+, an installed iPhone runtime.
# Obtain IDs with xcrun simctl list devicetypes / xcrun simctl list runtimes.
# Use only a private owner-provided [V18Sample] Codable JSON. Never run in CI.
set -euo pipefail
if [[ $# != 3 || -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then
    echo "Private local Mac replay only: SNAPSHOT DEVICE_TYPE_ID RUNTIME_ID" >&2
    exit 2
fi
if [[ "$(uname -s)" != Darwin || ! -f "$1" ]]; then
    echo "A Mac with an installed iPhone simulator and a local snapshot is required." >&2
    exit 2
fi
umask 077
root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
snapshot="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/strap-focal.XXXXXXXX")"
receipts="$(mktemp -d "${TMPDIR:-/tmp}/strap-focal-receipts.XXXXXXXX")"
sim=""
cleanup() {
    if [[ -n "$sim" ]]; then
        xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
        xcrun simctl delete "$sim" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
git -C "$root" rev-parse HEAD > "$receipts/source-head.txt"
git -C "$root" archive HEAD | tar -xf - -C "$scratch"
cd "$scratch"
mkdir ios/Phase4FocalResources
# Register a temporary test-only JSON bundle directory. Production source is
# neither edited nor loaded from the user's live checkout.
python3 -B - <<'PY'
from pathlib import Path
project = Path("ios/project.yml")
text = project.read_text()
target = "    sources:\n      - StrapTests\n"
assert text.count(target) == 1, "Unexpected test target layout"
project.write_text(text.replace(target, target + "      - path: Phase4FocalResources\n"
                               "        buildPhase: resources\n"))
PY
cp tools/sleep_focal_native_local.swift ios/StrapTests/SleepFocalPrivateLocalTests.swift
# Empty placeholders allow project generation and dependency resolution before
# the copied snapshot appears in the build tree.
touch ios/Phase4FocalResources/snapshot.json ios/Phase4FocalResources/python-reference.json
(cd ios && xcodegen generate) > "$receipts/project.log" 2>&1
xcodebuild -project ios/Strap.xcodeproj -scheme Strap -resolvePackageDependencies \
    > "$receipts/dependencies.log" 2>&1

cp -- "$snapshot" ios/Phase4FocalResources/snapshot.json
python3 -B - > "$receipts/python.log" 2>&1 <<'PY'
from datetime import timedelta
from hashlib import sha256
from pathlib import Path
import json
from whoop.health import _canonical_sleep_rows, detect_sleep
from whoop.records import RecordHeader, V18Sample

resources = Path("ios/Phase4FocalResources")
source = (resources / "snapshot.json").read_bytes()
samples = []
for row in json.loads(source.decode("utf-8-sig")):
    header = row["header"]
    axes = tuple(row.get(f"gravity{axis}G") for axis in "XYZ")
    if any(x is None for x in axes) and any(x is not None for x in axes):
        raise ValueError("Partial gravity is not representable by Python; stop the parity comparison.")
    samples.append(V18Sample(
        RecordHeader(header["version"], header["flags"], header["recordIndex"],
                     header["unix"], header["subsecQ15"]), row["heartRate"],
        row.get("rrIntervalsMS", []), row.get("rrPaddingValid", True),
        dynamic_accel_g=row.get("dynamicAccelG"),
        gravity_g=None if axes[0] is None else axes, skin_temp_c=row.get("skinTempC"),
        activity_class=row.get("activityClass"), step_motion_counter=row.get("stepCounter"),
        sleep_state=row.get("sleepState"), sleep_state_byte=row.get("sleepStateByte"),
        cardiac_flags=row.get("cardiacFlags"), heart_rate_alt=row.get("heartRateAlt"),
        hr_quality_flags=row.get("hrQualityFlags"),
        signal_quality_log_variance=row.get("signalQualityLogVariance"),
        step_cadence=row.get("stepCadence"),
        spo2_candidate_pct=row.get("spo2CandidatePct"),
        spo2_candidate_status=row.get("spo2CandidateKind")))
if not samples:
    raise ValueError("Empty snapshot.")
canonical = _canonical_sleep_rows(samples)
selection = "".join(f"{r.unix}:{r.header.record_index}\n" for r in canonical)
trace = []
periods = detect_sleep(samples, tz_offset=timedelta(seconds=19800), trace_sink=trace.append)
comparison = dict(snapshotSHA256=sha256(source).hexdigest(), timezoneOffset=19800,
                  rowCount=len(samples), canonicalWinnerSHA256=sha256(selection.encode()).hexdigest(),
                  windows=[dict(start=p.start_unix, end=p.end_unix+1, wakeEvents=p.wake_events)
                           for p in periods],
                  gates=[event["gate"] + ":" + event.get("verdict", "?")
                         for event in trace[:100] if "gate" in event])
(resources / "python-reference.json").write_text(json.dumps(comparison))
PY
sim="$(xcrun simctl create 'STRAP Private Focal Replay' "$2" "$3")"
xcrun simctl boot "$sim" > "$receipts/simulator.log" 2>&1
xcrun simctl bootstatus "$sim" -b >> "$receipts/simulator.log" 2>&1
if ! xcodebuild -project ios/Strap.xcodeproj -scheme Strap \
    -destination "platform=iOS Simulator,id=$sim" \
    -derivedDataPath "$scratch/build" -resultBundlePath "$receipts/PrivateFocal.xcresult" \
    -disableAutomaticPackageResolution -parallel-testing-enabled NO \
    -only-testing:StrapTests/SleepFocalPrivateLocalTests CODE_SIGNING_ALLOWED=NO test \
    > "$receipts/PrivateFocal.log" 2>&1; then
    echo "Private replay did not complete; inspect only on this Mac: $receipts" >&2
    exit 1
fi
echo "Native comparison completed on this Mac (not a parity verdict). Private paths: $receipts"
# The XCTest attachment identifies canonical/first window disagreement or
# matches through the detector. It does not replay persisted prior sessions.
