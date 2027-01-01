"""Synthetic DEX table tests for the pinned activity result checks."""
import os
import struct
import tempfile
import unittest

from tools.android_activity_result_trace import Dex, audit


def sample():
    blob = bytearray(240)
    blob[:8] = b"dex\n039\0"
    struct.pack_into("<4I", blob, 56, 2, 112, 1, 120)
    struct.pack_into("<4I", blob, 80, 1, 124, 1, 132)
    struct.pack_into("<III", blob, 112, 152, 160, 0)
    for off in (124, 132):
        struct.pack_into("<HHI", blob, off, 0, 0, 1)
    blob[152:157] = b"\x03Lx;\0"
    blob[160:167] = b"\x05label\0"
    for pos, op, index in [(170, 0x1A, 1), (174, 0x1C, 0), (178, 0x54, 0),
                           (182, 0x6E, 0), (188, 0x70, 1)]:
        struct.pack_into("<BBH", blob, pos, op, 0, index)
    return blob


class AndroidActivityResultTests(unittest.TestCase):
    def test_distinguishes_table_kinds_and_resolves_owner(self):
        dex = Dex(sample())
        for pos, op, expected in [(170, 0x1A, "label"), (174, 0x1C, "Lx;"),
                                  (178, 0x54, "Lx;.label"), (182, 0x6E, "Lx;.label")]:
            dex.ref(pos, op, expected)
        with self.assertRaises(ValueError):
            dex.ref(182, 0x6E, "Ly;.label")

    def test_rejects_wrong_opcode_index_and_alignment(self):
        dex = Dex(sample())
        for pos, op in [(178, 0x6E), (188, 0x70), (171, 0x00), (240, 0x1A)]:
            with self.assertRaises(ValueError):
                dex.ref(pos, op, "Lx;.label")

    def test_rejects_overlong_strings_and_truncated_tables(self):
        blob = sample()
        blob[160:165] = b"\x80" * 5
        with self.assertRaises(ValueError):
            Dex(blob).string(1)
        with self.assertRaises(ValueError):
            Dex(blob[:130])

    def test_const4_signed_and_register_sensitive(self):
        blob = sample()
        for n in range(-8, 8):
            blob[202:204] = bytes([0x12, (n & 15) << 4 | 3])
            self.assertEqual(Dex(blob).constant(202, 3), n)
        with self.assertRaises(ValueError):
            Dex(blob).constant(202, 2)

    def test_unpinned_archive_is_rejected_before_parsing(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "wrong.apkm")
            with open(path, "wb") as output:
                output.write(b"placeholder")
            with self.assertRaisesRegex(ValueError, "hash"):
                audit(path)
