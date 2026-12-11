"""Corpus-wide check of the undecoded V18 byte ranges."""
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from whoop.revision_verification import CaptureReplay  # noqa: E402

roots = sys.argv[1:]
focus = [13, 24, 26, 27, 32, 52, 53, 54, 56, 57, 58, 59, 60,
         74, 75, 76, 80, 90, 95, 96, 97, 98, 99, 102, 103, 104, 109, 110, 111]
counts = {offset: Counter() for offset in focus}
total = 0
files = []
for root in roots:
    base = Path(root)
    files.extend(sorted(base.rglob("*.jsonl")) if base.is_dir() else [base])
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
        for offset in focus:
            counts[offset][inner[offset]] += 1

print(f"files={len(files)} v18Frames={total}")
for offset in focus:
    counter = counts[offset]
    distinct = len(counter)
    top = counter.most_common(4)
    zero = counter.get(0, 0)
    print(f"{offset:>4} distinct={distinct:>3} zeroFrac={zero / total:.4f} top={top}")
