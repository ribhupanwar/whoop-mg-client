#!/usr/bin/env bash
# Run the production Swift detector and stager against a local STRAP sensor export.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: TZ=<capture timezone> $0 /absolute/path/to/sleep-export.csv" >&2
    exit 2
fi
capture="$(cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")"
cd "$(dirname -- "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

# These slices are the unchanged Foundation-only definitions used by the
# detector. The remainder of their files depends on iOS app code.
sed '/^struct StressSplit:/,$d' ios/Strap/Analysis/AnalysisTypes.swift > "$scratch/AnalysisTypes.swift"
extract_type() {
    sed -n "/^$1 {/,/^}/p" "$2"
}
{
    extract_type 'enum Sex: String, Codable, Equatable, CaseIterable, Identifiable' ios/Shared/ActivityKind.swift
    extract_type 'struct LiveSample: Codable, Equatable, Identifiable' ios/Strap/Band/BandLink.swift
    extract_type 'enum WristContactState: String, Equatable, Codable, CaseIterable' ios/Strap/Band/BandHardwareEventDecoder.swift
} > "$scratch/SupportingTypes.swift"
# The detector needs the real merged() helper, not archive replay I/O and its
# app/SQLite dependencies. Preserve this Foundation prefix unchanged and close
# its enclosing enum, as in the standalone detector regression harness.
{
    sed '/^    static func decodeLine/,$d' ios/Strap/Band/HistoricalCaptureRecovery.swift
    printf '}\n'
} > "$scratch/HistoricalCaptureRecovery.swift"

# Shadow-capable revisions add these dependencies; main may not contain them.
staging_sources=(ios/Strap/Analysis/SleepStager.swift)
for source in ios/Strap/Analysis/SleepStagerPersonalization.swift ios/Strap/Analysis/SleepStagerReplay.swift; do
    if [[ -f "$source" ]]; then
        staging_sources+=("$source")
    fi
done
cp tools/replay_sleep_export.swift "$scratch/main.swift"
"${SWIFTC:-swiftc}" -O -module-cache-path "$scratch/modules" \
    ios/Strap/Protocol/{V18Record,Gen5Frame,BandChecksums}.swift \
    ios/Strap/Analysis/{Hrv,SleepDetect}.swift \
    "${staging_sources[@]}" \
    "$scratch/"*.swift -o "$scratch/replay"
"$scratch/replay" "$capture"
