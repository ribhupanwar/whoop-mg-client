"""Unit and optional firmware-reference tests for maverick_5041_activity_audit."""

from __future__ import annotations

import os
from pathlib import Path
import unittest

from tools.research import maverick_5041_activity_audit as audit


def _build_synthetic_firmware() -> bytearray:
    """Create a sparse synthetic image exercising Thumb-2 BL, string, and float checks."""
    img = bytearray(0x170000)

    def write_bl(va: int, target_va: int) -> None:
        off = va - audit.REBASE_OFFSET
        img[off : off + 4] = audit.encode_thumb2_bl(va, target_va)

    # Encode exact 7 callers to PACKET_HEADER_BUILDER_VA + their serializer calls
    for spec in audit.EXPECTED_PACKET_WRAPPERS:
        write_bl(spec["bl_header_va"], audit.PACKET_HEADER_BUILDER_VA)
        write_bl(spec["bl_header_va"] + 8, spec["serializer_va"])

    # Plant expected string anchors
    for spec in audit.EXPECTED_STRING_ANCHORS.values():
        off = spec["file_offset"]
        needle = spec["needle"]
        img[off : off + len(needle) + 1] = needle + b"\x00"

    # Plant DSP float32 literals
    import struct

    struct.pack_into("<f", img, 0x06CAB0, 1.6660000085830688)
    struct.pack_into("<f", img, 0x06CAB4, 0.6000000238418579)
    struct.pack_into("<f", img, 0x06CDD0, 573.0)
    struct.pack_into("<f", img, 0x06CDDC, 0.0)
    return img


class Maverick5041ActivityAuditTests(unittest.TestCase):
    def test_thumb2_bl_roundtrip_forward_and_backward(self) -> None:
        for pc_va, target_va in [
            (0x00098C62, 0x00098BFC),
            (0x00099322, 0x00098BFC),
            (0x000904AA, 0x000A1DD8),
        ]:
            encoded = audit.encode_thumb2_bl(pc_va, target_va)
            hw1, hw2 = int.from_bytes(encoded[:2], "little"), int.from_bytes(encoded[2:], "little")
            assert audit.decode_thumb2_bl(hw1, hw2, pc_va) == (target_va & ~1)


    def test_decode_thumb2_bl_rejects_non_bl_instruction(self) -> None:
        # MOVS r0, #0 ; NOP
        assert audit.decode_thumb2_bl(0x2000, 0xBF00, 0x00050000) is None


    def test_synthetic_census_strings_and_constants(self) -> None:
        synthetic = bytes(_build_synthetic_firmware())
        census = audit.verify_sensor_packet_census(synthetic)
        assert census["total_bl_callers"] == 7
        assert census["exact_7_revision_match"] is True
        assert census["absent_revisions"] == [9, 12, 19, 24, 25, 28]

        anchors = audit.verify_string_anchors(synthetic)
        assert all(v["matched_at_expected_offset"] for v in anchors.values())

        consts = audit.verify_r18_and_r22_constants(synthetic)
        assert all(v["matches"] for v in consts.values())


    def test_generate_ghidra_command_includes_readonly_flags(self) -> None:
        cmd = audit.generate_ghidra_command(
            Path(r"C:\ghidra\support\analyzeHeadless.bat"),
            Path(r"C:\projects"),
            "Maverick_50_41_Base49000",
            Path(r"C:\scripts"),
            "audit.py",
        )
        assert "-readOnly" in cmd
        assert "-noanalysis" in cmd
        assert "maverick-50.41.1.0.bin" in cmd


    def test_local_maverick_50_41_binary_when_present(self) -> None:
        fw = Path(os.environ.get("WHOOP_FW_50_41", r"C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin"))
        if not fw.exists():
            self.skipTest("Local Maverick 50.41.1.0 firmware image not present")
        zbin = fw.with_suffix(".zbin")
        report = audit.audit_firmware(fw, zbin_path=zbin if zbin.exists() else None)
        assert report["size_matches"] is True
        assert report["sha256_matches"] is True
        assert report["packet_census"]["exact_7_revision_match"] is True
        assert all(v["matched_at_expected_offset"] for v in report["string_anchors"].values())
        assert all(v["matches"] for v in report["dsp_constants"].values())
        if "zbin" in report:
            assert report["zbin"]["size_matches"] is True
            assert report["zbin"]["sha256_matches"] is True
