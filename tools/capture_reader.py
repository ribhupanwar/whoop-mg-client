"""Read legacy inner-payload records and Windows Bridge notification captures.

The bridge writes a notification chunk followed by its parsed frame records
with the same timestamp and characteristic (and possibly decoded diagnostics).
Only suppress the second representation of that notification. Identical bytes
in separate notifications or characteristics are distinct observations.
"""

import json
from collections import Counter
from pathlib import Path
from typing import Dict, Iterator

from whoop import compact_capture
from whoop.framing import GEN5_PROFILE, FrameReassembler, parse_frame


def read_capture(path: str) -> Iterator[Dict]:
    """Yield record dictionaries for either archive format."""
    if Path(path).suffix.lower() == compact_capture.SUFFIX:
        for kind, channel, ticks, payload in compact_capture.records(path):
            meta = {"uuid": channel, "t": ticks / 10_000}
            if kind == compact_capture.CHUNK:
                yield {**meta, "chunk": payload}
            elif kind == compact_capture.FRAME:
                yield {"frame": {**meta, "inner": payload}}
            elif kind == compact_capture.MARKER:
                try:
                    marker = json.loads(payload)
                except (ValueError, UnicodeError):
                    continue
                if isinstance(marker, dict):
                    yield marker
        return
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            try:
                obj = json.loads(line)
            except (json.JSONDecodeError, ValueError):
                continue
            if isinstance(obj, dict):
                yield obj


def _bytes(value):
    if isinstance(value, bytes):
        return value
    if not isinstance(value, str):
        return None
    try:
        return bytes.fromhex(value)
    except ValueError:
        return None


def _uuid(obj, frame=None):
    nested = frame if isinstance(frame, dict) else {}
    return str(nested.get("uuid") or obj.get("uuid") or "default").lower()


def _non_protocol_channel(uuid, char):
    return (uuid.startswith("00002a37") or uuid == "2a37"
            or uuid.startswith("fd4b0007")
            or char in ("2a37_hr", "fd4b0007_memfault"))


def iter_inner_frames(path: str) -> Iterator[bytes]:
    """Reassemble chunks per characteristic; pair only adjacent bridge mirrors.

    A counter for the most recent notification is bounded by that notification,
    not by capture length. A new chunk expires the previous mirror candidates.
    Complete frame envelopes are parsed separately from partial chunk buffers.
    Legacy dictionaries are raw inner payloads, not framed bytes.
    """
    reassemblers: Dict[str, FrameReassembler] = {}
    mirror_uuid = None
    mirror_time = None
    mirrors = Counter()

    for obj in read_capture(path):
        kind = obj.get("type")
        if kind == "command_tx":
            continue
        chunk = obj.get("chunk")
        if isinstance(chunk, (str, bytes)):
            uuid = _uuid(obj)
            mirror_uuid = uuid
            mirror_time = obj.get("t")
            mirrors.clear()
            if _non_protocol_channel(uuid, obj.get("char")):
                continue
            data = _bytes(chunk)
            if data is None:
                # Unknown bytes cannot safely connect the partial frame across
                # a corrupt line; discard only this characteristic's buffer.
                reassemblers.pop(uuid, None)
                continue
            reasm = reassemblers.get(uuid)
            if reasm is None:
                reasm = FrameReassembler(GEN5_PROFILE)
                reassemblers[uuid] = reasm
            for inner in reasm.feed(data):
                mirrors[inner] += 1
                yield inner
            continue

        frame = obj.get("frame")
        uuid = _uuid(obj, frame)
        frame_time = frame.get("t", obj.get("t")) if isinstance(frame, dict) else obj.get("t")
        char = frame.get("char", obj.get("char")) if isinstance(frame, dict) else obj.get("char")
        if _non_protocol_channel(uuid, char):
            continue
        if isinstance(frame, str):
            envelope = _bytes(frame)
            inner = parse_frame(envelope, GEN5_PROFILE) if envelope else None
        elif isinstance(frame, dict):
            inner = _bytes(frame.get("inner"))
        else:
            # Bridge decoded diagnostics may appear between frame mirrors.
            # A session marker establishes a new capture boundary.
            if kind == "marker":
                mirrors.clear()
                mirror_uuid = None
                reassemblers.clear()
            continue
        if not inner:
            continue
        if uuid == mirror_uuid and frame_time == mirror_time and mirrors[inner] > 0:
            mirrors[inner] -= 1
            if mirrors[inner] == 0:
                del mirrors[inner]
            continue
        yield inner
