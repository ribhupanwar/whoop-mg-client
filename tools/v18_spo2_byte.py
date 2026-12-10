"""Value distribution of the V18 SpO2 candidate byte (inner 74) corpus-wide."""
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from whoop.revision_verification import CaptureReplay  # noqa: E402

roots = sys.argv[1:]
files = []
for root in roots:
    base = Path(root)
    files.extend(sorted(base.rglob("*.jsonl")) if base.is_dir() else [base])

values = Counter()
kinds = Counter()
total = 0
usable = 0
for path in files:
    if not path.is_file() or path.stat().st_size == 0:
        continue
    replay = CaptureReplay()
    try:
        replay.ingest_file(path)
    except OSError:
        continue
    for frame in replay.frames:
        inner = frame.inner
        if len(inner) != 112 or inner[0] != 0x2F or inner[1] != 18:
            continue
        total += 1
        raw = inner[74]
        if raw:
            values[raw] += 1
        # Mirrors V18Decoder.spo2Candidate in ios/Strap/Protocol/V18Record.swift.
        if raw == 0:
            kind = "absent"
        elif 70 <= raw <= 100:
            kind = "pct"
            usable += 1
        elif raw & 0x80:
            kind = "saturated"
        else:
            kind = "diagnostic"
        kinds[kind] += 1

print(f"v18Frames={total}")
print(f"nonzeroBytes={sum(values.values())} distinctNonzero={len(values)}")
print(f"usablePercentageValues={usable}")
print(f"kinds={dict(kinds)}")
print("top nonzero values:", values.most_common(20))
print("nonzero values inside 70..100:", sorted(v for v in values if 70 <= v <= 100))
