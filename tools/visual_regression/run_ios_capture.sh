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
exit "$test_status"
