"""Versioned, lossless, Swift-compatible columnar delta codec (SCOL0001).

Wire format (little-endian):
  - 8 bytes: magic ``b"SCOL0001"``
  - 4 bytes: ``uint32`` row count
  - 4 bytes: ``uint32`` compressed payload length
  - N bytes: RFC 1950 ``zlib``-compressed UTF-8 JSON envelope:
      ``{"v":1,"mode":"col_json","unix_d":[...],"cols":{...}}``
    or byte-exact fallback:
      ``{"v":1,"mode":"raw_b64","unix_d":[...],"payloads_b64":[...]}``

Matches ``ios/Strap/Analysis/HistoryColumnarCodec.swift`` byte-for-byte on decode
and produces identical semantic records on encode.
"""

from __future__ import annotations

import base64
import json
import struct
import zlib
from typing import Any

MAGIC = b"SCOL0001"
HEADER = struct.Struct("<8sII")
SUPPORTED_ENVELOPE_VERSION = 1


def _delta_encode_ints(vals: list[int]) -> list[int]:
    if not vals:
        return []
    out = [vals[0]]
    for i in range(1, len(vals)):
        out.append(vals[i] - vals[i - 1])
    return out


def _delta_decode_ints(deltas: list[int]) -> list[int]:
    if not deltas:
        return []
    out = [deltas[0]]
    for i in range(1, len(deltas)):
        out.append(out[-1] + deltas[i])
    return out


def encode_envelope(rows: list[tuple[int, bytes]]) -> bytes:
    """Build the uncompressed UTF-8 JSON envelope for ``rows``."""
    unix_deltas = _delta_encode_ints([u for u, _ in rows])
    try:
        objs = [json.loads(p.decode("utf-8")) for _, p in rows]
        if objs and all(isinstance(o, dict) for o in objs):
            raw_utf8 = [p.decode("utf-8") for _, p in rows]
            hdr_keys = sorted({k for o in objs for k in (o.get("header") or {}).keys()})
            top_keys = sorted({k for o in objs for k in o.keys() if k != "header"})
            cols: dict[str, Any] = {}
            for hk in hdr_keys:
                vals = [(o.get("header") or {}).get(hk) for o in objs]
                if all(isinstance(v, int) and not isinstance(v, bool) for v in vals):
                    cols["header." + hk] = {"__d__": _delta_encode_ints(vals)}
                else:
                    cols["header." + hk] = vals
            for k in top_keys:
                vals = [o.get(k) for o in objs]
                if all(isinstance(v, int) and not isinstance(v, bool) for v in vals):
                    cols[k] = {"__d__": _delta_encode_ints(vals)}
                else:
                    cols[k] = vals
            base_env = json.dumps(
                {"v": SUPPORTED_ENVELOPE_VERSION, "mode": "col_json", "unix_d": unix_deltas, "cols": cols},
                separators=(",", ":"),
                sort_keys=True,
            ).encode("utf-8")
            re_rows = decode_envelope(base_env)
            ex: dict[str, str] = {}
            for idx_r, (_, re_bytes) in enumerate(re_rows):
                if re_bytes != rows[idx_r][1]:
                    ex[str(idx_r)] = base64.b64encode(rows[idx_r][1]).decode("ascii")
            if len(ex) * 20 < len(rows):
                payload_obj: dict[str, Any] = {
                    "v": SUPPORTED_ENVELOPE_VERSION,
                    "mode": "col_json",
                    "unix_d": unix_deltas,
                    "cols": cols,
                }
                if ex:
                    payload_obj["ex"] = ex
                return json.dumps(payload_obj, separators=(",", ":"), sort_keys=True).encode("utf-8")
    except Exception:
        pass

    return json.dumps(
        {
            "v": SUPPORTED_ENVELOPE_VERSION,
            "mode": "raw_b64",
            "unix_d": unix_deltas,
            "payloads_b64": [base64.b64encode(p).decode("ascii") for _, p in rows],
        },
        separators=(",", ":"),
        sort_keys=True,
    ).encode("utf-8")


def decode_envelope(envelope_bytes: bytes) -> list[tuple[int, bytes]]:
    env = json.loads(envelope_bytes.decode("utf-8"))
    if not isinstance(env, dict) or env.get("v") != SUPPORTED_ENVELOPE_VERSION:
        raise ValueError(f"unsupported columnar envelope version: {env.get('v') if isinstance(env, dict) else None}")
    unix_vals = _delta_decode_ints(env["unix_d"])
    mode = env.get("mode")
    if mode == "raw_b64":
        payloads = env["payloads_b64"]
        if len(payloads) != len(unix_vals):
            raise ValueError("unix_d and payloads_b64 length mismatch")
        return [(unix_vals[i], base64.b64decode(b)) for i, b in enumerate(payloads)]

    if mode != "col_json":
        raise ValueError(f"unsupported columnar mode: {mode!r}")

    cols = env["cols"]
    ex = env.get("ex") or {}
    hdr_keys = sorted(k[7:] for k in cols if k.startswith("header."))
    top_keys = sorted(k for k in cols if not k.startswith("header."))

    def _dec_col(name: str) -> list[Any]:
        c = cols[name]
        if isinstance(c, dict) and "__d__" in c:
            return _delta_decode_ints(c["__d__"])
        return c

    hmap = {hk: _dec_col("header." + hk) for hk in hdr_keys}
    tmap = {k: _dec_col(k) for k in top_keys}
    for name, arr in list(hmap.items()) + list(tmap.items()):
        if len(arr) != len(unix_vals):
            raise ValueError(f"column length mismatch for {name}")

    rows: list[tuple[int, bytes]] = []
    for i, u in enumerate(unix_vals):
        ov = ex.get(str(i))
        if ov is not None:
            rows.append((u, base64.b64decode(ov)))
            continue
        obj: dict[str, Any] = {}
        if hdr_keys:
            obj["header"] = {hk: hmap[hk][i] for hk in hdr_keys if hmap[hk][i] is not None}
        for k in top_keys:
            v = tmap[k][i]
            if v is not None:
                obj[k] = v
        rows.append((u, json.dumps(obj, separators=(",", ":"), sort_keys=True).encode("utf-8")))
    return rows


def encode_block(rows: list[tuple[int, bytes]], *, level: int = 6) -> bytes:
    """Encode ``rows`` into a framed ``SCOL0001`` binary block."""
    if not 1 <= level <= 9:
        raise ValueError("zlib level must be in 1..9")
    env = encode_envelope(rows)
    compressed = zlib.compress(env, level)
    return HEADER.pack(MAGIC, len(rows), len(compressed)) + compressed


def decode_block(block: bytes) -> list[tuple[int, bytes]]:
    """Decode and validate a framed ``SCOL0001`` binary block."""
    if len(block) < HEADER.size:
        raise ValueError("truncated SCOL0001 header")
    magic, row_count, comp_len = HEADER.unpack_from(block, 0)
    if magic != MAGIC:
        raise ValueError(f"invalid SCOL0001 magic: {magic!r}")
    if len(block) != HEADER.size + comp_len:
        raise ValueError("SCOL0001 payload length mismatch")
    env = zlib.decompress(memoryview(block)[HEADER.size:])
    rows = decode_envelope(env)
    if len(rows) != row_count:
        raise ValueError(f"SCOL0001 row count mismatch: {len(rows)} != {row_count}")
    return rows
