import json
import os
import tempfile

from tools.capture_reader import iter_inner_frames, read_capture
from whoop.framing import build_frame


def _write(rows):
    fd, path = tempfile.mkstemp(suffix=".jsonl")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row) + "\n")
    return path


def test_read_capture_both_formats():
    rows = [
        {"type": "marker", "marker": "session_start"},
        {"type": "chunk", "chunk": "aa0104000100000000000000"},
        {"frame": {"packet_type": 36, "inner": "2401020100000000"}},
    ]
    path = _write(rows)
    try:
        objs = list(read_capture(path))
        assert len(objs) == 3
    finally:
        os.remove(path)


def test_legacy_frame_dict_yields_inner():
    inner = bytes([0x2F, 18, 128]) + b"\x00" * 109
    rows = [{"frame": {"packet_type": 0x2F, "inner": inner.hex()}}]
    path = _write(rows)
    try:
        out = list(iter_inner_frames(path))
        assert out == [inner]
    finally:
        os.remove(path)


def test_windows_bridge_chunk_yields_inner():
    inner = bytes([0x2F, 18, 128]) + b"\x00" * 109
    frame = build_frame(inner)
    rows = [{"type": "chunk", "uuid": "fd4b0003", "chunk": frame.hex()}]
    path = _write(rows)
    try:
        out = list(iter_inner_frames(path))
        assert out == [inner]
    finally:
        os.remove(path)


def test_windows_bridge_chunk_and_frame_not_double_counted():
    inner = bytes([0x2F, 18, 128]) + b"\x00" * 109
    frame = build_frame(inner)
    rows = [
        {"type": "chunk", "uuid": "fd4b0003", "chunk": frame.hex()},
        {"type": "frame", "uuid": "fd4b0003", "frame": frame.hex()},
    ]
    path = _write(rows)
    try:
        out = list(iter_inner_frames(path))
        assert out == [inner]  # exactly once despite two log entries
    finally:
        os.remove(path)


def test_interleaved_characteristics_independent_reassembly():
    inner1 = bytes([0x2F, 18, 128]) + b"\x01" * 109
    inner2 = bytes([0x2F, 18, 128]) + b"\x02" * 109
    f1 = build_frame(inner1)
    f2 = build_frame(inner2)
    chunks1 = [f1[i : i + 20] for i in range(0, len(f1), 20)]
    chunks2 = [f2[i : i + 20] for i in range(0, len(f2), 20)]
    rows = []
    for i in range(max(len(chunks1), len(chunks2))):
        if i < len(chunks1):
            rows.append({"type": "chunk", "uuid": "char-a", "chunk": chunks1[i].hex()})
        if i < len(chunks2):
            rows.append({"type": "chunk", "uuid": "char-b", "chunk": chunks2[i].hex()})
    path = _write(rows)
    try:
        out = list(iter_inner_frames(path))
        assert inner1 in out and inner2 in out
        assert len(out) == 2
    finally:
        os.remove(path)


def test_corrupt_crc_not_yielded():
    inner = bytes([0x2F, 18, 128]) + b"\x00" * 109
    frame = bytearray(build_frame(inner))
    frame[-1] ^= 0xFF
    rows = [{"type": "chunk", "uuid": "fd4b0003", "chunk": bytes(frame).hex()}]
    path = _write(rows)
    try:
        out = list(iter_inner_frames(path))
        assert out == []
    finally:
        os.remove(path)