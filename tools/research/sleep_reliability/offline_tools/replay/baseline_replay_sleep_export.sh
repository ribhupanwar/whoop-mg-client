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
cp tools/replay_sleep_export.swift "$scratch/main.swift"
"${SWIFTC:-swiftc}" -O -module-cache-path "$scratch/modules" \
    ios/Strap/Protocol/{V18Record,Gen5Frame,BandChecksums}.swift \
    ios/Strap/Band/HistoricalCaptureRecovery.swift \
    ios/Strap/Analysis/{Hrv,SleepDetect,SleepStager}.swift \
    "$scratch/"*.swift -o "$scratch/replay"
"$scratch/replay" "$capture"
