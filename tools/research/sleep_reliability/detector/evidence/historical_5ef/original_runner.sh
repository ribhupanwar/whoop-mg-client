#!/usr/bin/env bash
# Executes a proposed regression against unchanged production detector source.
# The audited reference is expected to return exit 1 for the fragment-entry test.
set -euo pipefail

mode="${1:-reference}"
suite="${2:-fixture}"
case "$mode" in reference|candidate) ;; *) echo "mode must be reference or candidate" >&2; exit 2 ;; esac
case "$suite" in fixture|existing) ;; *) echo "suite must be fixture or existing" >&2; exit 2 ;; esac

audit_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
repo_root="$(cd -- "$audit_dir/../../.." && pwd)"
cd "$repo_root"
build_dir="$(mktemp -d)"
trap 'rm -rf -- "$build_dir"' EXIT

# Same unchanged Foundation-only source slices as tools/replay_staging_v2.sh.
sed '/^struct StressSplit:/,$d' ios/Strap/Analysis/AnalysisTypes.swift > "$build_dir/AnalysisTypes.swift"
extract_type() {
    sed -n "/^$1 {/,/^}/p" "$2"
}
{
    extract_type 'enum Sex: String, Codable, Equatable, CaseIterable, Identifiable' ios/Shared/ActivityKind.swift
    extract_type 'struct LiveSample: Codable, Equatable, Identifiable' ios/Strap/Band/BandLink.swift
    extract_type 'enum WristContactState: String, Equatable, Codable, CaseIterable' ios/Strap/Band/BandHardwareEventDecoder.swift
} > "$build_dir/SupportingTypes.swift"
# The detector calls only the real merged() helper. Exclude unrelated archive
# replay I/O, whose HistoryDatabase and Darwin autoreleasepool dependencies are
# outside this Linux test. Preserve the source prefix/method byte-for-byte and
# add only the enclosing enum's closing brace.
{
    sed '/^    static func decodeLine/,$d' ios/Strap/Band/HistoricalCaptureRecovery.swift
    printf '}\n'
} > "$build_dir/HistoricalCaptureRecovery.swift"
cp "$audit_dir/main.swift" "$build_dir/main.swift"
detector_source="ios/Strap/Analysis/SleepDetect.swift"
if [[ "$mode" == candidate ]]; then
    cp "$detector_source" "$build_dir/SleepDetect.swift"
    patch --batch --forward "$build_dir/SleepDetect.swift" "$audit_dir/fragment_entry_candidate.patch"
    detector_source="$build_dir/SleepDetect.swift"
fi
if [[ "$suite" == existing ]]; then
    python3 "$audit_dir/prepare_existing_tests.py" "$repo_root" "$build_dir"
    # An existing bathroom test checks downstream V1 staging too. Pin those
    # unchanged dependencies to the audited commit so concurrent stager edits
    # cannot contaminate this detector-only before/after experiment.
    dependency_ref="${DEPENDENCY_REF:-5ef3e32d442843d3a469af88110c03565fad90c8}"
    git show "$dependency_ref:ios/Strap/Analysis/SleepStager.swift" > "$build_dir/Existing_SleepStagerSource.swift"
    git show "$dependency_ref:ios/Strap/Analysis/SleepStagerPersonalization.swift" > "$build_dir/Existing_SleepStagerPersonalizationSource.swift"
    git show "$dependency_ref:ios/Strap/Analysis/SleepStagerReplay.swift" > "$build_dir/Existing_SleepStagerReplaySource.swift"
fi
# Generated slices/tests are listed separately so a candidate SleepDetect copy
# is not compiled twice through a wildcard.
support_sources=("$build_dir/AnalysisTypes.swift" "$build_dir/SupportingTypes.swift"
                 "$build_dir/HistoricalCaptureRecovery.swift" "$build_dir/main.swift")
if [[ "$suite" == existing ]]; then
    support_sources+=("$build_dir/Existing_"*.swift)
fi
"${SWIFTC:-swiftc}" -O -module-cache-path "$build_dir/modules" \
    ios/Strap/Protocol/{V18Record,Gen5Frame,BandChecksums}.swift \
    ios/Strap/Analysis/Hrv.swift "$detector_source" \
    "$audit_dir/SleepDetectFragmentEntryReproducer.swift" \
    "${support_sources[@]}" -o "$build_dir/lifecycle-reproducer"
TZ="${TZ:-UTC}" "$build_dir/lifecycle-reproducer"
