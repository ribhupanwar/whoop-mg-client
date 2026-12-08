#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s compact|large OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi
case "$1" in compact|large) profile="$1" ;; *) exit 2 ;; esac
mkdir -p "$2"
output=$(cd "$2" && pwd)
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
source_sha=$(git rev-parse HEAD)
mkdir -p "$output/captures"

xcrun simctl list runtimes --json > "$output/runtimes.json"
if ! python3 - "$output/runtimes.json" <<'PY'
import json, sys
assert any(r.get("isAvailable") and "watchOS" in r.get("identifier", "")
           for r in json.load(open(sys.argv[1]))["runtimes"])
PY
then
    xcodebuild -downloadPlatform watchOS > "$output/runtime-download.log" 2>&1
    xcrun simctl list runtimes --json > "$output/runtimes.json"
fi
xcrun simctl list devicetypes --json > "$output/device-types.json"
python3 - "$output/runtimes.json" "$output/device-types.json" "$profile" > "$output/selection.json" <<'PY'
import json, re, sys
runtimes = [r for r in json.load(open(sys.argv[1]))["runtimes"]
            if r.get("isAvailable") and "watchOS" in r.get("identifier", "")]
version = lambda r: tuple(map(int, r.get("version", "0").split(".")))
runtime = max(runtimes, key=version)
parts = (*version(runtime), 0, 0)
runtime_number = (parts[0] << 16) + (parts[1] << 8) + parts[2]
devices = [d for d in json.load(open(sys.argv[2]))["devicetypes"]
           if "Apple Watch" in d.get("name", "")
           and d.get("minRuntimeVersion", 0) <= runtime_number <= d.get("maxRuntimeVersion", 2**32 - 1)]
sizes = (42, 41, 40) if sys.argv[3] == "compact" else (46, 45, 44, 49)
for size in sizes:
    candidates = [d for d in devices if re.search(rf"\b{size}mm\b", d["name"])]
    if candidates:
        # Prefer the newest named Series within the requested physical size.
        device = max(candidates, key=lambda d: tuple(map(int, re.findall(r"\d+", d["name"]))))
        break
else:
    raise SystemExit("No compatible Watch device for " + sys.argv[3])
print(json.dumps({"runtime": runtime, "device_type": device, "profile": sys.argv[3]}, indent=2))
PY
runtime_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"]["identifier"])' "$output/selection.json")
device_type=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["device_type"]["identifier"])' "$output/selection.json")
device=$(xcrun simctl create "STRAP Watch Visual $profile" "$device_type" "$runtime_id")
trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device" >/dev/null 2>&1 || true' EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
# Watch runtime support for the status-bar override varies; record the result.
status_bar_override_succeeded=false
if xcrun simctl status_bar "$device" override --time '9:41' > "$output/status-bar.log" 2>&1; then
    status_bar_override_succeeded=true
fi
(cd ios && xcodegen generate)
xcodebuild -project ios/Strap.xcodeproj -scheme StrapWatch \
    -destination "platform=watchOS Simulator,id=$device" \
    -configuration Debug -derivedDataPath "$output/derived-data" \
    -resultBundlePath "$output/build.xcresult" \
    CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$output/xcodebuild.log"
app="$output/derived-data/Build/Products/Debug-watchsimulator/StrapWatch.app"
test -d "$app"
bundle=com.ribhupanwar.strap.watchkitapp
xcrun simctl install "$device" "$app"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
receipt="$container/Library/Caches/STRAPWatchVisualCapture/ready.json"
python3 - tools/visual_regression/watch_fixtures.json > "$output/fixture-names.txt" <<'PY'
import json, sys
print("\n".join(item["name"] for item in json.load(open(sys.argv[1]))["fixtures"]))
PY
while IFS= read -r fixture; do
    rm -f "$receipt"
    SIMCTL_CHILD_TZ=UTC xcrun simctl launch --terminate-running-process "$device" "$bundle" \
        --watch-visual-capture --watch-fixture "$fixture" \
        -AppleLanguages '(en)' -AppleLocale en_US > "$output/launch-$fixture.log" 2>&1
    ready=false
    for attempt in {1..30}; do
        if [[ -s "$receipt" ]]; then ready=true; break; fi
        sleep 1
    done
    if [[ "$ready" != true ]]; then
        printf 'No native readiness receipt for Watch fixture %s\n' "$fixture" >&2
        exit 1
    fi
    cp "$receipt" "$output/captures/$fixture.json"
    xcrun simctl io "$device" screenshot "$output/captures/$fixture.png"
done < "$output/fixture-names.txt"
python3 - "$output/selection.json" "$source_sha" "$device" "$(xcodebuild -version)" "$app/StrapWatch" "$status_bar_override_succeeded" > "$output/captures/environment.json" <<'PY'
import hashlib, json, pathlib, sys
selection = json.load(open(sys.argv[1]))
binary = pathlib.Path(sys.argv[5])
binary_files = [binary, binary.with_name(binary.name + ".debug.dylib")]
print(json.dumps({
    "source_sha": sys.argv[2], "simulator_udid": sys.argv[3], "xcode": sys.argv[4],
    "binary_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in binary_files if p.is_file()},
    "device": selection["device_type"], "runtime": selection["runtime"], "profile": selection["profile"],
    "mode": "debug-simulator-shared-production-presentation",
    "appearance": "dark", "locale": "en_US", "timezone": "UTC", "sample": True,
    "status_bar_override_succeeded": sys.argv[6] == "true",
}, indent=2))
PY
python3 tools/visual_regression/verify_watch_captures.py \
    --captures "$output/captures" --source-sha "$source_sha" --report "$output/report.json"
