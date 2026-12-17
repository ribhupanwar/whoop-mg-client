#!/usr/bin/env bash
# Run production V1, V16 shadow and every V2 ablation over one local STRAP sleep export.
# Mirrors tools/replay_sleep_export.sh; also compiles SleepStagerReplay.swift.
# Run with: bash tools/replay_staging_v2.sh <export.csv> <output-dir> [deep=MIN light=MIN rem=MIN wake=MIN] [prior=/abs/earlier-sensor.csv ...]
set -euo pipefail
if [[ $# -lt 2 ]]; then
    echo "Usage: TZ=<capture timezone> bash $0 /absolute/path/to/sleep-export.csv /absolute/output-dir [deep=MIN light=MIN rem=MIN wake=MIN] [prior=/abs/earlier-sensor.csv ...]" >&2
    exit 2
fi
capture="$(cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")"
output="$2"
shift 2
cd "$(dirname -- "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

# Unchanged Foundation-only slices, exactly as tools/replay_sleep_export.sh builds them.
sed '/^struct StressSplit:/,$d' ios/Strap/Analysis/AnalysisTypes.swift > "$scratch/AnalysisTypes.swift"
extract_type() {
    sed -n "/^$1 {/,/^}/p" "$2"
}
{
    extract_type 'enum Sex: String, Codable, Equatable, CaseIterable, Identifiable' ios/Shared/ActivityKind.swift
    extract_type 'struct LiveSample: Codable, Equatable, Identifiable' ios/Strap/Band/BandLink.swift
    extract_type 'enum WristContactState: String, Equatable, Codable, CaseIterable' ios/Strap/Band/BandHardwareEventDecoder.swift
} > "$scratch/SupportingTypes.swift"
# Match the current main offline replay harness: retain the Foundation-only
# merged() helper, not the archive replay I/O / SQLite dependencies.
{
    sed '/^    static func decodeLine/,$d' ios/Strap/Band/HistoricalCaptureRecovery.swift
    printf '}\n'
} > "$scratch/HistoricalCaptureRecovery.swift"
cp tools/replay_staging_v2.swift "$scratch/main.swift"
"${SWIFTC:-swiftc}" -O -module-cache-path "$scratch/modules" \
    ios/Strap/Protocol/{V18Record,Gen5Frame,BandChecksums}.swift \
    ios/Strap/Analysis/{Hrv,SleepDetect,SleepStager,SleepStagerReplay,SleepStagerPersonalization}.swift \
    "$scratch/"*.swift -o "$scratch/replay"
"$scratch/replay" "$capture" "$output" "$@"
