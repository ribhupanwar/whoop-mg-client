"""Selected static historical-reader checks for the pinned WHOOP 5.83.0 IPA.

No network, vendor code execution, personal records or production changes.
Run with the owner's local IPA. Checks are version-specific, not runtime proof.
"""
import argparse
import hashlib
import struct
import zipfile

PIN = "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e"
WORD_DIGEST = "5a020bde3c17535334baf2603faa14b45483cdbbcf6a00460fc4390ade2f0e11"
WORDS = (
    0x101c53a38, 0x101c53a3c, 0x101c53a40, 0x101c53a44,
    0x101c53a54, 0x101c53a58, 0x101c53a98, 0x101c53a9c, 0x101c53aa0, 0x101c53aa4,
    0x101c53a8c, 0x101c53a90, 0x101c53aa8, 0x101c53aac, 0x101c53abc, 0x101c53ac0,
    0x101c53adc, 0x101c53ae0, 0x101c53b18, 0x101c53b1c, 0x101c53b34, 0x101c53b38,
    0x101c53b88, 0x101c53b8c, 0x101c53bec, 0x101c53bf0,
    0x101c52bbc, 0x101c52dc0, 0x101c52e04, 0x101c52e08, 0x101c52e0c,
    0x101c52e88, 0x101c52e98, 0x101c5b580, 0x101c5b584, 0x101c5b5bc, 0x101c5b5c0,
    0x101c5b3a0, 0x101c5b3a4, 0x101c5b3a8, 0x101c5b3ac, 0x101c5b3b0,
    0x101c5b3b4, 0x101c5b3b8, 0x101c5b3d8, 0x101c5b3dc, 0x101c5b3e0,
    0x101c5b3e4, 0x101c5b3fc,
)
BRANCHES = (
    (0x101c5b084, 0x101c32308), (0x101c5b150, 0x101c539f4),
    (0x101c53a6c, 0x1096f9a04), (0x101c53b30, 0x1096f9a04),
    (0x101c53b98, 0x1096f95b4), (0x101c53c04, 0x1096f9a04),
    (0x101c5bbbc, 0x101c5b4f8), (0x101c5b530, 0x101719134),
    (0x101c5b55c, 0x10171fff4), (0x101c5b578, 0x101c52b90),
    (0x101c52df8, 0x109700220), (0x101c52e10, 0x1005e94bc),
    (0x101c5b3d4, 0x1096f30ec), (0x101c5b424, 0x101c354b0),
    (0x101c33964, 0x101c5b060), (0x101c33b10, 0x101c352ac),
)
LITERALS = (
    (0x109e84dd0, b"id, versionEntityId, packetType, frameRevision, timestampSeconds, timestampSubseconds, payloadCRC, data"),
    (0x109e84cd0, b"data_settings_packets"),
    (0x109e84cb0, b"diagnostics_packets"),
    (0x109e84cf0, b"processed_packets"),
    (0x109e84e40, b"\nWHERE versionEntityId = ?\n  AND "),
    (0x109e84d50, b"(packetType = ? AND frameRevision = ?)"),
    (0x109e84e70, b"\n  AND (timestampSeconds, timestampSubseconds) <= (?, ?)\nORDER BY timestampSeconds, timestampSubseconds\nLIMIT ?"),
)


def branch_target(address, word):
    if word & 0x7c000000 != 0x14000000:
        raise ValueError("Expected direct ARM64 B or BL")
    delta = word & 0x03ffffff
    if delta & 0x02000000:
        delta -= 0x04000000
    return address + 4 * delta


def mapped_reader(data):
    if len(data) < 32 or data[:4] != b"\xcf\xfa\xed\xfe":
        raise ValueError("Expected little-endian Mach-O 64-bit image")
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    if 32 + sizeofcmds > len(data):
        raise ValueError("Truncated load commands")
    p = 32
    segments = []
    for _ in range(ncmds):
        if p + 8 > 32 + sizeofcmds:
            raise ValueError("Truncated command")
        cmd, size = struct.unpack_from("<II", data, p)
        if size < 8 or p + size > 32 + sizeofcmds:
            raise ValueError("Invalid command length")
        if cmd == 0x19:
            if size < 72:
                raise ValueError("Truncated segment")
            va, _, fileoff, filesize = struct.unpack_from("<QQQQ", data, p + 24)
            if fileoff + filesize > len(data):
                raise ValueError("Truncated file-backed segment")
            segments.append((va, fileoff, filesize))
        p += size

    def read(address, count):
        if count <= 0:
            raise ValueError("Invalid read size")
        for va, offset, length in segments:
            if va <= address and address + count <= va + length:
                start = offset + address - va
                return data[start:start + count]
        raise ValueError(f"Address outside file-backed segments: {address:#x}")

    return read


def verify(path):
    with zipfile.ZipFile(path) as archive:
        data = archive.read("Payload/Whoop.app/Whoop")
    if hashlib.sha256(data).hexdigest() != PIN:
        raise ValueError("Main executable identity mismatch")
    read = mapped_reader(data)
    digest = hashlib.sha256()
    for address in WORDS:
        digest.update(struct.pack("<Q", address))
        digest.update(read(address, 4))
    if digest.hexdigest() != WORD_DIGEST:
        raise ValueError("Instruction fingerprint mismatch")
    for address, target in BRANCHES:
        if branch_target(address, struct.unpack("<I", read(address, 4))[0]) != target:
            raise ValueError(f"Branch mismatch at {address:#x}")
    for address, literal in LITERALS:
        if read(address, len(literal) + 1) != literal + b"\0":
            raise ValueError(f"Literal mismatch at {address:#x}")
    return len(WORDS) + len(BRANCHES) + len(LITERALS)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    args = parser.parse_args()
    print(f"{verify(args.ipa)} static checkpoints verified")
