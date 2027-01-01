"""Hardware-free tests for the BLE research bridge engine (whoop.bridge).

Uses a fake Link so the full capture path (notify -> raw log -> reassembly ->
CRC validation -> decode -> JSONL + summary) is verified without a radio. These
run in CI on any OS. The real Bleak transport is exercised only on hardware via
bridge.py.
"""

import asyncio
import json
import tempfile
import unittest
from pathlib import Path

from whoop.bridge import CaptureBridge, run_capture
from whoop.constants import PacketType, build_command
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.gatt import GEN5
from whoop.live import PACKET_REALTIME_DATA


class FakeLink:
    """In-memory Link that records writes and lets the test push notifications."""

    def __init__(self) -> None:
        self.connected = False
        self.subscribed: dict[str, object] = {}
        self.writes: list[tuple[str, bytes, bool]] = []
        self.disconnected = False

    async def connect(self) -> None:
        self.connected = True

    async def disconnect(self) -> None:
        self.disconnected = True

    async def start_notify(self, uuid, handler) -> None:
        self.subscribed[uuid] = handler

    async def stop_notify(self, uuid) -> None:
        self.subscribed.pop(uuid, None)

    async def write(self, uuid, data, response) -> None:
        self.writes.append((uuid, bytes(data), response))

    def push(self, uuid: str, chunk: bytes) -> None:
        handler = self.subscribed.get(uuid)
        assert handler is not None, f"not subscribed to {uuid}"
        handler(uuid, bytes(chunk))


def _type40_frame(unix=1_700_000_000, hr=72):
    inner = bytearray(20)
    inner[0] = PACKET_REALTIME_DATA
    inner[1] = 2
    inner[2:6] = unix.to_bytes(4, "little")
    inner[8] = hr
    inner[9] = 0
    inner[18] = 1 if hr > 0 else 0
    return build_frame(bytes(inner), GEN5_PROFILE)


class TestCaptureBridge(unittest.TestCase):
    def test_raw_capture_preserves_bytes_and_timestamps(self):
        async def scenario():
            link = FakeLink()
            with tempfile.TemporaryDirectory() as d:
                path = Path(d) / "cap.jsonl"
                bridge = CaptureBridge(link, path, raw_capture=True)
                await bridge.link.connect()
                await bridge.subscribe_all()
                frame = _type40_frame()
                # Split the frame across two notifications to exercise reassembly.
                link.push(GEN5.data, frame[:5])
                link.push(GEN5.data, frame[5:])
                await bridge.close()
                await bridge.link.disconnect()
                lines = [json.loads(x) for x in path.read_text().splitlines()]
                notes = [r for r in lines if r.get("type") == "notification"]
                frames = [r for r in lines if r.get("type") == "frame"]
                self.assertEqual(len(notes), 2)
                self.assertTrue(all("hex" in n and "mono" in n and "wall" in n for n in notes))
                self.assertEqual(len(frames), 1)
                self.assertEqual(frames[0]["packet_type"], PACKET_REALTIME_DATA)
                self.assertIn("decode", frames[0])
                self.assertEqual(frames[0]["decode"]["kind"], "type40")
                return bridge

        bridge = asyncio.run(scenario())
        self.assertEqual(bridge.stats.frames, 1)
        self.assertEqual(bridge.stats.decode_ok, 1)

    def test_crc_failure_tracked(self):
        async def scenario():
            link = FakeLink()
            with tempfile.TemporaryDirectory() as d:
                path = Path(d) / "cap.jsonl"
                bridge = CaptureBridge(link, path, raw_capture=False)
                await bridge.link.connect()
                await bridge.subscribe_all()
                frame = bytearray(_type40_frame())
                frame[-1] ^= 0xFF  # corrupt the trailing CRC32
                link.push(GEN5.data, bytes(frame))
                await bridge.close()
                return bridge

        bridge = asyncio.run(scenario())
        self.assertGreaterEqual(bridge.stats.bad_frames, 1)
        self.assertEqual(bridge.stats.frames, 0)

    def test_summary_schema_and_counts(self):
        async def scenario():
            link = FakeLink()
            with tempfile.TemporaryDirectory() as d:
                path = Path(d) / "cap.jsonl"
                bridge = CaptureBridge(link, path)
                await bridge.link.connect()
                await bridge.subscribe_all()
                link.push(GEN5.data, _type40_frame())
                summary = await run_capture(bridge, seconds=0.1)
                return summary

        summary = asyncio.run(scenario())
        self.assertEqual(summary["schema"], "strap.bridge.summary.v1")
        self.assertEqual(summary["stats"]["frames"], 1)
        self.assertIn("REALTIME_DATA", summary["stats"]["packet_counts"])

    def test_clean_disconnect_on_empty_subscribe(self):
        async def scenario():
            class NoNotify(FakeLink):
                async def start_notify(self, uuid, handler) -> None:
                    raise RuntimeError("nope")

            link = NoNotify()
            with tempfile.TemporaryDirectory() as d:
                bridge = CaptureBridge(link, Path(d) / "cap.jsonl")
                raised = False
                try:
                    await run_capture(bridge, seconds=0.1)
                except RuntimeError:
                    raised = True
                return raised, link

        raised, link = asyncio.run(scenario())
        self.assertTrue(raised)
        self.assertTrue(link.disconnected)


if __name__ == "__main__":
    unittest.main()