#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s DEVICE_TYPE OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi

case "$1" in
    iPhone-17-Pro|iPhone-Air) device_type="$1" ;;
    *) printf 'Unknown capture profile: %s\n' "$1" >&2; exit 2 ;;
esac

mkdir -p "$2"
output=$(cd "$2" && pwd)
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"

runtime_id=com.apple.CoreSimulator.SimRuntime.iOS-26-2
runtime=$(xcrun simctl list runtimes --json | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["runtimes"]
for runtime in runtimes:
    if runtime["identifier"] == sys.argv[1] and runtime["isAvailable"]:
        print(runtime["identifier"] + " (" + runtime["buildversion"] + ")")
        break
else:
    raise SystemExit("The approved iOS 26.2 simulator runtime is unavailable")
' "$runtime_id")
device=$(xcrun simctl create "STRAP Visual Capture $device_type" "com.apple.CoreSimulator.SimDeviceType.$device_type" "$runtime_id")
trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device" >/dev/null 2>&1 || true' EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcrun simctl ui "$device" appearance dark
xcrun simctl status_bar "$device" override --time '9:41' --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
    --batteryState discharging --batteryLevel 100

# Match the native iOS CI asset preparation without changing source artwork.
icon="ios/Strap/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
test -f "$icon"
width=$(sips -g pixelWidth "$icon" | awk '/pixelWidth:/ {print $2}')
height=$(sips -g pixelHeight "$icon" | awk '/pixelHeight:/ {print $2}')
if [[ "$width" != 1024 || "$height" != 1024 ]]; then
    sips -z 1024 1024 "$icon" >/dev/null
fi
test "$(sips -g pixelWidth "$icon" | awk '/pixelWidth:/ {print $2}')" = 1024
test "$(sips -g pixelHeight "$icon" | awk '/pixelHeight:/ {print $2}')" = 1024

(cd ios && xcodegen generate)
set +e
xcodebuild -project ios/Strap.xcodeproj -scheme Strap \
    -destination "platform=iOS Simulator,id=$device" \
    -configuration Debug -derivedDataPath "$output/derived-data" \
    -resultBundlePath "$output/capture.xcresult" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES \
    -only-testing:StrapUITests/VisualCaptureTests \
    STRAP_BUILD_REVISION="$(git rev-parse HEAD)" CODE_SIGNING_ALLOWED=NO test 2>&1 | tee "$output/xcodebuild.log"
test_status=${PIPESTATUS[0]}
set -e

# Copy whatever the test completed before a failure, while the temporary
# simulator still exists. Failed tests retain their ordinary xcresult as well.
if runner=$(xcrun simctl get_app_container "$device" com.ribhupanwar.strap.ui-tests.xctrunner data 2>/dev/null); then
    if [[ -d "$runner/Library/Caches/STRAPVisualCapture" ]]; then
        mkdir -p "$output/captures"
        cp -R "$runner/Library/Caches/STRAPVisualCapture/." "$output/captures/"
        python3 - "$device_type" "$runtime" "$(xcodebuild -version)" "$(git rev-parse HEAD)" > "$output/captures/environment.json" <<'PY'
import json, sys

model, runtime, xcode, sha = sys.argv[1:]
print(json.dumps({
    "device": model,
    "runtime": runtime,
    "xcode": xcode,
    "source_sha": sha,
    "appearance": "dark",
    "language": "en-US",
    "timezone": "UTC",
}, indent=2))
PY
    fi
fi
# Retain the optional DEBUG/design-preview-only navigation trace without
# reading other app files or changing the original XCTest status.
if app_container=$(xcrun simctl get_app_container "$device" com.ribhupanwar.strap data 2>/dev/null); then
    if ! python3 - "$app_container/Library/Caches/STRAPTabNavigationTrace" "$output/report/tab-navigation-trace" \
        "$app_container/Library/Caches/STRAPActivitySheetTrace" "$output/report/activity-sheet-trace" <<'PYTRACE'
from pathlib import Path
import itertools, json, math, os, re, stat, sys, uuid
if len(sys.argv) not in {3, 5}:
    raise SystemExit("expected tab trace paths and optionally activity trace paths")
source, destination = map(Path, sys.argv[1:3])
tabs = {"home", "health", "humans", "train", "plan", "more"}
tops = {"empty", "sleepAnalysis", "settings", "other"}
events = {"rootAppeared", "rootConfigured", "activeStart", "activeEnd", "inactive", "background",
          "barGeometry", "viewportGeometry", "actionEntry", "actionIgnored", "feedbackReturned",
          "actionAssigned", "tabChanged", "homePathChanged", "healthPathChanged", "morePathChanged"}
def finite(value):
    return type(value) in {float, int} and math.isfinite(value)
def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON property")
        result[key] = value
    return result
def validated(data):
    try:
        lines = data.splitlines()
        if not 0 < len(lines) <= 128:
            return None
        canonical = []
        for ordinal, line in enumerate(lines):
            item = json.loads(line, object_pairs_hook=unique_object)
            if (type(item) is not dict or set(item) != {"ordinal", "uptime", "event", "snapshot"}
                    or type(item["ordinal"]) is not int or item["ordinal"] != ordinal):
                return None
            if item["event"] not in events or not finite(item["uptime"]):
                return None
            snap = item["snapshot"]
            required = {"rootID", "tab", "homeDepth", "homeTop", "healthDepth", "moreDepth"}
            if type(snap) is not dict or not required <= set(snap) <= required | {"requested", "previous", "barTop", "viewportWidth"}:
                return None
            if str(uuid.UUID(snap["rootID"])) != snap["rootID"].lower():
                return None
            if snap["tab"] not in tabs or snap["homeTop"] not in tops:
                return None
            if any(snap.get(k) is not None and snap[k] not in tabs for k in ("requested", "previous")):
                return None
            if any(type(snap[k]) is not int or snap[k] < 0 for k in ("homeDepth", "healthDepth", "moreDepth")):
                return None
            if any(snap.get(k) is not None and not finite(snap[k]) for k in ("barTop", "viewportWidth")):
                return None
            canonical.append(json.dumps(item, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("utf-8"))
        output = b"\n".join(canonical) + b"\n"
        return output if len(output) <= 32 * 1024 else None
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
        return None
activity_events = {"screen.appeared", "screen.disappeared", "scene.changed", "history.tap.before",
                   "history.tap.after", "selection.changed", "history.appeared", "history.disappeared",
                   "strainTarget.appeared", "strainTarget.disappeared",
                   "strainTarget.done.before", "strainTarget.done.after"}
activity_selections = {"none", "history", "strainTarget", "workoutOptions"}
def validated_activity(data):
    try:
        lines = data.splitlines()
        if not 0 < len(lines) <= 128:
            return None
        canonical = []
        for ordinal, line in enumerate(lines):
            item = json.loads(line, object_pairs_hook=unique_object)
            if (type(item) is not dict or set(item) != {"ordinal", "uptime", "event", "snapshot"}
                    or type(item["ordinal"]) is not int or item["ordinal"] != ordinal):
                return None
            if item["event"] not in activity_events or not finite(item["uptime"]) or item["uptime"] < 0:
                return None
            snap = item["snapshot"]
            required = {"screenID", "selection", "pickerOpen", "sceneActive", "showsPrestart"}
            if type(snap) is not dict or set(snap) != required:
                return None
            if str(uuid.UUID(snap["screenID"])) != snap["screenID"].lower():
                return None
            if snap["selection"] not in activity_selections:
                return None
            if any(type(snap[k]) is not bool for k in ("pickerOpen", "sceneActive", "showsPrestart")):
                return None
            canonical.append(json.dumps(item, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("utf-8"))
        output = b"\n".join(canonical) + b"\n"
        return output if len(output) <= 32 * 1024 else None
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
        return None
def copy_traces(source, destination, pattern, validate):
    if not source.is_dir() or source.is_symlink():
        return
    directory_fd = os.open(source, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        with os.scandir(directory_fd) as entries:
            names = [entry.name for entry in itertools.islice(entries, 64)
                     if pattern.fullmatch(entry.name) and entry.is_file(follow_symlinks=False)]
        for name in names[:12]:
            # Anchor the directory and reject a newly substituted link or
            # nonregular file, even if it changed after directory discovery.
            try:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory_fd)
                with os.fdopen(fd, "rb") as handle:
                    info = os.fstat(handle.fileno())
                    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 32 * 1024:
                        continue
                    data = handle.read(32 * 1024 + 1)
            except OSError:
                continue
            output = validate(data) if 0 < len(data) <= 32 * 1024 else None
            if output is not None:
                destination.mkdir(parents=True, exist_ok=True)
                (destination / name).write_bytes(output)
    finally:
        os.close(directory_fd)
copy_traces(source, destination,
    re.compile(r"tab-navigation-(?:fresh|pair-first|pair-relaunch|sleep-back)-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jsonl"),
    validated)
if len(sys.argv) == 5:
    activity_source, activity_destination = map(Path, sys.argv[3:5])
    copy_traces(activity_source, activity_destination,
        re.compile(r"activity-sheet-(?:prestart|populated|live)-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jsonl"),
        validated_activity)
PYTRACE
    then
        printf 'Warning: optional synthetic navigation trace copy failed.\n' >&2
    fi
fi
exit "$test_status"
