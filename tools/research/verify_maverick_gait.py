"""Offline checks of the gait and APEX paths in the pinned Maverick reference.

Accepts the owner's 50.41.1.0 ZBIN or its expanded image. No device operations.
All instruction locations are file offsets. No firmware bytes are exported.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import zlib


PACKED = (1152584, "1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04")
IMAGE = (1734960, "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80")
FLASH_BIAS = 0x49000


def require(ok, message):
    if not ok:
        raise ValueError(message)


def payload(data):
    require(len(data) >= 512, "Short reference header")
    crc, size = struct.unpack_from("<II", data)
    body = data[512:]
    require(len(body) == size and zlib.crc32(body) == crc, "Invalid payload size or CRC")
    return body


def reference(data):
    if len(data) == PACKED[0]:
        require(hashlib.sha256(data).hexdigest() == PACKED[1], "Different ZBIN")
        reader = zlib.decompressobj(31)
        data = reader.decompress(payload(data), IMAGE[0] + 1)
        require(reader.eof and reader.unused_data == bytes(2), "Unexpected gzip member")
    require(len(data) == IMAGE[0] and hashlib.sha256(data).hexdigest() == IMAGE[1],
            "Different expanded image")
    payload(data)
    return data


def target(data, pc, link=True):
    """Resolve Thumb BL or unconditional B.W, including negative displacements."""
    a, b = struct.unpack_from("<HH", data, pc)
    require(a & 0xF800 == 0xF000 and b & 0xD000 == (0xD000 if link else 0x9000),
            f"Unexpected branch at {pc:#x}")
    s = (a >> 10) & 1
    i1 = 1 ^ s ^ ((b >> 13) & 1)
    i2 = 1 ^ s ^ ((b >> 11) & 1)
    delta = (i1 << 23) | (i2 << 22) | ((a & 1023) << 12) | ((b & 2047) << 1)
    return pc + 4 + delta - (s << 24)


def literal(data, pc, reg):
    insn, = struct.unpack_from("<H", data, pc)
    require(insn >> 8 == 0x48 + reg, f"Wrong literal register at {pc:#x}")
    address = ((pc + 4) & ~3) + (insn & 255) * 4
    ptr, = struct.unpack_from("<I", data, address)
    require(FLASH_BIAS <= ptr < FLASH_BIAS + len(data), "Unmapped literal")
    return ptr - FLASH_BIAS


def checks(data, sites):
    for pc, value in sites.items():
        width = 2 if value <= 65535 else 4
        actual = int.from_bytes(data[pc:pc+width], "little")
        require(actual == value, f"Unexpected instruction at {pc:#x}")


def rates(data):
    # The zero / nonzero switch selects indexes 2 / 4. The configuration
    # accepts only these two indexes and uses rows of six bytes each.
    checks(data, {0x1BFD2: 0x1E06, 0x1BFD6: 0xBF14, 0x1BFD8: 0x2004, 0x1BFDA: 0x2002,
                  0x1BFF4: 0x2E00, 0x1BFF6: 0xBF08, 0x1BFF8: 0x460D,
                  0x1D266: 0x2802, 0x1D26E: 0x80CBF000, 0x1D272: 0x2804,
                  0x1D274: 0x80CAF040, 0x1D278: 0x2601, 0x1D408: 0x2600, 0x1D40A: 0xE736,
                  0x1D28C: 0x4014F831, 0x1D2CA: 0x2006, 0x1D2CC: 0x3006FB00,
                  0x1CAC4: 0x7800, 0x79A70: 0x2027, 0x79A7E: 0x0307F023,
                  0x79A82: 0x0104EA43, 0x79A8C: 0x2027, 0x79AA4: 0x2027,
                  0x79AB4: 0x0407F004, 0x79AB8: 0x2C05, 0x1D356: 0x1011F830})
    for pc, register, label in [(0x1BFEE, 5, b"boosted\0"), (0x1BFF2, 1, b"baseline\0"),
                                (0x1D290, 1, b"%6llu: %s: change_apex_odr -> %u Hz"),
                                (0x1D36A, 1, b"%6llu: %s: change_apex_odr applied:")]:
        require(data.startswith(label, literal(data, pc, register)), "Rate label mismatch")
    lut = literal(data, 0x1D28A, 1)
    require(lut == literal(data, 0x1D34A, 0), "Different request and readback tables")
    hz = struct.unpack_from("<6H", data, lut)
    require(hz == (25, 50, 100, 200, 400, 800), "Unexpected rate table")
    configs = literal(data, 0x1D2C8, 3)
    require(configs == literal(data, 0x1CDD0, 0), "Different initialization profile")
    require((data[configs], data[configs + 6]) == (2, 4), "Profile code mismatch")
    return {"baseline_hz": hz[data[configs]], "boosted_hz": hz[data[configs + 6]]}


def audit(data):
    image = reference(data)
    links = {
        0x1BFDC: 0x1D264, 0x1CDD2: 0x1CAC0, 0x1D2D0: 0x1CAC0, 0x1CAC6: 0x79A66,
        0x79A76: 0x1C216, 0x79A8E: 0x1C242, 0x79AAA: 0x1C216, 0x1D320: 0x79A98,
        0x4C066: 0x4EC24, 0x4EC3C: 0x1BF3C, 0x1C5E0: 0x79B44, 0x1C5EA: 0x79B4C,
    }
    tails = {0x1BF3C: 0x1C59C, 0x79B48: 0x1C30C, 0x79B50: 0x1C30C, 0x1C30C: 0x1C1EE}
    for link, sites in [(True, links), (False, tails)]:
        for pc, expected in sites.items():
            require(target(image, pc, link) == expected, f"Different call at {pc:#x}")
    # Read cadence and activity from adjacent indirect selectors, pack the
    # returned bytes at +2/+3, then copy the word into the acquisition context.
    checks(image, {0x79B46: 0x209F, 0x79B4E: 0x20A0, 0x1C1FC: 0x207C, 0x1C20C: 0x207E,
                   0x1C5DC: 0x0002F10D, 0x1C5E6: 0x0003F10D, 0x1C5F4: 0x8023,
                   0x1C5F6: 0x3002F89D, 0x1C5FA: 0x70A3, 0x1C5FC: 0x3003F89D,
                   0x1C600: 0x70E3, 0x4C060: 0x50AAF500, 0x4C064: 0x3014,
                   0x4EC42: 0xB998, 0x4EC48: 0x9800, 0x4EC4E: 0x04BEF8C4})
    # R18 frame+59/+63 equals inner+51/+55. Class values above 2
    # branch to the invalid path. R22 tag 6 has a separate unfiltered copy.
    checks(image, {0x4F342: 0x5280F507, 0x4F35C: 0x1A14F892, 0x4F360: 0x103BF8A4,
                   0x4F36E: 0x6A15F892, 0x4F372: 0x2E02, 0x4F374: 0x8094F200,
                   0x4F378: 0x603FF884, 0x4F4FA: 0x23FF, 0x4F4FC: 0x303FF884,
                   0x68B4C: 0x5080F503, 0x68B62: 0x3A15F890, 0x68B66: 0x7113,
                   0x68B68: 0x3A14F890, 0x68B6C: 0x309FF8A2})
    return {"reference": "50.41.1.0", "expanded_sha256": IMAGE[1], "apex": rates(image),
            "verified_direct_branches": len(links) + len(tails),
            "cadence": {"selector": "0x9f", "r18_inner": 51, "r22_tag6_body": 159},
            "gait": {"selector": "0xa0", "r18_inner": 55, "r22_tag6_body": 4},
            "installed_version_verified": False, "general_sport_id_verified": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    args = parser.parse_args()
    with args.reference.open("rb") as file:
        print(json.dumps(audit(file.read(IMAGE[0] + 1)), indent=2))
