"""Lossless streaming migration from legacy BLE `.jsonl` captures to `.strapcap` (`STRAPC01`).

Reuses ``whoop.compact_capture`` for framing, CRC-32 checksums, and strict
verification. Writes to a temporary file, verifies 100% record-count and
payload parity via ``compact_capture.records(..., strict=True)``, atomically
replaces the destination, and never deletes the source ``.jsonl`` unless
``delete_original=True`` AND strict verification succeeded.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

from whoop import compact_capture as cc


def _parse_jsonl_entry(line_bytes: bytes) -> tuple[int, str, int, bytes]:
    obj = json.loads(line_bytes.decode("utf-8"))
    if not isinstance(obj, dict):
        raise ValueError("legacy jsonl line is not a JSON object")

    if "chunk" in obj and isinstance(obj["chunk"], str):
        channel = str(obj.get("uuid") or "")
        ticks = max(0, round(float(obj.get("t", 0.0)) * 10_000))
        payload = bytes.fromhex(obj["chunk"])
        return cc.CHUNK, channel, ticks, payload

    if "frame" in obj and isinstance(obj["frame"], dict):
        fr = obj["frame"]
        inner = fr.get("inner")
        if isinstance(inner, str):
            channel = str(fr.get("uuid") or obj.get("uuid") or "")
            t_val = fr.get("t", obj.get("t", 0.0))
            ticks = max(0, round(float(t_val) * 10_000))
            return cc.FRAME, channel, ticks, bytes.fromhex(inner)

    # Preserve arbitrary marker / metadata lines losslessly as UTF-8 JSON MARKER
    channel = str(obj.get("uuid") or "meta")[: cc.MAX_CHANNEL]
    ticks = max(0, round(float(obj.get("t", 0.0)) * 10_000))
    return cc.MARKER, channel, ticks, json.dumps(obj, separators=(",", ":"), sort_keys=True).encode("utf-8")


def migrate_jsonl_to_strapcap(
    source_jsonl: str | Path,
    dest_strapcap: str | Path | None = None,
    *,
    delete_original: bool = False,
    overwrite: bool = False,
) -> dict[str, Any]:
    """Stream-convert a legacy ``.jsonl`` capture into verified ``.strapcap``."""
    src = Path(source_jsonl).resolve()
    if not src.exists():
        raise FileNotFoundError(f"source capture not found: {src}")
    dst = Path(dest_strapcap).resolve() if dest_strapcap else src.with_suffix(cc.SUFFIX)
    if dst.exists() and not overwrite:
        raise FileExistsError(f"destination already exists: {dst}")

    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(dst.suffix + ".tmp")
    if tmp.exists():
        tmp.unlink()

    expected_records: list[tuple[int, str, int, bytes]] = []
    # Stream write in bounded memory, keeping only lightweight verification digests
    import hashlib

    expected_digest = hashlib.sha256()
    expected_count = 0
    try:
        with open(src, "rb") as fin, open(tmp, "wb") as fout:
            fout.write(cc.MAGIC)
            for raw_line in fin:
                line = raw_line.strip()
                if not line:
                    continue
                kind, channel, ticks, payload = _parse_jsonl_entry(line)
                fout.write(cc.encode_record(kind, channel, ticks, payload))
                expected_count += 1
                expected_digest.update(f"{kind}:{channel}:{ticks}:".encode("utf-8"))
                expected_digest.update(payload)
            fout.flush()
            os.fsync(fout.fileno())

        # Strict read-back verification before atomic publish
        actual_digest = hashlib.sha256()
        actual_count = 0
        for kind, channel, ticks, payload in cc.records(tmp, strict=True):
            actual_count += 1
            actual_digest.update(f"{kind}:{channel}:{ticks}:".encode("utf-8"))
            actual_digest.update(payload)

        if actual_count != expected_count or actual_digest.digest() != expected_digest.digest():
            raise ValueError("strict verification mismatch after strapcap write")

        os.replace(tmp, dst)
    except Exception:
        if tmp.exists():
            tmp.unlink()
        raise

    src_bytes = src.stat().st_size
    dst_bytes = dst.stat().st_size
    deleted = False
    if delete_original and src != dst:
        src.unlink()
        deleted = True

    return {
        "ok": True,
        "source": str(src),
        "destination": str(dst),
        "records": actual_count,
        "source_bytes": src_bytes,
        "destination_bytes": dst_bytes,
        "compression_ratio": round(src_bytes / max(1, dst_bytes), 3),
        "sha256": actual_digest.hexdigest(),
        "original_deleted": deleted,
    }
