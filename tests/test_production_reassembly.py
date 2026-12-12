import unittest

from whoop.framing import build_frame
from whoop.windows_bridge import BridgeState

CMD_UUID = "fd4b0003-cce1-4033-93ce-002d5875f58a"
EVT_UUID = "fd4b0004-cce1-4033-93ce-002d5875f58a"


def _framed(inner):
    return build_frame(inner)


class TestProductionPerCharacteristicReassembly(unittest.TestCase):
    def test_interleaved_chars_do_not_shred(self):
        inner1 = bytes([0x2F, 18, 128]) + b"\x01" * 109
        inner2 = bytes([0x2F, 18, 128]) + b"\x02" * 109
        f1 = _framed(inner1)
        f2 = _framed(inner2)
        chunks1 = [f1[i : i + 20] for i in range(0, len(f1), 20)]
        chunks2 = [f2[i : i + 20] for i in range(0, len(f2), 20)]

        state = BridgeState()
        out1, out2 = [], []
        for i in range(max(len(chunks1), len(chunks2))):
            if i < len(chunks1):
                out1.extend(state.ingest_notification(CMD_UUID, chunks1[i]))
            if i < len(chunks2):
                out2.extend(state.ingest_notification(EVT_UUID, chunks2[i]))

        # Each characteristic reassembled its own frame independently.
        self.assertEqual(out1, [inner1])
        self.assertEqual(out2, [inner2])
        self.assertEqual(state.reassembled_frames_by_char["fd4b0003_cmd"], 1)
        self.assertEqual(state.reassembled_frames_by_char["fd4b0004_evt"], 1)
        self.assertEqual(state.reassembly_bad_frames_by_char["fd4b0003_cmd"], 0)
        self.assertEqual(state.reassembly_bad_frames_by_char["fd4b0004_evt"], 0)

    def test_corrupt_crc_counted_per_char(self):
        inner = bytes([0x2F, 18, 128]) + b"\x00" * 109
        frame = bytearray(build_frame(inner))
        frame[-1] ^= 0xFF
        state = BridgeState()
        out = state.ingest_notification(CMD_UUID, bytes(frame))
        self.assertEqual(out, [])
        self.assertEqual(state.reassembly_bad_frames_by_char["fd4b0003_cmd"], 1)

    def test_memfault_channel_never_reassembled(self):
        state = BridgeState()
        out = state.ingest_notification(
            "fd4b0007-cce1-4033-93ce-002d5875f58a", b"\xaa\x01\x04\x00"
        )
        self.assertEqual(out, [])
        self.assertEqual(state.memfault_chunks, 1)


if __name__ == "__main__":
    unittest.main()
