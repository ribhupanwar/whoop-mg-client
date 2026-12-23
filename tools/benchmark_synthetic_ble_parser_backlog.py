"""Optional V18 parser stress benchmark, not history-sync/device validation.

Use a fresh process for each run. Peak RSS includes interpreter and imports,
frame generation, decoder setup, and streaming replay. It is not a before/after
RSS delta and is unavailable (null) when platform units are not known.
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
import time

from whoop.accuracy.replay import BlePacketReplayEngine, MAX_SEEN_TIMESTAMPS
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.records import V18

BASE_UNIX = 1_700_000_000


def peak_rss_bytes() -> int | None:
    if sys.platform not in ("darwin", "linux"):
        return None
    import resource

    max_rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return max_rss * (1024 if sys.platform == "linux" else 1)


def run(record_count: int) -> dict[str, object]:
    if not 1 <= record_count <= 0xFFFFFFFF - BASE_UNIX + 1:
        raise ValueError("record count would exceed the V18 timestamp range")
    started = time.perf_counter()
    engine = BlePacketReplayEngine()
    count = 0
    for index in range(record_count):
        payload = bytearray(112)
        payload[:3] = bytes((0x2F, V18, 0x80))
        struct.pack_into("<II", payload, 3, index, BASE_UNIX + index)
        payload[14] = 72
        frame = build_frame(bytes(payload), profile=GEN5_PROFILE)
        for offset in range(0, len(frame), 20):
            for event in engine.feed_chunk(frame[offset : offset + 20]):
                if event.record_type != "v18" or event.timestamp != BASE_UNIX + count:
                    raise RuntimeError(f"incorrect parser output at record {count}")
                count += 1
    elapsed = time.perf_counter() - started
    if count != record_count or engine.stats.dropped_bytes or engine.stats.bad_frames:
        raise RuntimeError("parser lost or corrupted generated frames")
    # Intentional inspection of the parser's two dedup structures. This is a
    # logical storage bound, not an asserted process-wide RSS budget.
    retained = min(record_count, MAX_SEEN_TIMESTAMPS)
    if len(engine._seen_timestamps) != retained or len(engine._seen_timestamps_deque) != retained:
        raise RuntimeError("parser dedup state does not match the expected bound")
    return {
        "scope": "synthetic Python V18 parser only",
        "records": count,
        "wall_seconds": elapsed,
        "records_per_second": count / elapsed,
        "retained_dedup_keys": retained,
        "peak_process_rss_bytes": peak_rss_bytes(),
        "platform": sys.platform,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--records", type=int, default=128_000)
    args = parser.parse_args()
    print(json.dumps(run(args.records), sort_keys=True))


if __name__ == "__main__":
    main()
