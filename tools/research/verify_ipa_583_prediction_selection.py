"""Pinned, offline checks for WHOOP 5.83.0 prediction-selection provenance.

Checks selected binary evidence; not runtime proof or the general classifier.
"""
import argparse
import hashlib
import struct
import zipfile

PIN = "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e"
WORD_DIGEST = "89d8bad849a218130335db6aac1d26de5e410ae90c887ef756d5f44ece9a2d6d"
WORDS = (
    0x107315408, 0x107315410, 0x107315418, 0x107315484, 0x10731548c, 0x1073154c4,
    0x1073154d4, 0x107315574, 0x107315584, 0x10731559c, 0x1073155b0, 0x1073155b8,
    0x1073155bc, 0x1073155c0, 0x1073155c4, 0x1073155c8, 0x1073155cc, 0x1073155d0,
    0x1073155d4, 0x1072aa670, 0x1072aa674, 0x1072aa68c, 0x1072aa6d4, 0x1072aa70c,
    0x1072aa710, 0x1072aa960, 0x1072aa994, 0x107314c3c, 0x107314d78, 0x107314d84,
    0x107314d88, 0x107314e38, 0x107314e3c, 0x107314e4c,
)
BRANCHES = (
    (0x107314b68, 0x10343d874), (0x107314c40, 0x107315328),
    (0x107315440, 0x10158c690), (0x107315474, 0x10158c690),
    (0x107315500, 0x1096f3020), (0x107315544, 0x1096f3038),
    (0x10731557c, 0x1073102a8), (0x107314d8c, 0x1073120bc),
    (0x107314f48, 0x101ef1494), (0x1072aa688, 0x109700220),
    (0x1072aa6dc, 0x109700220), (0x1072aa978, 0x1000baa88),
    (0x1072aa99c, 0x1096f88dc), (0x10158c6c0, 0x107c0a2b4),
    (0x107c0a2b4, 0x10970cb60),
)
PILLAR = ("id", "title", "scoreText", "startTime", "endTime", "iconUrl",
          "secondaryIconUrl", "status", "type", "activityIdV2", "sportId",
          "during", "isEmpty", "detectedActivityMetadata", "ctaState",
          "_showStartTimeOnTop", "internalName", "destination", "genericInteraction")
OFFSETS = (0, 16, 32, 48, 64, 80, 96, 112, 113, 120, 136, 152, 184,
           192, 208, 209, 216, 232, 288)
EDIT = ("activity", "startTime", "endTime", "location", "fromPrediction")


def branch_target(address, word):
    if word & 0x7c000000 != 0x14000000:
        raise ValueError("Expected direct ARM64 B/BL")
    delta = word & 0x03ffffff
    if delta & 0x02000000:
        delta -= 0x04000000
    return address + 4 * delta


def mapped_reader(data):
    if len(data) < 32 or data[:4] != b"\xcf\xfa\xed\xfe":
        raise ValueError("Expected Mach-O 64-bit image")
    ncmds, length = struct.unpack_from("<II", data, 16)
    if 32 + length > len(data):
        raise ValueError("Truncated load commands")
    segments = []
    p = 32
    for _ in range(ncmds):
        if p + 8 > 32 + length:
            raise ValueError("Truncated command")
        cmd, size = struct.unpack_from("<II", data, p)
        if size < 8 or p + size > 32 + length:
            raise ValueError("Invalid command size")
        if cmd == 0x19:
            if size < 72:
                raise ValueError("Truncated segment")
            va, _, off, count = struct.unpack_from("<QQQQ", data, p + 24)
            if off + count > len(data):
                raise ValueError("Truncated segment data")
            segments.append((va, off, count))
        p += size

    def read(address, count):
        if count <= 0:
            raise ValueError("Invalid read size")
        for va, off, length in segments:
            if va <= address and address + count <= va + length:
                start = off + address - va
                return data[start:start + count]
        raise ValueError(f"Unmapped address {address:#x}")

    return read


def verify_reader(read):
    def relative(address):
        offset = struct.unpack("<i", read(address, 4))[0]
        if not offset:
            raise ValueError("Null relative metadata pointer")
        return address + offset

    def require_literal(address, value):
        if read(address, len(value) + 1) != value + b"\0":
            raise ValueError(f"Literal mismatch at {address:#x}")

    def fields(descriptor, name, names):
        require_literal(relative(descriptor + 8), name.encode())
        table = relative(descriptor + 16)
        stride, count = struct.unpack("<HI", read(table + 10, 6))
        if stride != 12 or count != len(names):
            raise ValueError("Unexpected reflection field inventory")
        types = {}
        for i, field in enumerate(names):
            record = table + 16 + stride * i
            require_literal(relative(record + 8), field.encode())
            types[field] = relative(record + 4)
        return types

    pillar = fields(0x10a9b67ec, "PillarActivityModel", PILLAR)
    fields(0x10aa39d5c, "EditActivity", EDIT)
    during = fields(0x10a9b6788, "PillarActivityDuringModel", ("lower", "upper"))
    for key in ("scoreText", "internalName"):
        require_literal(pillar[key], b"SSSg")
    for key in ("lower", "upper"):
        require_literal(during[key], b"SS")
    if struct.unpack("<19I", read(0x10b68af38 + 16, 76)) != OFFSETS:
        raise ValueError("Pillar field-offset vector mismatch")
    require_literal(0x10a0ebab8, b"dateFromString:")
    fingerprint = hashlib.sha256()
    for address in WORDS:
        fingerprint.update(struct.pack("<Q", address))
        fingerprint.update(read(address, 4))
    if fingerprint.hexdigest() != WORD_DIGEST:
        raise ValueError("Instruction fingerprint mismatch")
    for address, target in BRANCHES:
        if branch_target(address, struct.unpack("<I", read(address, 4))[0]) != target:
            raise ValueError(f"Branch mismatch at {address:#x}")
    return {
        "word_locations": len(WORDS),
        "direct_branches": len(BRANCHES),
        "reflected_fields": len(PILLAR) + len(EDIT) + len(during),
        "pillar_offset_vector": True,
        "string_types": 4,
        "date_selector_literal": True,
    }


def verify_binary(data):
    if hashlib.sha256(data).hexdigest() != PIN:
        raise ValueError("Main executable identity mismatch")
    return verify_reader(mapped_reader(data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    args = parser.parse_args()
    with zipfile.ZipFile(args.ipa) as archive:
        print(verify_binary(archive.read("Payload/Whoop.app/Whoop")))
