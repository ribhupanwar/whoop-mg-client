"""Behavioral diagnostic contract mirrored in HistoryMarkerShapeTests.swift."""
import io
import json
import unittest

from tools.history_marker_shape_replay import summarize_history_markers
from whoop.crc import crc16_modbus
from whoop.framing import build_frame, FrameReassembler
from whoop.history_marker_shapes import HistoryMarkerShape as Shape, inspect_history_marker_shape as inspect
from whoop.packets import decode_metadata


def marker(subtype, length, *, sequence=255):
    return bytes([0x31, sequence, subtype])[:length] + bytes(max(0, length - 3))


def inbound(inner):
    frame = bytearray(build_frame(inner))
    frame[4:6] = b"\x01\x00"
    frame[6:8] = crc16_modbus(frame[:6]).to_bytes(2, "little")
    return bytes(frame)


DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
EVENT = "fd4b0004-cce1-4033-93ce-002d5875f58a"


class HistoryMarkerShapeTests(unittest.TestCase):
    def test_header_and_legacy_start_lengths(self):
        self.assertEqual(inspect(b""), Shape.NOT_METADATA)
        self.assertEqual(inspect(b"\x30\x00\x01"), Shape.NOT_METADATA)
        self.assertEqual(inspect(b"\x31"), Shape.TRUNCATED_HEADER)
        self.assertEqual(inspect(b"\x31\xff"), Shape.TRUNCATED_HEADER)
        for length in range(3, 40):
            self.assertEqual(inspect(marker(1, length)), Shape.START_LEGACY_TRUNCATED)
        self.assertEqual(inspect(marker(1, 40)), Shape.START_LEGACY_OBSERVED_LENGTH)
        for length in (41, 44, 256, 65532):
            self.assertEqual(inspect(marker(1, length)), Shape.START_LEGACY_UNVERIFIED_LENGTH)

    def test_end_prefix_lengths_and_padding(self):
        for length in range(3, 21):
            self.assertEqual(inspect(marker(2, length)), Shape.END_TRUNCATED)
        self.assertEqual(inspect(marker(2, 21)), Shape.END_PREFIX_WITHOUT_WIRE_PADDING)
        for length in (22, 23, 25, 28, 256, 65532):
            self.assertEqual(inspect(marker(2, length)), Shape.END_UNVERIFIED_LENGTH)
        self.assertEqual(inspect(marker(2, 24)), Shape.END_OBSERVED_PADDED_LENGTH)
        for length in range(22, 25):
            for offset in range(21, length):
                broken = bytearray(marker(2, length))
                broken[offset] = 1
                self.assertEqual(inspect(bytes(broken)), Shape.END_NONZERO_PADDING)
        self.assertEqual(inspect(marker(2, 28)[:-1] + b"\xff"), Shape.END_UNVERIFIED_LENGTH)

    def test_revision_bearing_start_and_completion_are_not_verified(self):
        for subtype in range(256):
            expected = {
                1: Shape.START_LEGACY_OBSERVED_LENGTH,
                2: Shape.END_UNVERIFIED_LENGTH,
                3: Shape.COMPLETE_UNVERIFIED,
                4: Shape.SEMVER_START_UNVERIFIED,
            }.get(subtype, Shape.UNKNOWN_SUBTYPE)
            self.assertEqual(inspect(marker(subtype, 40)), expected)
        for length in (3, 4, 24, 40):
            for revision_candidate in (0, 1, 2, 255):
                data = bytearray(marker(4, length))
                if length > 3:
                    data[3] = revision_candidate
                self.assertEqual(inspect(bytes(data)), Shape.SEMVER_START_UNVERIFIED)
        for sequence in range(256):
            # Sequence number does not become a revision gate.
            self.assertEqual(inspect(marker(2, 24, sequence=sequence)), Shape.END_OBSERVED_PADDED_LENGTH)

    def test_existing_capture_layouts_are_observed_not_semantically_validated(self):
        # Existing sanitized/repository test vectors (test_packets.py and
        # test_v18_relationship_audit.py); no new personal capture is stored.
        start = bytes.fromhex(
            "313d01e82d1c6bc2150d0000004500000000000000320000002c00000001000000000000000c0006")
        end = bytes.fromhex("31fa029f39fb6aa330400000006582010019000000000000")
        self.assertEqual(inspect(start), Shape.START_LEGACY_OBSERVED_LENGTH)
        self.assertEqual(inspect(end), Shape.END_OBSERVED_PADDED_LENGTH)

    def test_crc_verified_tail_distinction_does_not_change_legacy_decoder(self):
        prefix = marker(2, 9) + (2).to_bytes(4, "little") + b"ABCDEFGH"
        frames = (
            (prefix + bytes(3), Shape.END_OBSERVED_PADDED_LENGTH),
            (prefix + b"\0\x01\0", Shape.END_NONZERO_PADDING),
            (prefix + bytes(7), Shape.END_UNVERIFIED_LENGTH),
        )
        for data, expected in frames:
            (decoded,) = FrameReassembler().feed(inbound(data))
            # This is the real current diagnostic decoder. Its former result
            # remains available; the new inspector never alters ACK behavior.
            marker_result = decode_metadata(decoded)
            self.assertEqual(marker_result.expected_packet_count, 2)
            self.assertEqual(marker_result.token, b"ABCDEFGH")
            self.assertEqual(inspect(decoded), expected)

    def test_capture_replay_requires_raw_crc_and_data_route(self):
        def chunk(data, route=DATA):
            return {"uuid": route, "chunk": data.hex()}

        start = inbound(marker(1, 40))
        end_bad_padding = inbound(marker(2, 23) + b"\x07")
        bad_crc = bytearray(inbound(marker(2, 24)))
        bad_crc[-1] ^= 1
        lines = [
            chunk(start[:10]), chunk(start[10:]),
            {"frame": {"uuid": DATA, "inner": marker(1, 40).hex()}},
            chunk(inbound(marker(2, 24)), EVENT),
            chunk(end_bad_padding),
            chunk(bytes(bad_crc)),
            chunk(inbound(marker(4, 24))),
        ]
        report = summarize_history_markers(
            io.BytesIO(("\n".join(map(json.dumps, lines)) + "\n").encode()), ".jsonl")
        self.assertEqual(report["history_marker_occurrences"], 3)
        self.assertEqual(report["history_marker_shapes"], {
            Shape.START_LEGACY_OBSERVED_LENGTH.value: 1,
            Shape.END_NONZERO_PADDING.value: 1,
            Shape.SEMVER_START_UNVERIFIED.value: 1,
        })
        self.assertGreaterEqual(report["capture_counters"]["bad_wire_frames"], 1)
        self.assertEqual(report["capture_counters"]["explicit_frame_rows_ignored"], 1)
        self.assertFalse(report["ack_or_completion_validated"])
