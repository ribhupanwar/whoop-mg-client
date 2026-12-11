"""Read-only corpus-wide census of every exact V18 inner byte.

Only complete raw-wire CRC-verified records qualify. Counts are retained
occurrences after per-file mirror suppression, not unique physical samples.
No field meaning, padding contract, sensor calibration, or scoring decision
can be established from a constant byte or a correlation alone.
"""
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from whoop.revision_verification import CaptureReplay  # noqa: E402

AUXILIARY_OFFSETS = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)
V18_OFFSETS = tuple(range(112))


def census(roots):
    counts = {offset: Counter() for offset in V18_OFFSETS}
    provenance = Counter()
    files = set()
    for root in roots:
        base = Path(root)
        if base.is_dir():
            candidates = (p for p in base.rglob("*")
                          if p.suffix.lower() in (".jsonl", ".strapcap"))
        else:
            candidates = (base,)
        for path in candidates:
            if path.is_file() and path.suffix.lower() in (".jsonl", ".strapcap"):
                files.add(path.resolve())
    for path in sorted(files):
        if path.stat().st_size == 0:
            continue
        replay = CaptureReplay()
        try:
            replay.ingest_file(path)
        except (OSError, ValueError):
            provenance["read_errors"] += 1
            continue
        provenance["files_read"] += 1
        provenance["mirrors_suppressed"] += replay.mirrored_frames
        provenance["bad_frames"] += replay.bad_frames()
        provenance["dropped_bytes"] += replay.dropped_bytes()
        provenance["corrupt_lines"] += replay.corrupt_lines
        provenance["bad_hex_lines"] += replay.bad_hex_lines
        for frame in replay.frames:
            inner = frame.inner
            if len(inner) != 112 or inner[:2] != b"\x2f\x12":
                continue
            if frame.synthetic:
                provenance["synthetic"] += 1
            elif not frame.crc_validated:
                provenance["crc_rejected"] += 1
            elif not frame.crc_verified:
                provenance["asserted_only"] += 1
            else:
                provenance["wire_crc_verified"] += 1
                for offset, byte in enumerate(inner):
                    counts[offset][byte] += 1
    return counts, provenance


def main(argv=None):
    roots = sys.argv[1:] if argv is None else argv
    if not roots:
        print("Usage: python tools/v18_corpus_bytes.py <capture file or directory> [...]",
              file=sys.stderr)
        return 2
    counts, provenance = census(roots)
    total = provenance["wire_crc_verified"]
    print("V18 occurrence provenance:", dict(provenance))
    for offset, counter in counts.items():
        zero_fraction = f"{counter[0] / total:.4f}" if total else "unobserved"
        label = "auxiliary" if offset in AUXILIARY_OFFSETS else ""
        print(f"{offset:>4} wire={offset + 8:>3} distinct={len(counter):>3} "
              f"zeroFrac={zero_fraction} {label}")
    return 0 if total and not provenance["read_errors"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
