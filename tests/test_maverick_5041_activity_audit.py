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

    # Plant DSP, orientation, and SW-step float32 literals
    import struct

    struct.pack_into("<f", img, 0x06CAB0, 1.6660000085830688)
    struct.pack_into("<f", img, 0x06CAB4, 0.6000000238418579)
    struct.pack_into("<f", img, 0x06CDD0, 573.0)
    struct.pack_into("<f", img, 0x06CDDC, 0.0)
    struct.pack_into("<f", img, 0x05941C, 1.0 / 4096.0)
    struct.pack_into("<f", img, 0x069684, 0.20000000298023224)
    struct.pack_into("<f", img, 0x069688, 0.11999999731779099)
    struct.pack_into("<f", img, 0x06968C, 0.10000000149011612)
    struct.pack_into("<f", img, 0x073600, 0.699999988079071)
    struct.pack_into("<f", img, 0x073604, 0.23999999463558197)

    # Plant PCONF entries
    pconf_entries = {
        0: b"sigproc_wear_detect",
        8: b"general_ab_test",
        9: b"enable_r22_packets",
        20: b"enable_pdaf_walk_det",
        21: b"enable_maverick_model",
        24: b"enable_passive_strap_fit_gen5",
        30: b"enable_rocky2",
    }
    for idx, label in pconf_entries.items():
        off = audit.PCONF_TABLE_FILE_OFFSET + idx * audit.PCONF_ENTRY_STRIDE
        img[off : off + len(label) + 1] = label + b"\x00"

    # Plant 51->32->32->1 & 45->15->10->10->1 parameter signatures + a BLX r3 site
    struct.pack_into("<2f", img, 0x162010, -6.336701, -0.132917)
    struct.pack_into("<2f", img, 0x10B1A8, -1.1332254, 0.4344278)
    struct.pack_into("<H", img, 0x001000, 0x4798)  # BLX r3
    # Plant Phase 3 spectral saturator call (0x000a31a8 -> BL 0x000a8b24) & cmp r0, #0xff at 0x05fb24
    write_bl(0x000A31A8, 0x000A8B24)
    img[0x05FB24 : 0x05FB26] = b"\xff\x28"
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

        pconf = audit.verify_pconf_table(synthetic)
        assert pconf["expected_flags_matched"] is True

        models = audit.verify_embedded_models(synthetic)
        assert models["all_verified_models_matched"] is True

        blx = audit.scan_indirect_blx_sites(synthetic, scan_end=0x002000)
        assert any(s["file_offset"] == 0x001000 and s["register"] == "r3" for s in blx["sample_sites"])

        p3 = audit.verify_phase3_spectral_clamp_and_scheduler(synthetic)
        assert p3["r18_spectral_clamp_bl_matched"] is True
        assert p3["clamp_u8_signature_matched"] is True


    def test_negative_fixtures_reject_tampered_bl_blx_and_pconf(self) -> None:
        tampered = _build_synthetic_firmware()
        # Overwrite R18 packet header BL with NOPs -> breaks exact 7 revision match
        tampered[0x00098C62 - audit.REBASE_OFFSET : 0x00098C62 - audit.REBASE_OFFSET + 4] = b"\x00\xbf\x00\xbf"
        census = audit.verify_sensor_packet_census(bytes(tampered))
        assert census["exact_7_revision_match"] is False
        assert census["total_bl_callers"] == 6

        # Place 0x4798 inside second halfword of 32-bit Thumb-2 BL -> must NOT false-trigger BLX scanner
        buf = bytearray(0x200)
        buf[0:4] = bytes.fromhex("00f09847")  # 32-bit opcode hw1=0xF000, hw2=0x4798
        blx = audit.scan_indirect_blx_sites(bytes(buf), scan_end=0x200)
        assert blx["site_count"] == 0

        # Corrupt PCONF entry name -> must fail expected_flags_matched
        tampered_pconf = _build_synthetic_firmware()
        off = audit.PCONF_TABLE_FILE_OFFSET + 21 * audit.PCONF_ENTRY_STRIDE
        tampered_pconf[off : off + 6] = b"broken"
        assert audit.verify_pconf_table(bytes(tampered_pconf))["expected_flags_matched"] is False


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
        assert report["phase3_spectral_and_clamp_checks"]["r18_spectral_clamp_bl_matched"] is True
        assert report["phase3_spectral_and_clamp_checks"]["clamp_u8_signature_matched"] is True
        assert report["pconf_table"]["expected_flags_matched"] is True
        assert report["embedded_models"]["all_verified_models_matched"] is True
        assert report["indirect_blx_scan"]["site_count"] > 0
        boundary = report["classification_boundary"]
        assert boundary["verdict_status"] == "evidence_qualified_no_direct_sport_classifier_found"
        assert boundary["direct_bl_general_sport_producer_found"] is False
        assert "firmware_general_sport_classifier_present" not in boundary
        if "zbin" in report:
            assert report["zbin"]["size_matches"] is True
            assert report["zbin"]["sha256_matches"] is True
