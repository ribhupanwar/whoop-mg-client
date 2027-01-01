#!/usr/bin/env python3
"""Research-only clean-room implementation of Maverick 50.41.1.0 motion contracts.

Implements exact deterministic motion-feature equations recovered from
maverick-50.41.1.0.bin (rebased 0x49000), byte-offset disambiguation,
firmware-to-STRAP utilization mapping, PR #640 full 9-signal adapter + ablation
helpers, and offline Format-1 (Gen5 AA01+CRC16) / Format-2 (Gen4 AA+CRC8)
capture replay verification with strict packet-type filtering.

Research-only: does NOT modify production BLE, Sleep, Recovery, HRV, Strain,
calories, or production activity algorithms.
"""

from __future__ import annotations

import json
import math
from pathlib import Path
import struct
from typing import Any, Sequence

from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, BandProfile
from whoop.gatt import SOF
from whoop.records import decode_v18, decode_v21_with_reason, decode_v22

ACCEL_G_PER_LSB = 1.0 / 4096.0
GYRO_DPS_PER_LSB = 2000.0 / 32768.0
R18_ACCEL_WINDOW_SAMPLES = 100
INT16_MIN = -32768
INT16_MAX = 32767

# 0x000ae404 / 0x000b4074 / 0x000a8b24 (file 0x05fb24) spectral parameters:
# - Observation window: 250 samples (0xfa) @ 25 Hz = 10.0 seconds, zero-padded to 2048-pt RFFT.
# - Bin resolution: 25.0 / 2048.0 = 0.01220703125 Hz (0.732421875 cpm/bin).
# - 0x000b4074 harmonic matcher operates on [21.0, 573.0) bins = 15.38..419.68 cpm (0.256..6.99 Hz).
# - uStack_7c writes round(fVar40) in FFT bin units; 0x000a8b24 clamp_u8 saturates wire output at 255 bins
#   (255 * 0.732421875 = 186.767578125 cpm = 3.11279296875 Hz).
R18_SPECTRAL_OBSERVATION_SAMPLES = 250
R18_SPECTRAL_SAMPLE_RATE_HZ = 25.0
R18_SPECTRAL_FFT_POINTS = 2048
R18_SPECTRAL_BIN_HZ = R18_SPECTRAL_SAMPLE_RATE_HZ / R18_SPECTRAL_FFT_POINTS
R18_SPECTRAL_BIN_CPM = R18_SPECTRAL_BIN_HZ * 60.0  # 375 / 512 = 0.732421875
R18_SPECTRAL_MIN_BIN = 21
R18_SPECTRAL_WIRE_MAX_BIN = 255
R18_SPECTRAL_HARMONIC_CAP_BIN = 573
R18_SPECTRAL_MAX_BIN = R18_SPECTRAL_HARMONIC_CAP_BIN  # harmonic matcher cap bin in 0x000b4074
R18_SPECTRAL_MAX_CPM = R18_SPECTRAL_WIRE_MAX_BIN * R18_SPECTRAL_BIN_CPM  # 186.767578125 cpm wire ceiling
R18_SPECTRAL_HARMONIC_MAX_CPM = R18_SPECTRAL_HARMONIC_CAP_BIN * R18_SPECTRAL_BIN_CPM  # 419.677734375 cpm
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

# Valid telemetry packet types carrying historical R18 / R21 / R22 payloads.
# Rejects CMD_ACK (0x24 = 36), HISTORY_META (0x31), etc., from masquerading as telemetry revisions.
TELEMETRY_PACKET_TYPES = frozenset({0x2B, 0x2F})

DEFAULT_CONTRACT_PATH = (
    Path(__file__).resolve().parents[1]
    / "docs"
    / "research"
    / "maverick_5041_motion_feature_contract.json"
)
DEFAULT_MATRIX_PATH = (
    Path(__file__).resolve().parents[1]
    / "docs"
    / "research"
    / "strap_firmware_utilization_matrix.json"
)


def _f32(value: float) -> float:
    """Round Python scalar to IEEE-754 binary32 precision matching ARM Cortex-M4 FPU."""
    return struct.unpack("<f", struct.pack("<f", float(value)))[0]


def clamp_u8(value: int) -> int:
    """Firmware 0x000a8b24 (file 0x05fb24): unsigned clamp to uint8 [0, 255]."""
    return 255 if value >= 255 else (0 if value <= 0 else int(value))


def float_to_u8_q(value: float, q_bits: int) -> int:
    """Firmware 0x000a8b3c: scale by 2**q_bits, clamp [0, 255], truncate toward zero."""
    if not math.isfinite(value):
        return 0
    scaled = _f32(_f32(value) * _f32(float(1 << q_bits)))
    if scaled <= 0.0:
        return 0
    if scaled >= 255.0:
        return 255
    return int(scaled)


def float_to_s8_q(value: float, q_bits: int) -> int:
    """Firmware 0x000a8b88: scale by 2**q_bits, clamp [-128, 127], truncate toward zero."""
    if not math.isfinite(value):
        return -128
    scaled = _f32(_f32(value) * _f32(float(1 << q_bits)))
    if scaled <= -128.0:
        return -128
    if scaled >= 127.0:
        return 127
    return int(scaled)


def load_motion_feature_contract(path: Path = DEFAULT_CONTRACT_PATH) -> dict[str, Any]:
    """Load the machine-readable Maverick 50.41.1.0 motion feature contract."""
    return json.loads(path.read_text(encoding="utf-8"))


def load_utilization_matrix(path: Path = DEFAULT_MATRIX_PATH) -> dict[str, Any]:
    """Load the machine-readable firmware-to-STRAP utilization matrix."""
    return json.loads(path.read_text(encoding="utf-8"))


def _axis_summary(values: Sequence[float], *, use_float32: bool = False) -> dict[str, float]:
    """Match firmware helper 0x000a0fdc: (min, max, range, mean)."""
    lo = min(values)
    hi = max(values)
    if use_float32:
        total = _f32(0.0)
        for v in values:
            total = _f32(total + _f32(v))
        n_f = _f32(float(len(values)))
        return {
            "min": lo,
            "max": hi,
            "range": _f32(hi - lo),
            "mean": _f32(total / n_f),
        }
    return {
        "min": lo,
        "max": hi,
        "range": hi - lo,
        "mean": math.fsum(values) / len(values),
    }


def _validate_xyz_sample(sample: Sequence[int]) -> tuple[int, int, int, int]:
    """Validate 3-axis int16 IMU tuple and count rail-clipped axes (-32768 / +32767)."""
    if len(sample) != 3:
        raise ValueError(f"Expected 3-axis (x, y, z) tuple, got length {len(sample)}")
    rx, ry, rz = int(sample[0]), int(sample[1]), int(sample[2])
    for axis_val in (rx, ry, rz):
        if axis_val < INT16_MIN or axis_val > INT16_MAX:
            raise ValueError(f"IMU raw sample {axis_val} outside int16 range [{INT16_MIN}, {INT16_MAX}]")
    rails = sum(1 for v in (rx, ry, rz) if v == INT16_MIN or v == INT16_MAX)
    return rx, ry, rz, rails


def compute_r18_accel_stats(
    samples_xyz_raw: Sequence[tuple[int, int, int]],
    *,
    pad_to: int = R18_ACCEL_WINDOW_SAMPLES,
    scale_g_per_lsb: float = ACCEL_G_PER_LSB,
    arithmetic: str = "float32",
) -> dict[str, Any]:
    """Reproduce firmware 0x000a221c..0x000a2430 & 0x000a308e accel stats.

    - Reads up to ``pad_to`` (100) samples, repeating the final sample when
      fewer than ``pad_to`` samples exist (last-sample hold at accel_count - 1).
    - Uses IEEE-754 binary32 FPU arithmetic by default (``arithmetic="float32"``)
      and always records float32 vs float64 precision deltas.
    - Tracks partial-window repetition and int16 rail saturation explicitly.
    """
    if not samples_xyz_raw:
        raise ValueError("samples_xyz_raw must contain at least one (x, y, z) sample")
    if pad_to < 2:
        raise ValueError("pad_to must be >= 2")
    if not math.isfinite(scale_g_per_lsb) or scale_g_per_lsb <= 0.0:
        raise ValueError("scale_g_per_lsb must be finite and > 0")
    if arithmetic not in ("float32", "float64"):
        raise ValueError("arithmetic must be 'float32' or 'float64'")

    validated = [_validate_xyz_sample(s) for s in samples_xyz_raw]
    count = len(validated)
    measured = min(count, pad_to)
    repeated = max(0, pad_to - count)
    rail_clipped_axes = sum(v[3] for v in validated[:measured])
    rail_clipped_samples = sum(1 for v in validated[:measured] if v[3] > 0)

    scale32 = _f32(scale_g_per_lsb)
    padded_f32: list[tuple[float, float, float]] = []
    padded_f64: list[tuple[float, float, float]] = []
    mags_f32: list[float] = []
    mags_f64: list[float] = []

    for i in range(pad_to):
        idx = i if i < count else count - 1
        rx, ry, rz, _ = validated[idx]
        # float32 path mirroring Cortex-M4 FPU
        xg32 = _f32(_f32(rx) * scale32)
        yg32 = _f32(_f32(ry) * scale32)
        zg32 = _f32(_f32(rz) * scale32)
        padded_f32.append((xg32, yg32, zg32))
        sq32 = _f32(_f32(_f32(xg32 * xg32) + _f32(yg32 * yg32)) + _f32(zg32 * zg32))
        mags_f32.append(_f32(math.sqrt(sq32)))
        # float64 reference path
        xg64 = rx * scale_g_per_lsb
        yg64 = ry * scale_g_per_lsb
        zg64 = rz * scale_g_per_lsb
        padded_f64.append((xg64, yg64, zg64))
        mags_f64.append(math.sqrt(xg64 * xg64 + yg64 * yg64 + zg64 * zg64))

    max_delta_f32 = 0.0
    max_delta_f64 = 0.0
    for i in range(1, pad_to):
        d32 = abs(_f32(mags_f32[i] - mags_f32[i - 1]))
        if d32 > max_delta_f32:
            max_delta_f32 = d32
        d64 = abs(mags_f64[i] - mags_f64[i - 1])
        if d64 > max_delta_f64:
            max_delta_f64 = d64

    use_f32 = arithmetic == "float32"
    padded = padded_f32 if use_f32 else padded_f64
    mags = mags_f32 if use_f32 else mags_f64
    x_stats = _axis_summary([p[0] for p in padded], use_float32=use_f32)
    y_stats = _axis_summary([p[1] for p in padded], use_float32=use_f32)
    z_stats = _axis_summary([p[2] for p in padded], use_float32=use_f32)
    mag_stats = _axis_summary(mags, use_float32=use_f32)

    gx32 = _axis_summary([p[0] for p in padded_f32], use_float32=True)["mean"]
    gy32 = _axis_summary([p[1] for p in padded_f32], use_float32=True)["mean"]
    gz32 = _axis_summary([p[2] for p in padded_f32], use_float32=True)["mean"]
    gx64 = _axis_summary([p[0] for p in padded_f64], use_float32=False)["mean"]
    gy64 = _axis_summary([p[1] for p in padded_f64], use_float32=False)["mean"]
    gz64 = _axis_summary([p[2] for p in padded_f64], use_float32=False)["mean"]

    return {
        "input_sample_count": count,
        "measured_samples": measured,
        "repeated_samples": repeated,
        "is_partial_window": count < pad_to,
        "padded_sample_count": pad_to,
        "rail_clipped_axes": rail_clipped_axes,
        "rail_clipped_samples": rail_clipped_samples,
        "arithmetic": arithmetic,
        "dynamic_accel_g": max_delta_f32 if use_f32 else max_delta_f64,
        "gravity_g": (x_stats["mean"], y_stats["mean"], z_stats["mean"]),
        "x": x_stats,
        "y": y_stats,
        "z": z_stats,
        "magnitude": mag_stats,
        "precision_audit": {
            "dynamic_accel_f32_g": max_delta_f32,
            "dynamic_accel_f64_g": max_delta_f64,
            "dynamic_accel_diff_g": abs(max_delta_f32 - max_delta_f64),
            "gravity_max_axis_diff_g": max(abs(gx32 - gx64), abs(gy32 - gy64), abs(gz32 - gz64)),
        },
    }


def compute_orientation_stillness_indicators(
    gravity_g: tuple[float, float, float],
    prev_gravity_g: tuple[float, float, float] | None = None,
    *,
    unix_s: int | None = None,
    prev_unix_s: int | None = None,
    expected_cadence_s: int = 5,
    max_cadence_tolerance_s: int = 1,
) -> dict[str, Any]:
    """Reproduce internal orientation/stationary predicates from 0x000b2574.

    Validates finiteness and refuses to compute orientation deltas across
    non-monotonic or discontinuous timestamp gaps when timestamps are supplied.
    """
    if len(gravity_g) != 3 or not all(math.isfinite(float(v)) for v in gravity_g):
        raise ValueError("gravity_g must be 3 finite floats")
    xg, yg, _ = gravity_g
    stationary_flat = (abs(xg) < STATIONARY_FLAT_X_G) and (abs(yg) < STATIONARY_FLAT_Y_G)

    gap_detected = False
    elapsed_s = None
    if unix_s is not None and prev_unix_s is not None:
        elapsed_s = int(unix_s) - int(prev_unix_s)
        if elapsed_s <= 0 or abs(elapsed_s - expected_cadence_s) > max_cadence_tolerance_s:
            gap_detected = True

    orientation_changed = None
    delta_x = None
    delta_y = None
    if prev_gravity_g is not None and not gap_detected:
        if len(prev_gravity_g) != 3 or not all(math.isfinite(float(v)) for v in prev_gravity_g):
            raise ValueError("prev_gravity_g must be 3 finite floats")
        delta_x = abs(xg - prev_gravity_g[0])
        delta_y = abs(yg - prev_gravity_g[1])
        orientation_changed = (delta_x >= ORIENT_DELTA_X_G) or (delta_y >= ORIENT_DELTA_Y_G)

    return {
        "stationary_flat": stationary_flat,
        "orientation_changed_5s": orientation_changed,
        "abs_delta_x_g": delta_x,
        "abs_delta_y_g": delta_y,
        "elapsed_s": elapsed_s,
        "gap_detected": gap_detected,
    }


def encode_r18_spectral_motion_byte(peak_hz: float) -> int:
    """Encode dominant spectral bin into R18 inner[97] via 0x000b4074 + 0x000a8b24.

    0x000b4074 writes round(bin_idx) in 2048-pt 25 Hz FFT bin units (0.732421875 cpm/bin),
    and 0x000a8b24 (file 0x05fb24) applies clamp_u8 saturating at 255 bins (186.77 cpm).
    """
    if not math.isfinite(peak_hz) or peak_hz <= 0.0:
        return 0
    bin_float = peak_hz / R18_SPECTRAL_BIN_HZ
    rounded_bin = int(math.floor(_f32(bin_float) + 0.5))
    return clamp_u8(rounded_bin)


def decode_r18_spectral_motion_byte(raw_u8: int) -> dict[str, Any]:
    """Decode R18 inner[97] FFT bin uint8 back into cpm, Hz, and sentinel/saturation flags."""
    if not isinstance(raw_u8, int) or isinstance(raw_u8, bool) or not (0 <= raw_u8 <= 255):
        raise ValueError(f"Expected int uint8 0..255, got {raw_u8!r}")
    bin_idx = float(raw_u8)
    cpm = bin_idx * R18_SPECTRAL_BIN_CPM
    hz = bin_idx * R18_SPECTRAL_BIN_HZ
    return {
        "raw_u8": raw_u8,
        "fft_bin_index": raw_u8,
        "dominant_cpm": cpm,
        "dominant_hz": hz,
        "fft_bin_resolution_cpm": R18_SPECTRAL_BIN_CPM,
        "harmonic_matcher_min_cpm": R18_SPECTRAL_MIN_BIN * R18_SPECTRAL_BIN_CPM,
        "harmonic_matcher_max_cpm": R18_SPECTRAL_HARMONIC_MAX_CPM,
        "wire_saturation_max_cpm": R18_SPECTRAL_MAX_CPM,
        "is_absent_or_gated": raw_u8 == 0,
        "is_saturated": raw_u8 == R18_SPECTRAL_WIRE_MAX_BIN,
        "is_below_harmonic_floor": 0 < raw_u8 < R18_SPECTRAL_MIN_BIN,
    }


def _to_int8(byte_val: int) -> int:
    return byte_val - 256 if byte_val >= 128 else byte_val


def decode_r18_optical_stats(inner: bytes) -> dict[str, Any]:
    """Decode R18 inner[98..101] optical-channel stats per 0x00097f34 & 0x000a8b3c/88."""
    if len(inner) < 102 or inner[1] != 18:
        raise ValueError("Expected valid R18 inner payload (>= 102 bytes, revision 18)")
    if len(inner) > 0 and inner[0] not in TELEMETRY_PACKET_TYPES:
        raise ValueError(f"Unexpected packet_type 0x{inner[0]:02x} for R18 payload")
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
    """Resolve full-frame byte 32 vs inner-payload byte 32 in Format-1 (AA01) or Format-2 (Gen4) R18 frames."""
    profile: BandProfile | None = None
    if len(full_frame) >= 8 and full_frame[:2] == b"\xaa\x01" and GEN5_PROFILE.header_valid(full_frame):
        profile = GEN5_PROFILE
    elif len(full_frame) >= 4 and full_frame[0] == SOF and GEN4_PROFILE.header_valid(full_frame):
        profile = GEN4_PROFILE
    if profile is None:
        raise ValueError("Expected CRC-valid Format-1 (AA01) or Format-2 (Gen4) R18 frame")
    inner = full_frame[profile.header_len :]
    if len(inner) < 33 or inner[0] not in TELEMETRY_PACKET_TYPES or inner[1] != 18:
        raise ValueError("Inner payload is not a valid telemetry R18 frame")
    byte_at_frame_32 = full_frame[32]
    byte_at_inner_32 = inner[32]
    inner_offset_for_frame_32 = 32 - profile.header_len
    return {
        "framing_profile": profile.name,
        "header_len": profile.header_len,
        "full_frame_byte_32": byte_at_frame_32,
        "inner_offset_for_frame_32": inner_offset_for_frame_32,
        "inner_offset_24_sleepflag_lsb": inner[24],
        "frame_32_equals_inner_24": profile == GEN5_PROFILE and byte_at_frame_32 == inner[24],
        "inner_offset_32_optical_quality_u8": byte_at_inner_32,
        "full_frame_offset_for_inner_32": profile.header_len + 32,
        "optical_quality_fraction": byte_at_inner_32 / 255.0,
    }


def decode_r18_motion_summary(inner: bytes) -> dict[str, Any]:
    """Decode all verified Maverick 50.41 motion & quality fields from an R18 inner payload."""
    if len(inner) < 2 or inner[0] not in TELEMETRY_PACKET_TYPES or inner[1] != 18:
        raise ValueError("Invalid R18 inner payload or unsupported packet type")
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
        "heart_rate": sample.heart_rate,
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
    unix_timestamps: Sequence[int] = (),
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
    if unix_timestamps and len(unix_timestamps) != len(gravs):
        raise ValueError("unix_timestamps length must match gravity window length")

    flat_count = 0
    orient_changes = 0
    orient_gaps = 0
    prev_g: tuple[float, float, float] | None = None
    prev_u: int | None = None
    for i, g in enumerate(gravs):
        cur_u = int(unix_timestamps[i]) if unix_timestamps else None
        ind = compute_orientation_stillness_indicators(
            g,
            prev_g if i > 0 else None,
            unix_s=cur_u,
            prev_unix_s=prev_u,
        )
        if ind["stationary_flat"]:
            flat_count += 1
        if ind["gap_detected"]:
            orient_gaps += 1
        if ind["orientation_changed_5s"] is True and (i % 5 == 0):
            orient_changes += 1
        if i % 5 == 0:
            prev_g = g
            prev_u = cur_u

    spectral_decoded = [decode_r18_spectral_motion_byte(b) for b in r18_spectral_bytes]
    spectral_cpms = [d["dominant_cpm"] for d in spectral_decoded if not d["is_absent_or_gated"]]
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
        "orientation_gap_events": orient_gaps,
        "mean_r18_spectral_cpm": (
            math.fsum(spectral_cpms) / len(spectral_cpms) if spectral_cpms else 0.0 if spectral_decoded else None
        ),
        "r18_spectral_nonzero_fraction": (
            len(spectral_cpms) / len(spectral_decoded) if spectral_decoded else None
        ),
        "sw_step_override_fraction": sw_step_frac,
    }


def extract_pr640_full_adapter_features(
    r18_summaries: Sequence[dict[str, Any]],
    *,
    r21_gyro_xyz_blocks: Sequence[Sequence[tuple[int, int, int]]] = (),
    r21_accel_xyz_blocks: Sequence[Sequence[tuple[int, int, int]]] = (),
) -> dict[str, Any]:
    """Research-only PR #640 feature adapter unifying all 9 requested firmware signals.

    Combines R18 spectral peak, gravity vector, 5s orientation deltas, dynamic_accel_g,
    step cadence + step delta, SW step override, HW gait, optical confidence (artifact
    namespace), and optional 100 Hz 6-axis R21 descriptors.
    """
    if not r18_summaries:
        raise ValueError("r18_summaries must contain at least one R18 summary dict")

    n = len(r18_summaries)
    ordered = sorted(r18_summaries, key=lambda r: int(r.get("unix", 0)))

    dyn_vals = [float(r["dynamic_accel_g"]) for r in ordered if r.get("dynamic_accel_g") is not None]
    cad_vals = [float(r["step_cadence_edmp"]) for r in ordered if r.get("step_cadence_edmp") is not None]
    gait_vals = [int(r["gait_class_raw"]) for r in ordered if r.get("gait_class_raw") is not None]
    sw_flags = [bool(r["sw_step_override_active"]) for r in ordered if r.get("sw_step_override_active") is not None]
    gravs = [r["gravity_g"] for r in ordered if r.get("gravity_g") is not None]
    spec_cpms = [
        float(r["spectral_peak"]["dominant_cpm"])
        for r in ordered
        if isinstance(r.get("spectral_peak"), dict) and not r["spectral_peak"].get("is_absent_or_gated", False)
    ]
    spec_sat = sum(
        1
        for r in ordered
        if isinstance(r.get("spectral_peak"), dict) and r["spectral_peak"].get("is_saturated", False)
    )
    opt_qual = [float(r["optical_quality_u8"]) for r in ordered if r.get("optical_quality_u8") is not None]
    psnr_a = [
        float(r["optical_stats_98_101"]["psnr_a"])
        for r in ordered
        if isinstance(r.get("optical_stats_98_101"), dict)
        and r["optical_stats_98_101"].get("psnr_a") is not None
    ]

    steps = [int(r["step_motion_counter"]) for r in ordered if r.get("step_motion_counter") is not None]
    step_delta = 0
    for prev_s, cur_s in zip(steps, steps[1:]):
        diff = (cur_s - prev_s) & 0xFFFF
        if diff <= 10:  # plausible <= 10 steps/s guard against corrupt jumps
            step_delta += diff

    flat_count = 0
    orient_changes = 0
    prev_g: tuple[float, float, float] | None = None
    prev_u: int | None = None
    last_sampled_idx = 0
    for i, row in enumerate(ordered):
        g = row.get("gravity_g")
        if g is None:
            continue
        cur_u = int(row["unix"]) if row.get("unix") is not None else None
        ind = compute_orientation_stillness_indicators(
            g,
            prev_g,
            unix_s=cur_u,
            prev_unix_s=prev_u,
        )
        if ind["stationary_flat"]:
            flat_count += 1
        if prev_g is None or (i - last_sampled_idx) >= 5:
            if ind["orientation_changed_5s"] is True:
                orient_changes += 1
            prev_g = g
            prev_u = cur_u
            last_sampled_idx = i

    gyro_rms_dps = None
    rail_blocks = 0
    if r21_gyro_xyz_blocks:
        sq_means: list[float] = []
        for gblock in r21_gyro_xyz_blocks:
            for gx, gy, gz in gblock:
                if abs(gx) >= INT16_MAX or abs(gy) >= INT16_MAX or abs(gz) >= INT16_MAX:
                    rail_blocks += 1
                    break
            s_rms = math.sqrt(
                math.fsum(
                    (gx * GYRO_DPS_PER_LSB) ** 2
                    + (gy * GYRO_DPS_PER_LSB) ** 2
                    + (gz * GYRO_DPS_PER_LSB) ** 2
                    for gx, gy, gz in gblock
                )
                / max(1, len(gblock))
            )
            sq_means.append(s_rms)
        gyro_rms_dps = math.fsum(sq_means) / len(sq_means) if sq_means else None

    r21_dyn_mean = None
    if r21_accel_xyz_blocks:
        r21_dyn_mean = math.fsum(
            compute_r18_accel_stats(b)["dynamic_accel_g"] for b in r21_accel_xyz_blocks
        ) / len(r21_accel_xyz_blocks)

    return {
        "adapter_version": "pr640-phase3-firmware-adapter-v1",
        "window_seconds": n,
        "kinematic_features": {
            "mean_dynamic_accel_g": math.fsum(dyn_vals) / len(dyn_vals) if dyn_vals else 0.0,
            "max_dynamic_accel_g": max(dyn_vals) if dyn_vals else 0.0,
            "mean_gravity_g": (
                tuple(math.fsum(g[k] for g in gravs) / len(gravs) for k in range(3))
                if gravs
                else None
            ),
            "stationary_flat_fraction": flat_count / len(gravs) if gravs else 0.0,
            "orientation_change_5s_events": float(orient_changes),
            "mean_step_cadence_edmp": math.fsum(cad_vals) / len(cad_vals) if cad_vals else 0.0,
            "steps_delta": float(step_delta),
            "sw_step_override_fraction": (
                sum(1 for f in sw_flags if f) / len(sw_flags) if sw_flags else 0.0
            ),
            "walk_fraction": (
                sum(1 for g in gait_vals if g == 1) / len(gait_vals) if gait_vals else 0.0
            ),
            "run_fraction": (
                sum(1 for g in gait_vals if g == 2) / len(gait_vals) if gait_vals else 0.0
            ),
            "mean_r18_spectral_cpm": math.fsum(spec_cpms) / len(spec_cpms) if spec_cpms else 0.0,
            "r18_spectral_valid_fraction": len(spec_cpms) / n,
            "r18_spectral_saturated_fraction": spec_sat / n,
            "r21_dynamic_accel_g": r21_dyn_mean,
            "r21_gyro_rms_dps": gyro_rms_dps,
            "r21_rail_clipped_blocks": rail_blocks,
        },
        "signal_quality_features": {
            "mean_optical_quality_u8": math.fsum(opt_qual) / len(opt_qual) if opt_qual else None,
            "mean_psnr_a": math.fsum(psnr_a) / len(psnr_a) if psnr_a else None,
        },
    }


def evaluate_feature_ablation(
    feature_rows: Sequence[tuple[int | str, dict[str, float]]],
    *,
    positive_label: int | str = 1,
    feature_keys: Sequence[str] | None = None,
    cv_folds: int = 5,
) -> dict[str, Any]:
    """Deterministic cross-validated leave-one-feature-out ablation on labelled cohorts.

    Requires genuine verified labels from both classes; never synthesizes labels.
    """
    if cv_folds < 2:
        raise ValueError("cv_folds must be >= 2")
    pos_rows = [row for row in feature_rows if row[0] == positive_label]
    neg_rows = [row for row in feature_rows if row[0] != positive_label]
    if len(pos_rows) < cv_folds or len(neg_rows) < cv_folds:
        raise ValueError("Each class must have at least cv_folds labelled rows")

    keys = list(feature_keys) if feature_keys is not None else sorted(feature_rows[0][1].keys())
    if not keys:
        raise ValueError("feature_keys must not be empty")

    def _score_subset(sub_keys: Sequence[str]) -> dict[str, float]:
        tp = fp = tn = fn = 0
        for fold in range(cv_folds):
            tr_p = [r for i, r in enumerate(pos_rows) if i % cv_folds != fold]
            te_p = [r for i, r in enumerate(pos_rows) if i % cv_folds == fold]
            tr_n = [r for i, r in enumerate(neg_rows) if i % cv_folds != fold]
            te_n = [r for i, r in enumerate(neg_rows) if i % cv_folds == fold]
            tr = tr_p + tr_n
            means: dict[str, float] = {}
            stds: dict[str, float] = {}
            for k in sub_keys:
                vals = [float(r[1][k]) for r in tr]
                m = math.fsum(vals) / len(vals)
                var = math.fsum((x - m) ** 2 for x in vals) / len(vals)
                means[k] = m
                stds[k] = math.sqrt(var) if var > 1e-12 else 1.0
            weights = {
                k: (
                    math.fsum((float(r[1][k]) - means[k]) / stds[k] for r in tr_p) / len(tr_p)
                    - math.fsum((float(r[1][k]) - means[k]) / stds[k] for r in tr_n) / len(tr_n)
                )
                for k in sub_keys
            }
            norm = math.sqrt(math.fsum(w * w for w in weights.values())) or 1.0
            weights = {k: w / norm for k, w in weights.items()}
            pos_mean_sc = math.fsum(
                math.fsum(weights[k] * ((float(r[1][k]) - means[k]) / stds[k]) for k in sub_keys)
                for r in tr_p
            ) / len(tr_p)
            neg_mean_sc = math.fsum(
                math.fsum(weights[k] * ((float(r[1][k]) - means[k]) / stds[k]) for k in sub_keys)
                for r in tr_n
            ) / len(tr_n)
            thresh = 0.5 * (pos_mean_sc + neg_mean_sc)
            for lbl, feats in te_p + te_n:
                sc = math.fsum(weights[k] * ((float(feats[k]) - means[k]) / stds[k]) for k in sub_keys)
                pred_pos = sc >= thresh
                is_pos = lbl == positive_label
                if is_pos and pred_pos:
                    tp += 1
                elif not is_pos and pred_pos:
                    fp += 1
                elif not is_pos and not pred_pos:
                    tn += 1
                else:
                    fn += 1
        prec = tp / (tp + fp) if (tp + fp) else 0.0
        rec = tp / (tp + fn) if (tp + fn) else 0.0
        f1 = (2.0 * prec * rec / (prec + rec)) if (prec + rec) else 0.0
        bal_acc = 0.5 * ((tp / (tp + fn)) + (tn / (tn + fp)))
        return {"f1": f1, "balanced_accuracy": bal_acc, "tp": tp, "fp": fp, "tn": tn, "fn": fn}

    baseline = _score_subset(keys)
    leave_one_out: dict[str, dict[str, float]] = {}
    for drop_key in keys:
        if len(keys) == 1:
            continue
        sub = [k for k in keys if k != drop_key]
        metrics = _score_subset(sub)
        leave_one_out[drop_key] = {
            **metrics,
            "delta_f1": metrics["f1"] - baseline["f1"],
            "delta_balanced_accuracy": metrics["balanced_accuracy"] - baseline["balanced_accuracy"],
        }
    return {
        "n_positive": len(pos_rows),
        "n_negative": len(neg_rows),
        "cv_folds": cv_folds,
        "baseline": baseline,
        "leave_one_out": leave_one_out,
    }


def scan_framed_stream(
    buf: bytes | bytearray,
    *,
    framing: str = "auto",
) -> dict[str, Any]:
    """Scan binary notification bytes for CRC-valid Format-1 (Gen5 AA01) & Format-2 (Gen4 AA) frames.

    Strict packet-type filtering: telemetry records R18/R21/R22 are accepted ONLY for
    packet types in ``TELEMETRY_PACKET_TYPES`` (0x2B, 0x2F).
    """
    if framing not in ("auto", "format1", "format2"):
        raise ValueError("framing must be 'auto', 'format1', or 'format2'")
    profiles: tuple[BandProfile, ...] = (
        (GEN5_PROFILE, GEN4_PROFILE)
        if framing == "auto"
        else ((GEN5_PROFILE,) if framing == "format1" else (GEN4_PROFILE,))
    )

    framing_mode_counts: dict[str, int] = {"format1_gen5": 0, "format2_gen4": 0}
    header_crc_failures = 0
    payload_crc_failures = 0
    rejected_packet_type_mismatch = 0
    packet_type_counts: dict[int, int] = {}
    r21_record_indices: list[int] = []
    r21_unix_times: list[int] = []
    r21_sample_counts: list[tuple[int, int]] = []
    r21_fixed_fields_ok = 0
    r21_frames = 0
    r18_frames = 0
    r22_tag_counts: dict[int, int] = {}

    data = bytes(buf)
    pos = 0
    while pos < len(data):
        if data[pos] != SOF:
            pos += 1
            continue
        matched_profile: BandProfile | None = None
        matched_declared = 0
        saw_candidate_header = False
        for prof in profiles:
            if len(data) - pos < prof.header_len:
                continue
            if prof.name == "gen5" and data[pos + 1] != 0x01:
                continue
            saw_candidate_header = True
            cand = data[pos : pos + prof.header_len]
            if not prof.header_valid(cand):
                continue
            declared = prof.declared_len(cand)
            if not prof.valid_declared_len(declared) or pos + prof.total_len(declared) > len(data):
                continue
            matched_profile = prof
            matched_declared = declared
            break

        if matched_profile is None:
            if saw_candidate_header:
                header_crc_failures += 1
            pos += 1
            continue

        frame_end = pos + matched_profile.total_len(matched_declared)
        body = data[pos + matched_profile.header_len : frame_end]
        inner, tail = body[:-4], body[-4:]
        crc_wire = struct.unpack_from("<I", tail, 0)[0]
        if crc_wire != (zlib_crc32 := _crc32(inner)):
            _ = zlib_crc32
            payload_crc_failures += 1
            pos += 1
            continue

        if matched_profile == GEN5_PROFILE:
            framing_mode_counts["format1_gen5"] += 1
        else:
            framing_mode_counts["format2_gen4"] += 1

        if len(inner) >= 2:
            pt, rev = inner[0], inner[1]
            packet_type_counts[pt] = packet_type_counts.get(pt, 0) + 1
            if pt not in TELEMETRY_PACKET_TYPES:
                if rev in (18, 21, 22):
                    rejected_packet_type_mismatch += 1
            elif rev == 21 and len(inner) == 1232:
                v21, _ = decode_v21_with_reason(inner)
                if v21 is not None:
                    r21_frames += 1
                    r21_record_indices.append(v21.header.record_index)
                    r21_unix_times.append(v21.header.unix)
                    r21_sample_counts.append((v21.accel_count, v21.gyro_count))
                    if v21.raw_metadata and v21.raw_metadata.writer_fixed_fields_match:
                        r21_fixed_fields_ok += 1
            elif rev == 18 and len(inner) >= 102:
                v18 = decode_v18(inner)
                if v18 is not None:
                    r18_frames += 1
            elif rev == 22 and len(inner) == 176:
                v22 = decode_v22(inner)
                if v22 is not None:
                    r22_tag_counts[v22.tag] = r22_tag_counts.get(v22.tag, 0) + 1

        pos = frame_end

    sorted_valid_unix = sorted(u for u in r21_unix_times if u > 0)
    unique_unix = sorted(set(sorted_valid_unix))
    timestamp_gaps = sum(1 for a, b in zip(unique_unix, unique_unix[1:]) if b - a > 1)
    duplicate_unix_count = len(sorted_valid_unix) - len(unique_unix)
    monotonic_index = (
        all(b == a + 1 for a, b in zip(r21_record_indices, r21_record_indices[1:]))
        if len(r21_record_indices) > 1
        else len(r21_record_indices) == 1
    )

    return {
        "framing_mode_counts": framing_mode_counts,
        "header_crc_failures": header_crc_failures,
        "payload_crc_failures": payload_crc_failures,
        "rejected_packet_type_mismatch": rejected_packet_type_mismatch,
        "packet_type_counts": packet_type_counts,
        "r21_frames": r21_frames,
        "r21_valid_timestamps": len(sorted_valid_unix),
        "r21_timestamp_gaps": timestamp_gaps,
        "r21_duplicate_unix_count": duplicate_unix_count,
        "r21_writer_fixed_fields_match_count": r21_fixed_fields_ok,
        "r21_monotonic_record_index": monotonic_index,
        "r21_unix_span": (min(sorted_valid_unix), max(sorted_valid_unix)) if sorted_valid_unix else None,
        "r21_sample_counts_tail": r21_sample_counts[-3:] if r21_sample_counts else [],
        "r18_frames": r18_frames,
        "r22_tag_counts": r22_tag_counts,
    }


def _crc32(data: bytes) -> int:
    import zlib

    return zlib.crc32(data) & 0xFFFFFFFF


def replay_mg_capture_log(log_path: Path, *, framing: str = "auto") -> dict[str, Any]:
    """Replay a local JSONL diagnostic capture, verifying Format-1/Format-2 framing, CRC-32, and units.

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

    agg_packet_types: dict[int, int] = {}
    agg_framing: dict[str, int] = {"format1_gen5": 0, "format2_gen4": 0}
    agg_r22_tags: dict[int, int] = {}
    r21_frames = r21_valid_ts = r21_fixed_ok = r18_frames = 0
    hdr_fails = pld_fails = rejected_pt = ts_gaps = dup_unix = 0
    all_monotonic = False
    spans: list[tuple[int, int]] = []
    tail_counts: list[tuple[int, int]] = []

    for buf in streams.values():
        res = scan_framed_stream(buf, framing=framing)
        for k, v in res["framing_mode_counts"].items():
            agg_framing[k] += v
        for k, v in res["packet_type_counts"].items():
            agg_packet_types[k] = agg_packet_types.get(k, 0) + v
        for k, v in res["r22_tag_counts"].items():
            agg_r22_tags[k] = agg_r22_tags.get(k, 0) + v
        r21_frames += res["r21_frames"]
        r21_valid_ts += res["r21_valid_timestamps"]
        r21_fixed_ok += res["r21_writer_fixed_fields_match_count"]
        r18_frames += res["r18_frames"]
        hdr_fails += res["header_crc_failures"]
        pld_fails += res["payload_crc_failures"]
        rejected_pt += res["rejected_packet_type_mismatch"]
        ts_gaps += res["r21_timestamp_gaps"]
        dup_unix += res["r21_duplicate_unix_count"]
        if res["r21_frames"] > 0:
            all_monotonic = res["r21_monotonic_record_index"]
        if res["r21_unix_span"] is not None:
            spans.append(res["r21_unix_span"])
        if res["r21_sample_counts_tail"]:
            tail_counts = res["r21_sample_counts_tail"]

    merged_span = (min(s[0] for s in spans), max(s[1] for s in spans)) if spans else None
    return {
        "capture_name": log_path.name,
        "marker_count": decoded_markers,
        "framing_mode_counts": agg_framing,
        "header_crc_failures": hdr_fails,
        "payload_crc_failures": pld_fails,
        "rejected_packet_type_mismatch": rejected_pt,
        "packet_type_counts": agg_packet_types,
        "r21_frames": r21_frames,
        "r21_valid_timestamps": r21_valid_ts,
        "r21_timestamp_gaps": ts_gaps,
        "r21_duplicate_unix_count": dup_unix,
        "r21_writer_fixed_fields_match_count": r21_fixed_ok,
        "r21_monotonic_record_index": all_monotonic if r21_frames else False,
        "r21_unix_span": merged_span,
        "r21_sample_counts_tail": tail_counts,
        "r18_frames": r18_frames,
        "r22_tag_counts": agg_r22_tags,
    }
