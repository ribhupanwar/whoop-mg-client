"""Unified reader for session.py and Windows Bridge JSONL captures.

Two capture formats are supported:

* Legacy ``session.py``: each line is ``{"frame": {..., "inner": "<hex>"}}``
  where ``inner`` is the *raw inner payload* (no 0xAA envelope header).
* Windows Bridge: each notification is logged twice, once as
  ``{"chunk": "<hex of full framed bytes>"}`` and once as
  ``{"frame": "<hex of full framed bytes>"}`` (or a parsed dict). The chunk
  and frame entries describe the *same* frame, so a naive reader double
  counts.

``iter_inner_frames`` yields each decoded inner payload exactly once, using an
independent :class:`FrameReassembler` per BLE characteristic (keyed by the
notification ``uuid``) so interleaved characteristics never shred each other,
and de-duplicating by ``(uuid, inner_hex)`` so the chunk/frame pair is not
ingested twice.
"""

import json
from typing import Dict, Iterator

from whoop.framing import GEN5_PROFILE, FrameReassembler


def read_capture(path: str) -> Iterator[Dict]:
    """Yield each non-blank JSON object in *path*, skipping malformed lines."""
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            yield obj


def iter_inner_frames(path: str) -> Iterator[bytes]:
    """Yield decoded inner payloads once, with per-characteristic reassembly.

    * Windows Bridge ``chunk`` / string ``frame`` entries are full framed
      bytes and are fed through a per-uuid :class:`FrameReassembler`.
    * Legacy ``frame`` dict entries carry the inner payload directly and are
      yielded as-is (they have no 0xAA envelope to reassemble).
    * A ``(uuid, inner_hex)`` seen-set prevents the Windows Bridge chunk/frame
      pair from being counted twice.
    """
    reassemblers: Dict[str, FrameReassembler] = {}
    seen: set[str] = set()

    for obj in read_capture(path):
        uuid = str(obj.get("uuid", "default")).lower()

        chunk = obj.get("chunk")
        if isinstance(chunk, str):
            reasm = reassemblers.setdefault(uuid, FrameReassembler(GEN5_PROFILE))
            for inner in reasm.feed(bytes.fromhex(chunk)):
                key = inner.hex()
                if key in seen:
                    continue
                seen.add(key)
                yield inner
            continue

        frame = obj.get("frame")
        if isinstance(frame, str):
            reasm = reassemblers.setdefault(uuid, FrameReassembler(GEN5_PROFILE))
            for inner in reasm.feed(bytes.fromhex(frame)):
                key = inner.hex()
                if key in seen:
                    continue
                seen.add(key)
                yield inner
            continue

        if isinstance(frame, dict):
            inner_hex = frame.get("inner")
            if not isinstance(inner_hex, str) or not inner_hex:
                continue
            key = inner_hex
            if key in seen:
                continue
            seen.add(key)
            yield bytes.fromhex(inner_hex)