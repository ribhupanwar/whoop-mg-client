#!/usr/bin/env python3
"""Research-only clean-room implementation of Maverick 50.41.1.0 motion contracts.

Implements exact deterministic motion-feature equations recovered from
maverick-50.41.1.0.bin (rebased 0x49000), byte-offset disambiguation,
firmare-to-STRAP utilization mapping, PR #640 domain bridge helpers, and
offline Format-1/Format-2 capture replay verification.

Research-only: does NOT modify production BLE, Sleep, Recovery, HRV, Strain,
calories, or production activity algorithms.
"""

from __future__ import annotations

import json
import math
from pathlib import Path
import struct
from typing import Any, Sequence
import zlib

from whoop.records import decode_v18, decode_v21_with_reason, decode_v22

ACCEL_G_PER_LSB = 1.0 / 4096.0
GYRO_DPS_PER_LSB = 2000.0 / 32768.0
R18_ACCEL_WINDOW_SAMPLES = 100

# 0x000ae404 / 0x000b4074 spectral parameters
R18_SPECTRAL_SAMPLE_RATE_HZ = 25.0
R18_SPECTRAL_FFT_POINTS = 2048
R18_SPECTRAL_BIN_HZ = R18_SPECTRAL_SAMPLE_RATE_HZ / R18_SPECTRAL_FFT_POINTS
R18_SPECTRAL_BIN_CPM = R18_SPECTRAL_BIN_HZ * 60.0  # 375 / 512 = 0.732421875
R18_SPECTRAL_MIN_BIN = 12
R18_SPECTRAL_MAX_BIN = 782
R18_SPECTRAL_MAX_CPM = 573.0
R18_SPECTRAL_RATIO_GATE = 1.666
R18_SPECTRAL_LOW_FREQ_HZ = 0.6

# 0x000b2574 orientation & stillness thresholds
ORIENT_DELTA_X_G = 0.20
ORIENT_DELTA_Y_G = 0.12
STATIONARY_FLAT_X_G = 0.10
STATIONARY_FLAT_Y_G = 0.50

# 0x000afbbc SLEEPFLAG dynamic_accel thresholds
SLEEPFLAG_THRESHOLDS = (0.025, 0.03, 0.04, 0.30)
GAIT_ENUM = {0: "STILL", 1: "WALK", 2: "RUN", 255: "UNINITIALIZED"}
SLEEPFLAG_ENUM = {0: "WAKE", 1: "STILL", 2: "SLEEP", 3: "UP"}

DEFAULT_CONTRACT_PATH = (
    Path(__file__).resolve().parents[1]
    / "docs"
    / "research"
    / "maverick_5041_motion_feature_contract.json"
)


def load_motion_feature_contract(path: Path = DEFAULT_CONTRACT_PATH) -> dict[str, Any]:
    """Load the machine-readable Maverick 50.41.1.0 motion feature contract."""
    return json.loads(path.read_text(encoding="utf-8"))


def _axis_summary(values: Sequence[float]) -> dict[str, float]:
    """Match firmware helper 0x000a0fdc: (min, max, range, mean)."""
    lo = min(values)
    hi = max(values)
    return {
        "min": lo,
        "max": hi,
        "range": hi - lo,
        "mean": math.fsum(values) / len(values),
    }


def compute_r18_accel_stats(
    samples_xyz_raw: Sequence[tuple[int, int, int]],
    *,
    pad_to: int = R18_ACCEL_WINDOW_SAMPLES,
    scale_g_per_lsb: float = ACCEL_G_PER_LSB,
) -> dict[str, Any]:
    """Reproduce firmware 0x000a221c..0x000a2430 & 0x000a308e accel stats.

    - Reads up to ``pad_to`` (100) samples, repeating the final sample when
      fewer than ``pad_to`` samples exist (last-sample hold at accel_count - 1).
    - ``dynamic_accel_g`` is ``max_{i=1..N-1} |mag[i] - mag[i-1]|`` in g
      (maximum adjacent vector-magnitude jerk/delta, NOT variance or RMS).
    - ``gravity_g`` is ``(mean(x), mean(y), mean(z))`` in g over the padded block.
    """
    if not samples_xyz_raw:
        raise ValueError("samples_xyz_raw must contain at least one (x, y, z) sample")
    if pad_to < 2:
        raise ValueError("pad_to must be >= 2")

    count = len(samples_xyz_raw)
    padded_g: list[tuple[float, float, float]] = []
    mags: list[float] = []
    for i in range(pad_to):
        idx = i if i < count else count - 1
        rx, ry, rz = samples_xyz_raw[idx]
        xg = rx * scale_g_per_lsb
        yg = ry * scale_g_per_lsb
        zg = rz * scale_g_per_lsb
        padded_g.append((xg, yg, zg))
        mags.append(math.sqrt(xg * xg + yg * yg + zg * zg))

    max_adj_delta = 0.0
    for i in range(1, pad_to):
        delta = abs(mags[i] - mags[i - 1])
        if delta > max_adj_delta:
            max_adj_delta = delta

    xs = [p[0] for p in padded_g]
    ys = [p[1] for p in padded_g]
    zs = [p[2] for p in padded_g]
    x_stats = _axis_summary(xs)
    y_stats = _axis_summary(ys)
    z_stats = _axis_summary(zs)
    mag_stats = _axis_summary(mags)

    return {
        "input_sample_count": count,
        "padded_sample_count": pad_to,
        "dynamic_accel_g": max_adj_delta,
        "gravity_g": (x_stats["mean"], y_stats["mean"], z_stats["mean"]),
        "x": x_stats,
        "y": y_stats,
        "z": z_stats,
        "magnitude": mag_stats,
    }


def compute_orientation_stillness_indicators(
    gravity_g: tuple[float, float, float],
    prev_gravity_g: tuple[float, float, float] | None = None,
) -> dict[str, Any]:
    """Reproduce internal orientation/stationary predicates from 0x000b2574."""
    xg, yg, _ = gravity_g
    stationary_flat = (abs(xg) < STATIONARY_FLAT_X_G) and (abs(yg) < STATIONARY_FLAT_Y_G)
    orientation_changed = None
    delta_x = None
    delta_y = None
    if prev_gravity_g is not None:
        delta_x = abs(xg - prev_gravity_g[0])
        delta_y = abs(yg - prev_gravity_g[1])
        orientation_changed = (delta_x >= ORIENT_DELTA_X_G) or (delta_y >= ORIENT_DELTA_Y_G)
    return {
        "stationary_flat": stationary_flat,
        "orientation_changed_5s": orientation_changed,
        "abs_delta_x_g": delta_x,
        "abs_delta_y_g": delta_y,
    }


def encode_r18_spectral_motion_byte(peak_hz: float) -> int:
    """Encode dominant spectral frequency into R18 inner[97] (0x000ae404/0x000b4074)."""
    if not math.isfinite(peak_hz) or peak_hz <= 0.0:
        return 0
    cpm = min(max(peak_hz * 60.0, 0.0), R18_SPECTRAL_MAX_CPM)
    return min(255, max(0, round(cpm * 255.0 / R18_SPECTRAL_MAX_CPM)))


def decode_r18_spectral_motion_byte(raw_u8: int) -> dict[str, float]:
    """Decode R18 inner[97] dominant spectral frequency back into cpm and Hz bounds."""
    if not (0 <= raw_u8 <= 255):
        raise ValueError(f"Expected uint8 0..255, got {raw_u8}")
    cpm = raw_u8 * (R18_SPECTRAL_MAX_CPM / 255.0)
    return {
        "raw_u8": float(raw_u8),
        "dominant_cpm": cpm,
        "dominant_hz": cpm / 60.0,
        "fft_bin_resolution_cpm": R18_SPECTRAL_BIN_CPM,
        "clamped_min_cpm": R18_SPECTRAL_MIN_BIN * R18_SPECTRAL_BIN_CPM,
        "clamped_max_cpm": R18_SPECTRAL_MAX_BIN * R18_SPECTRAL_BIN_CPM,
    }


def _to_int8(byte_val: int) -> int:
    return byte_val - 256 if byte_val >= 128 else byte_val


def decode_r18_optical_stats(inner: bytes) -> dict[str, Any]:
    """Decode R18 inner[98..101] optical-channel stats per 0x00097f34 & PR #627."""
    if len(inner) < 102 or inner[1] != 18:
        raise ValueError("Expected valid R18 inner payload (>= 102 bytes, revision 18)")
    stat_b_q3 = inner[98]
    stat_a_q3 = inner[99]
    psnr_b = _to_int8(inner[100])
    psnr_a = _to_int8(inner[101])
    return {
        "mean_b_raw_u8": stat_b_q3,
        "mean_b_scaled": stat_b_q3 / 8.0,
        "mean_a_raw_u8": stat_a_q3,
        "mean_a_scaled": stat_a_q3 / 8.0,
        "psnr_b": None if psnr_b == -128 else psnr_b,
        "psnr_b_raw": psnr_b,
        "psnr_a": None if psnr_a == -128 else psnr_a,
        "psnr_a_raw": psnr_a,
    }


def disambiguate_r18_byte_32(full_frame: bytes) -> dict[str, Any]:
    """Resolve full-frame byte 32 vs inner-payload byte 32 ambiguity in AA01 R18 frames."""
    if len(full_frame) < 8 + 33 or full_frame[:2] != b"\xaa\x01":
        raise ValueError("Expected AA01 framed R18 packet (>= 41 bytes)")
    inner = full_frame[8:]
    if len(inner) < 33 or inner[1] != 18:
        raise ValueError("Inner payload is not a valid R18 frame")
    byte_at_frame_32 = full_frame[32]
    byte_at_inner_32 = inner[32]
    return {
        "full_frame_byte_32": byte_at_frame_32,
        "inner_offset_24_sleepflag_lsb": inner[24],
        "frame_32_equals_inner_24": byte_at_frame_32 == inner[24],
        "inner_offset_32_optical_quality_u8": byte_at_inner_32,
        "full_frame_offset_for_inner_32": 40,
        "optical_quality_fraction": byte_at_inner_32 / 255.0,
    }


def decode_r18_motion_summary(inner: bytes) -> dict[str, Any]:
    """Decode all verified Maverick 50.41 motion & quality fields from an R18 inner payload."""
    sample = decode_v18(inner)
    if sample is None:
        raise ValueError("Invalid R18 inner payload")
    spectral = decode_r18_spectral_motion_byte(inner[97]) if len(inner) > 97 else None
    opt_stats = decode_r18_optical_stats(inner) if len(inner) > 101 else None
    gait_raw = inner[55] if len(inner) > 55 else None
    sw_step_override = bool(inner[56] & 0x10) if len(inner) > 56 else None
    sleepflag_state = (inner[27] >> 5) & 0x03 if len(inner) > 27 else None
    return {
        "unix": sample.header.unix,
        "dynamic_accel_g": sample.dynamic_accel_g,
        "gravity_g": sample.gravity_g,
        "step_motion_counter": sample.step_motion_counter,
        "sw_step_override_active": sw_step_override,
        "step_cadence_edmp": sample.step_cadence,
        "gait_class_raw": gait_raw,
        "gait_class_label": GAIT_ENUM.get(gait_raw, "UNKNOWN") if gait_raw is not None else None,
        "sleepflag_output4_bits29_30": sleepflag_state,
        "sleepflag_label": (
            SLEEPFLAG_ENUM.get(sleepflag_state, "UNKNOWN")
            if sleepflag_state is not None
            else None
        ),
        "optical_quality_u8": inner[32] if len(inner) > 32 else None,
        "spectral_peak": spectral,
        "optical_stats_98_101": opt_stats,
    }


def extract_pr640_handoff_features(
    r21_raw_samples_list: Sequence[Sequence[tuple[int, int, int]]],
    *,
    gravity_history_g: Sequence[tuple[float, float, float]] = (),
    r18_spectral_bytes: Sequence[int] = (),
    r18_sw_step_flags: Sequence[bool] = (),
) -> dict[str, Any]:
    """Compute firmware-contract handoff descriptors aligning to PR #640 classifier domains.

    Produces finite, deterministic summary descriptors usable alongside
    ``R21_HYBRID_DOMAIN`` (32-D), ``MOTION_DOMAIN`` (48-D), and ``JOINT_DOMAIN`` (58-D)
    without mutating or replacing any PR #640 model.
    """
    if not r21_raw_samples_list:
        raise ValueError("Need at least one R21 block")

    block_stats = [compute_r18_accel_stats(block) for block in r21_raw_samples_list]
    dyn_vals = [b["dynamic_accel_g"] for b in block_stats]
    gravs = list(gravity_history_g) if gravity_history_g else [b["gravity_g"] for b in block_stats]

    flat_count = 0
    orient_changes = 0
    prev_g: tuple[float, float, float] | None = None
    for i, g in enumerate(gravs):
        ind = compute_orientation_stillness_indicators(g, prev_g if i > 0 else None)
        if ind["stationary_flat"]:
            flat_count += 1
        if ind["orientation_changed_5s"] is True and (i % 5 == 0):
            orient_changes += 1
        if i % 5 == 0:
            prev_g = g

    spectral_cpms = [decode_r18_spectral_motion_byte(b)["dominant_cpm"] for b in r18_spectral_bytes]
    sw_step_frac = (
        sum(1 for flag in r18_sw_step_flags if flag) / len(r18_sw_step_flags)
        if r18_sw_step_flags
        else None
    )

    return {
        "target_domains": [
            "strap-r21-decoder-100hz-hybrid-v1",
            "strap-r21-100hz-hybrid-spectral-v27",
            "strap-r21-r18-100hz-exact-clock-joint-v28",
        ],
        "r21_block_count": len(block_stats),
        "mean_dynamic_accel_g": math.fsum(dyn_vals) / len(dyn_vals),
        "max_dynamic_accel_g": max(dyn_vals),
        "stationary_flat_fraction": flat_count / len(gravs),
        "orientation_change_5s_events": orient_changes,
        "mean_r18_spectral_cpm": (
            math.fsum(spectral_cpms) / len(spectral_cpms) if spectral_cpms else None
        ),
        "sw_step_override_fraction": sw_step_frac,
    }


def replay_mg_capture_log(log_path: Path) -> dict[str, Any]:
    """Replay a local JSONL diagnostic capture, verifying CRC-32, framing, and units.

    Strips any device identifiers from output so results remain privacy-safe.
    """
    streams: dict[str, bytearray] = {}
    decoded_markers = 0
    for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        obj = json.loads(line)
        if obj.get("type") == "chunk":
            ch = str(obj.get("char", "unknown"))
            streams.setdefault(ch, bytearray()).extend(bytes.fromhex(obj["chunk"]))
        elif obj.get("type") == "marker":
            decoded_markers += 1

    r21_frames = 0
    r21_valid_timestamps = 0
    r21_fixed_fields_ok = 0
    r21_record_indices: list[int] = []
    r21_unix_times: list[int] = []
    r21_sample_counts: list[tuple[int, int]] = []
    r18_frames = 0
    r22_tag_counts: dict[int, int] = {}
    packet_type_counts: dict[int, int] = {}

    for buf in streams.values():
        pos = 0
        while pos + 8 <= len(buf):
            if buf[pos] != 0xAA or buf[pos + 1] != 0x01:
                pos += 1
                continue
            declared = struct.unpack_from("<H", buf, pos + 2)[0]
            if declared < 8 or (declared % 4) != 0 or pos + 8 + declared > len(buf):
                pos += 1
                continue
            body = bytes(buf[pos + 8 : pos + 8 + declared])
            inner, tail = body[:-4], body[-4:]
            crc_wire = struct.unpack_from("<I", tail, 0)[0]
            if crc_wire == (zlib.crc32(inner) & 0xFFFFFFFF) and len(inner) >= 2:
                pt, rev = inner[0], inner[1]
                packet_type_counts[pt] = packet_type_counts.get(pt, 0) + 1
                if rev == 21 and len(inner) == 1232:
                    v21, _ = decode_v21_with_reason(inner)
                    if v21 is not None:
                        r21_frames += 1
                        r21_record_indices.append(v21.header.record_index)
                        r21_unix_times.append(v21.header.unix)
                        if v21.header.unix > 0:
                            r21_valid_timestamps += 1
                        r21_sample_counts.append((v21.accel_count, v21.gyro_count))
                        if v21.raw_metadata and v21.raw_metadata.writer_fixed_fields_match:
                            r21_fixed_fields_ok += 1
                elif rev == 18 and pt == 0x2F and len(inner) >= 102:
                    v18 = decode_v18(inner)
                    if v18 is not None:
                        r18_frames += 1
                elif rev == 22 and pt == 0x2F and len(inner) == 176:
                    v22 = decode_v22(inner)
                    if v22 is not None:
                        r22_tag_counts[v22.tag] = r22_tag_counts.get(v22.tag, 0) + 1
                pos += 8 + declared
            else:
                pos += 1

    monotonic_index = (
        all(b == a + 1 for a, b in zip(r21_record_indices, r21_record_indices[1:]))
        if len(r21_record_indices) > 1
        else len(r21_record_indices) == 1
    )
    return {
        "capture_name": log_path.name,
        "marker_count": decoded_markers,
        "packet_type_counts": packet_type_counts,
        "r21_frames": r21_frames,
        "r21_valid_timestamps": r21_valid_timestamps,
        "r21_writer_fixed_fields_match_count": r21_fixed_fields_ok,
        "r21_monotonic_record_index": monotonic_index,
        "r21_unix_span": (min(r21_unix_times), max(r21_unix_times)) if r21_unix_times else None,
        "r21_sample_counts_tail": r21_sample_counts[-3:] if r21_sample_counts else [],
        "r18_frames": r18_frames,
        "r22_tag_counts": r22_tag_counts,
    }
