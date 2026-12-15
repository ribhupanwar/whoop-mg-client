#!/usr/bin/env python3
"""Read-only static audit for WHOOP Maverick 50.41.1.0 general sport classification.

Reproduces key structural claims about firmware/maverick-phone/cloud inference boundaries
from a rebased (0x49000) Cortex-M firmware image without executing, flashing, or modifying
any firmware, band configuration, or production algorithm.

Reference target:
  maverick-50.41.1.0.bin (1,734,960 bytes)
  SHA256: 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80
  Static rebased image address: 0x49000 (rebased_addr = file_offset + 0x49000)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
from pathlib import Path
from typing import Any

REBASE_OFFSET = 0x49000
EXPECTED_BIN_SIZE = 1_734_960
EXPECTED_BIN_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
EXPECTED_ZBIN_SIZE = 1_152_584
EXPECTED_ZBIN_SHA256 = "1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04"

# Common packet header builder in maverick-50.41.1.0.bin
PACKET_HEADER_BUILDER_VA = 0x00098BFC  # file offset 0x4fbfc

# Expected exact 7 wrapper call sites -> serializer entries and transmitted revisions
EXPECTED_PACKET_WRAPPERS: tuple[dict[str, Any], ...] = (
    {
        "revision": 16,
        "revision_label": "R16",
        "wrapper_va": 0x000991EC,
        "bl_header_va": 0x00099208,
        "serializer_va": 0x000989C8,
    },
    {
        "revision": 17,
        "revision_label": "R17",
        "wrapper_va": 0x00099308,
        "bl_header_va": 0x00099322,
        "serializer_va": 0x0009883A,
    },
    {
        "revision": 18,
        "revision_label": "R18",
        "wrapper_va": 0x00098C48,
        "bl_header_va": 0x00098C62,
        "serializer_va": 0x00098294,
    },
    {
        "revision": 20,
        "revision_label": "R20",
        "wrapper_va": 0x00098D60,
        "bl_header_va": 0x00098D7C,
        "serializer_va": 0x0009856C,
    },
    {
        "revision": 21,
        "revision_label": "R21",
        "wrapper_va": 0x00098E80,
        "bl_header_va": 0x00098E9C,
        "serializer_va": 0x00098694,
    },
    {
        "revision": 22,
        "revision_label": "R22",
        "wrapper_va": 0x00098FA0,
        "bl_header_va": 0x00098FBC,
        "serializer_va": 0x000987E0,
    },
    {
        "revision": 26,
        "revision_label": "R26",
        "wrapper_va": 0x000990CC,
        "bl_header_va": 0x000990E2,
        "serializer_va": 0x0009879E,
    },
)

UNIMPLEMENTED_REVISIONS = (9, 12, 19, 24, 25, 28)

EXPECTED_STRING_ANCHORS: dict[str, dict[str, Any]] = {
    "invalid_step_activity": {
        "file_offset": 0x0D2D9C,
        "va": 0x0011BD9C,
        "needle": b"Invalid step activity classification: %u",
    },
    "xgb_fit_model_node_guard": {
        "file_offset": 0x108D7C,
        "va": 0x00151D7C,
        "needle": b"REACHED INVALID XGB FD QUAL MODEL NODE",
    },
    "strap_fit_detector_reset": {
        "file_offset": 0x108B35,
        "va": 0x00151B35,
        "needle": b"STRAP_FIT_DETECTOR V%d: Reset Motion Detector, Walk Only Mode=%u",
    },
    "sleepflag_wake_to_still": {
        "file_offset": 0x10AD1F,
        "va": 0x00153D1F,
        "needle": b"SLEEPFLAG: moving from state 'WAKE' to 'STILL'",
    },
    "sleepflag_still_to_sleep": {
        "file_offset": 0x10AD8B,
        "va": 0x00153D8B,
        "needle": b"SLEEPFLAG: moving from state 'STILL' to 'SLEEP'",
    },
    "sleepflag_still_to_wake": {
        "file_offset": 0x10ADF6,
        "va": 0x00153DF6,
        "needle": b"SLEEPFLAG: moving from state 'STILL' to 'WAKE'",
    },
    "sleepflag_sleep_to_up": {
        "file_offset": 0x10AE61,
        "va": 0x00153E61,
        "needle": b"SLEEPFLAG: moving from state 'SLEEP' to 'UP'",
    },
    "sleepflag_up_to_sleep": {
        "file_offset": 0x10AECA,
        "va": 0x00153ECA,
        "needle": b"SLEEPFLAG: moving from state 'UP' to 'SLEEP'",
    },
    "sleepflag_up_to_wake": {
        "file_offset": 0x10AF32,
        "va": 0x00153F32,
        "needle": b"SLEEPFLAG: moving from state 'UP' to 'WAKE'",
    },
    "sleepflag_invalid_fallback": {
        "file_offset": 0x10AF99,
        "va": 0x00153F99,
        "needle": b"SLEEPFLAG: reached invalid state, reverting to state 'WAKE'",
    },
    "imu_src_change_event_124": {
        "file_offset": 0x0D17E7,
        "va": 0x0011A7E7,
        "needle": b"IMU sensor collection src changed to: %d. Backlog: %.1f",
    },
    "sigproc_psnr_ab": {
        "file_offset": 0x0D5CAE,
        "va": 0x0011ECAE,
        "needle": b"pSNR A %d, pSNR B %d, hr_switching_state %d",
    },
    "mock_exercise_cli_mode": {
        "file_offset": 0x0D5D4B,
        "va": 0x0011ED4B,
        "needle": b"EXERCISE",
    },
    "pconf_pdaf_walk_det": {
        "file_offset": 0x1672E0,
        "va": 0x001B02E0,
        "needle": b"enable_pdaf_walk_det",
    },
    "pconf_maverick_model": {
        "file_offset": 0x167308,
        "va": 0x001B0308,
        "needle": b"enable_maverick_model",
    },
    "pconf_passive_strap_fit_gen5": {
        "file_offset": 0x167380,
        "va": 0x001B0380,
        "needle": b"enable_passive_strap_fit_gen5",
    },
}


def sha256_bytes(payload: bytes) -> str:
    """Return lowercase hexadecimal SHA-256 digest for bytes."""
    return hashlib.sha256(payload).hexdigest()


def encode_thumb2_bl(pc_va: int, target_va: int) -> bytes:
    """Encode a 32-bit Thumb-2 BL instruction (T1 encoding) for unit testing."""
    offset = (target_va & ~1) - (pc_va + 4)
    if offset < -(1 << 24) or offset >= (1 << 24) or (offset & 1):
        raise ValueError(f"BL offset out of range: {offset:#x}")
    uoff = offset & 0x01FFFFFF
    s = (uoff >> 24) & 1
    i1 = (uoff >> 23) & 1
    i2 = (uoff >> 22) & 1
    imm10 = (uoff >> 12) & 0x3FF
    imm11 = (uoff >> 1) & 0x7FF
    j1 = (~(i1 ^ s)) & 1
    j2 = (~(i2 ^ s)) & 1
    hw1 = 0xF000 | (s << 10) | imm10
    hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def decode_thumb2_bl(hw1: int, hw2: int, pc_va: int) -> int | None:
    """Decode a 32-bit Thumb-2 BL instruction target VA, or None if not BL."""
    # T1 encoding: hw1[15:11] == 0b11110, hw2[15:12] in {0b1111, 0b1101} (bit14=1, bit12=1)
    if (hw1 & 0xF800) != 0xF000 or (hw2 & 0xD000) != 0xD000:
        return None
    s = (hw1 >> 10) & 1
    imm10 = hw1 & 0x3FF
    j1 = (hw2 >> 13) & 1
    j2 = (hw2 >> 11) & 1
    imm11 = hw2 & 0x7FF
    i1 = (~(j1 ^ s)) & 1
    i2 = (~(j2 ^ s)) & 1
    imm32 = (s << 24) | (i1 << 23) | (i2 << 22) | (imm10 << 12) | (imm11 << 1)
    if s:
        imm32 -= 1 << 25
    return ((pc_va + 4) + imm32) & 0xFFFFFFFE


def find_bl_callers(
    image: bytes,
    target_va: int,
    rebase_offset: int = REBASE_OFFSET,
    scan_end: int | None = None,
) -> list[dict[str, int]]:
    """Scan Thumb code bytes in image for 32-bit BL instructions calling target_va."""
    limit = len(image) if scan_end is None else min(scan_end, len(image))
    hits: list[dict[str, int]] = []
    target_norm = target_va & 0xFFFFFFFE
    for off in range(0, max(0, limit - 3), 2):
        hw1, hw2 = struct.unpack_from("<HH", image, off)
        va = off + rebase_offset
        dst = decode_thumb2_bl(hw1, hw2, va)
        if dst == target_norm:
            hits.append({"file_offset": off, "va": va, "target_va": dst})
    return hits


def verify_sensor_packet_census(
    image: bytes,
    rebase_offset: int = REBASE_OFFSET,
    code_limit: int = 0x100000,
) -> dict[str, Any]:
    """Verify the exact 7 callers of common packet header builder 0x00098bfc."""
    call_sites = find_bl_callers(
        image,
        PACKET_HEADER_BUILDER_VA,
        rebase_offset=rebase_offset,
        scan_end=code_limit,
    )
    found_vas = {c["va"] for c in call_sites}
    wrapper_results: list[dict[str, Any]] = []
    for spec in EXPECTED_PACKET_WRAPPERS:
        bl_present = spec["bl_header_va"] in found_vas
        # Each wrapper calls 0x098bfc and then calls its serializer shortly afterward
        win_start = spec["bl_header_va"] + 4 - rebase_offset
        win_end = min(len(image) - 4, win_start + 0x40)
        serializer_called = False
        for off in range(max(0, win_start), max(0, win_end), 2):
            hw1, hw2 = struct.unpack_from("<HH", image, off)
            dst = decode_thumb2_bl(hw1, hw2, off + rebase_offset)
            if dst == (spec["serializer_va"] & 0xFFFFFFFE):
                serializer_called = True
                break
        wrapper_results.append(
            {
                **spec,
                "bl_header_found": bl_present,
                "serializer_bl_found": serializer_called,
            }
        )

    expected_vas = {s["bl_header_va"] for s in EXPECTED_PACKET_WRAPPERS}
    exact_match = (
        len(call_sites) == len(EXPECTED_PACKET_WRAPPERS)
        and found_vas == expected_vas
        and all(w["bl_header_found"] and w["serializer_bl_found"] for w in wrapper_results)
    )
    return {
        "header_builder_va": PACKET_HEADER_BUILDER_VA,
        "header_builder_file_offset": PACKET_HEADER_BUILDER_VA - rebase_offset,
        "total_bl_callers": len(call_sites),
        "call_sites": call_sites,
        "wrappers": wrapper_results,
        "exact_7_revision_match": exact_match,
        "absent_revisions": list(UNIMPLEMENTED_REVISIONS),
    }


def verify_string_anchors(
    image: bytes,
    rebase_offset: int = REBASE_OFFSET,
) -> dict[str, dict[str, Any]]:
    """Verify key diagnostic and PCONF anchor strings at their expected file offsets."""
    results: dict[str, dict[str, Any]] = {}
    for key, spec in EXPECTED_STRING_ANCHORS.items():
        off = int(spec["file_offset"])
        needle = bytes(spec["needle"])
        window = image[off : off + len(needle)]
        matched = window == needle
        all_offsets: list[int] = []
        pos = 0
        while True:
            idx = image.find(needle, pos)
            if idx == -1:
                break
            all_offsets.append(idx)
            pos = idx + 1
        results[key] = {
            "expected_file_offset": off,
            "expected_va": off + rebase_offset,
            "matched_at_expected_offset": matched,
            "total_occurrences": len(all_offsets),
            "file_offsets": all_offsets,
        }
    return results


def verify_r18_and_r22_constants(
    image: bytes,
    rebase_offset: int = REBASE_OFFSET,
) -> dict[str, Any]:
    """Verify key literal constants in R18/motion spectral DSP/STRAP_FIT paths."""
    checks = {
        "b4074_ratio_thresh_1_666": (0x06CAB0, 1.6660000085830688),
        "b4074_low_freq_thresh_0_6": (0x06CAB4, 0.6000000238418579),
        "b4074_harmonic_cap_573_bpm": (0x06CDD0, 573.0),
        "b4074_fallback_zero": (0x06CDDC, 0.0),
    }
    out: dict[str, Any] = {}
    for name, (off, expected) in checks.items():
        if off + 4 <= len(image):
            val = struct.unpack_from("<f", image, off)[0]
            out[name] = {
                "file_offset": off,
                "va": off + rebase_offset,
                "float32": val,
                "matches": abs(val - expected) < 1e-6,
            }
        else:
            out[name] = {"file_offset": off, "va": off + rebase_offset, "matches": False}
    return out


def generate_ghidra_command(
    ghidra_headless: Path,
    project_dir: Path,
    project_name: str,
    script_path: Path,
    script_name: str,
) -> list[str]:
    """Build read-only Ghidra analyzeHeadless invocation arguments."""
    return [
        str(ghidra_headless),
        str(project_dir),
        project_name,
        "-process",
        "maverick-50.41.1.0.bin",
        "-readOnly",
        "-noanalysis",
        "-scriptPath",
        str(script_path),
        "-postScript",
        script_name,
    ]


def audit_firmware(
    firmware_path: Path,
    zbin_path: Path | None = None,
) -> dict[str, Any]:
    """Execute complete read-only static verification report on Maverick 50.41.1.0."""
    raw = firmware_path.read_bytes()
    actual_sha = sha256_bytes(raw)
    report: dict[str, Any] = {
        "firmware_path": str(firmware_path),
        "firmware_version": "50.41.1.0",
        "rebase_offset": REBASE_OFFSET,
        "size_bytes": len(raw),
        "size_matches": len(raw) == EXPECTED_BIN_SIZE,
        "sha256": actual_sha,
        "sha256_matches": actual_sha == EXPECTED_BIN_SHA256,
        "packet_census": verify_sensor_packet_census(raw),
        "string_anchors": verify_string_anchors(raw),
        "dsp_constants": verify_r18_and_r22_constants(raw),
        "classification_boundary": {
            "firmware_general_sport_classifier_present": False,
            "on_band_classifiers_present": [
                "ICM-45686 EDMP hardware step/gait (0..2, fallback 0xff -> R18[55] / R22 v4)",
                "STRAP_FIT_DETECTOR XGBoost fit quality (0..3 -> 0x0af1dc / 0x0af7e0)",
                "SLEEPFLAG 4-state motion/sleep FSM (WAKE/STILL/SLEEP/UP -> 0x0afbbc -> R18[27] bits 5..6)",
                "Optical signal-quality 29-tree ensemble (0x0aeaec -> 0x0ad668 -> R18[32])",
                "HR LSTM/CNN estimator (0x0babc8 <- 0x0ac6ec)",
            ],
            "outbound_motion_evidence": [
                "R18 (0x098294): HW step/cadence/gait + spectral motion feature inner[97]",
                "R21 (0x098694): raw 100 Hz 3-axis accel + 3-axis gyro (verified on physical MG 50.44.1.0)",
                "R22 (0x0b17ec..0x0b1bec -> 0x0987e0): compressed IBIs, tag2 motion code, tag4 steps",
            ],
        },
    }
    if zbin_path is not None and zbin_path.exists():
        zraw = zbin_path.read_bytes()
        zsha = sha256_bytes(zraw)
        report["zbin"] = {
            "path": str(zbin_path),
            "size_bytes": len(zraw),
            "size_matches": len(zraw) == EXPECTED_ZBIN_SIZE,
            "sha256": zsha,
            "sha256_matches": zsha == EXPECTED_ZBIN_SHA256,
        }
    return report


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Read-only static audit for WHOOP Maverick 50.41.1.0 sport classification boundary."
    )
    parser.add_argument(
        "--firmware",
        type=Path,
        default=Path(r"C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin"),
        help="Path to expanded maverick-50.41.1.0.bin reference image",
    )
    parser.add_argument(
        "--zbin",
        type=Path,
        default=None,
        help="Optional path to compressed maverick-50.41.1.0.zbin archive",
    )
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if not args.firmware.exists():
        print(f"ERROR: Firmware binary not found: {args.firmware}", file=sys.stderr)
        return 2
    report = audit_firmware(args.firmware, zbin_path=args.zbin)
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(f"Firmware: {report['firmware_version']} ({report['size_bytes']} bytes)")
        print(f"SHA256:   {report['sha256']} (matches={report['sha256_matches']})")
        census = report["packet_census"]
        print(
            f"0x098bfc callers: {census['total_bl_callers']} "
            f"(exact_7_revision_match={census['exact_7_revision_match']})"
        )
        for w in census["wrappers"]:
            print(
                f"  {w['revision_label']} (0x{w['revision']:02x}): "
                f"wrapper=0x{w['wrapper_va']:08x} bl=0x{w['bl_header_va']:08x} "
                f"serializer=0x{w['serializer_va']:08x} ok={w['bl_header_found'] and w['serializer_bl_found']}"
            )
        anchor_ok = sum(1 for v in report["string_anchors"].values() if v["matched_at_expected_offset"])
        print(f"String anchors matched: {anchor_ok}/{len(report['string_anchors'])}")
        const_ok = sum(1 for v in report["dsp_constants"].values() if v["matches"])
        print(f"DSP constants matched:  {const_ok}/{len(report['dsp_constants'])}")
    ok = (
        report["size_matches"]
        and report["sha256_matches"]
        and report["packet_census"]["exact_7_revision_match"]
        and all(v["matched_at_expected_offset"] for v in report["string_anchors"].values())
        and all(v["matches"] for v in report["dsp_constants"].values())
    )
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
