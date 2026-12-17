#!/usr/bin/env python3
"""Select unchanged Foundation source, recording every slice and original hash."""
import hashlib
import re

REFERENCE_COMMIT = "5ef3e32d442843d3a469af88110c03565fad90c8"
INTEGRATION_BASE = "8d226f5c7a53ac6d262edb821a5755a4a39b8e09"
FULL_SOURCES = {
    "V18Record.swift": "ios/Strap/Protocol/V18Record.swift",
    "Gen5Frame.swift": "ios/Strap/Protocol/Gen5Frame.swift",
    "BandChecksums.swift": "ios/Strap/Protocol/BandChecksums.swift",
    "Hrv.swift": "ios/Strap/Analysis/Hrv.swift",
    "SleepDetect.swift": "ios/Strap/Analysis/SleepDetect.swift",
    "SleepStager.swift": "ios/Strap/Analysis/SleepStager.swift",
}
OPTIONAL_STAGING = {
    "SleepStagerPersonalization.swift": "ios/Strap/Analysis/SleepStagerPersonalization.swift",
    "SleepStagerReplay.swift": "ios/Strap/Analysis/SleepStagerReplay.swift",
}
TEST_FILES = [
    "SleepBathroomBreakMergingTests.swift",
    "SleepDetectInvalidMotionTests.swift",
    "SleepEarlyEveningAndWakeGapRegressionTests.swift",
]


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def collect(read, exists):
    """read(path)->bytes; exists(path)->bool. Never change an algorithm body."""
    selected = {}
    metadata = {}

    def add(name, path, start=0, stop=None, suffix=b"", description="complete file"):
        original = read(path)
        lines = original.splitlines(keepends=True)
        final = len(lines) if stop is None else stop
        data = b"".join(lines[start:final]) + suffix
        selected[name] = data
        metadata[name] = {
            "original_path": path,
            "original_sha256": sha256(original),
            "first_line": start + 1,
            "last_line": final,
            "selection": description,
            "appended_suffix": suffix.decode(),
            "compiled_sha256": sha256(data),
        }

    for name, path in FULL_SOURCES.items():
        add(name, path)
    for name, path in OPTIONAL_STAGING.items():
        if exists(path):
            add(name, path)

    path = "ios/Strap/Analysis/AnalysisTypes.swift"
    lines = read(path).splitlines(keepends=True)
    stop = next(i for i, line in enumerate(lines) if line.startswith(b"struct StressSplit:"))
    add("AnalysisTypes.swift", path, stop=stop,
        description="unchanged Foundation prefix before struct StressSplit")

    path = "ios/Strap/Band/HistoricalCaptureRecovery.swift"
    lines = read(path).splitlines(keepends=True)
    stop = next(i for i, line in enumerate(lines) if line.startswith(b"    static func decodeLine"))
    add("HistoricalCaptureRecovery.swift", path, stop=stop, suffix=b"}\n",
        description="unchanged prefix including merged(); only enclosing enum closing brace appended")

    for name, path, declaration in [
        ("Sex.swift", "ios/Shared/ActivityKind.swift",
         "enum Sex: String, Codable, Equatable, CaseIterable, Identifiable"),
        ("LiveSample.swift", "ios/Strap/Band/BandLink.swift",
         "struct LiveSample: Codable, Equatable, Identifiable"),
        ("WristContactState.swift", "ios/Strap/Band/BandHardwareEventDecoder.swift",
         "enum WristContactState: String, Equatable, Codable, CaseIterable"),
    ]:
        original = read(path)
        pattern = rb"(?m)^" + re.escape(declaration.encode()) + rb" \{\n[\s\S]*?^\}\n"
        matches = list(re.finditer(pattern, original))
        if len(matches) != 1:
            raise ValueError(f"Expected exactly one unchanged type {declaration} in {path}")
        match = matches[0]
        start = original[:match.start()].count(b"\n")
        stop = start + match.group().count(b"\n")
        # Foundation imports are file scoped. The original combined helper file
        # imported nothing; these exact same type declarations need no extra import.
        add(name, path, start=start, stop=stop, description="unchanged complete type declaration")
    return selected, metadata
