"""Windows-compatible WHOOP 5.0 / MG BLE research bridge engine.

This is the reusable, transport-agnostic core of the research bridge. It is
deliberately decoupled from Bleak so the capture path (subscription -> raw
notification -> reassembly -> CRC validation -> decode -> JSONL) can be unit
tested with a fake link and no radio. The Bleak CLI in ``bridge.py`` supplies a
real :class:`Link`.

Design goals (research tool, not a medical device):

* Discover and connect to the owner's own band.
* Preserve original notification bytes BEFORE any decoding.
* Record monotonic AND wall-clock timestamps for every notification.
* Track CRC failures, framing errors and reassembly loss per characteristic.
* Decode only verified live layouts (:mod:`whoop.live`) and archived records
  (:mod:`whoop.records`) locally.
* Export privacy-safe JSONL plus a summary; never transmit raw health data.
* Bounded capture duration with a clean stop and disconnect recovery.

It never requires WHOOP cloud credentials and never opens a network endpoint.
An AI agent cannot read Bluetooth directly; a host must run this bridge with a
real :class:`Link` (the Bleak CLI) and a physically connected band.
"""

from __future__ import annotations

import asyncio
import json
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Protocol

from .constants import Command, PacketType, build_command
from .framing import GEN5_PROFILE, FrameReassembler, build_frame
from .gatt import GEN5
from .live import decode_live
from .records import decode_record, decode_v20, decode_v21, decode_v22, decode_v26

SUMMARY_SCHEMA = "strap.bridge.summary.v1"


class Link(Protocol):
    """Minimal BLE link the bridge needs. Bleak's client satisfies this."""

    async def connect(self) -> None: ...

    async def disconnect(self) -> None: ...

    async def start_notify(self, uuid: str, handler: Callable[[str, bytes], None]) -> None: ...

    async def stop_notify(self, uuid: str) -> None: ...

    async def write(self, uuid: str, data: bytes, response: bool) -> None: ...


@dataclass
class CaptureStats:
    """Per-characteristic and aggregate capture counters."""

    notifications: int = 0
    bytes_in: int = 0
    frames: int = 0
    bad_frames: int = 0
    dropped_bytes: int = 0
    decode_ok: int = 0
    decode_unknown: int = 0
    packet_counts: dict[str, int] = field(default_factory=dict)
    record_counts: dict[str, int] = field(default_factory=dict)

    def as_dict(self) -> dict:
        return {
            "notifications": self.notifications,
            "bytes_in": self.bytes_in,
            "frames": self.frames,
            "bad_frames": self.bad_frames,
            "dropped_bytes": self.dropped_bytes,
            "decode_ok": self.decode_ok,
            "decode_unknown": self.decode_unknown,
            "packet_counts": dict(sorted(self.packet_counts.items())),
            "record_counts": dict(sorted(self.record_counts.items())),
        }


def _packet_label(packet_type: int) -> str:
    try:
        return PacketType(packet_type).name
    except ValueError:
        return f"0x{packet_type:02X}"


class CaptureBridge:
    """Stateful capture engine. Drive it with a real or fake :class:`Link`."""

    def __init__(
        self,
        link: Link,
        log_path: Path,
        *,
        raw_capture: bool = False,
        decode: bool = True,
    ) -> None:
        self.link = link
        self.log_path = log_path
        self.raw_capture = raw_capture
        self.decode = decode
        self.stats = CaptureStats()
        self._reassemblers = {uuid: FrameReassembler(GEN5_PROFILE) for uuid in GEN5.notifiable}
        self._log = log_path.open("w", encoding="utf-8")
        self._t0 = time.monotonic()
        self._w0 = time.time()
        self._seq = 1
        self._stop = asyncio.Event()

    # -- lifecycle ---------------------------------------------------------

    def _emit(self, record: dict) -> None:
        self._log.write(json.dumps(record, separators=(",", ":")) + "\n")
        self._log.flush()

    def _handler(self, uuid: str) -> Callable[[str, bytes], None]:
        def handle(_uuid: str, data: bytearray) -> None:
            chunk = bytes(data)
            mono = time.monotonic() - self._t0
            wall = time.time()
            self.stats.notifications += 1
            self.stats.bytes_in += len(chunk)
            if self.raw_capture:
                self._emit(
                    {
                        "type": "notification",
                        "mono": round(mono, 6),
                        "wall": round(wall, 6),
                        "uuid": uuid,
                        "len": len(chunk),
                        "hex": chunk.hex(),
                    }
                )
            for inner in self._reassemblers[uuid].feed(chunk):
                self._on_frame(uuid, inner, mono, wall)
            self._sync_loss_stats()

        return handle

    def _sync_loss_stats(self) -> None:
        """Fold per-characteristic reassembly loss into the aggregate stats."""
        bad = sum(r.bad_frames for r in self._reassemblers.values())
        dropped = sum(r.dropped_bytes for r in self._reassemblers.values())
        self.stats.bad_frames = bad
        self.stats.dropped_bytes = dropped

    def _on_frame(self, uuid: str, inner: bytes, mono: float, wall: float) -> None:
        self.stats.frames += 1
        packet_type = inner[0] if inner else 0
        label = _packet_label(packet_type)
        self.stats.packet_counts[label] = self.stats.packet_counts.get(label, 0) + 1
        record = {
            "type": "frame",
            "mono": round(mono, 6),
            "wall": round(wall, 6),
            "uuid": uuid,
            "packet_type": packet_type,
            "packet": label,
            "len": len(inner),
            "hex": inner.hex(),
        }
        decoded = self._decode(inner)
        if decoded is not None:
            record["decode"] = decoded
        self._emit(record)

    def _decode(self, inner: bytes) -> dict | None:
        if not self.decode or not inner:
            return None
        packet_type = inner[0]
        # Archived 0x2F records (v18/v20/v21/v22/v26).
        if packet_type == PacketType.HISTORICAL_DATA:
            version = inner[1] if len(inner) > 1 else None
            result: dict | None = None
            if version == 18:
                sample = decode_record(inner)
                result = {"kind": "v18", "hr": sample.heart_rate, "rr": list(sample.rr_intervals_ms)} if sample else None
            elif version == 20:
                buf = decode_v20(inner)
                result = {"kind": "v20", "blocks": len(buf.blocks)} if buf else None
            elif version == 21:
                buf = decode_v21(inner)
                result = {"kind": "v21", "accel": buf.accel_count, "gyro": buf.gyro_count} if buf else None
            elif version == 22:
                rec = decode_v22(inner)
                result = {"kind": "v22", "tag": rec.tag, "known": rec.has_known_layout} if rec else None
            elif version == 26:
                wave = decode_v26(inner)
                result = (
                    {"kind": "v26", "samples": len(wave.samples), "saturated": wave.saturated}
                    if wave
                    else None
                )
            if result is not None:
                self.stats.decode_ok += 1
                key = f"v{version}"
                self.stats.record_counts[key] = self.stats.record_counts.get(key, 0) + 1
                return result
            self.stats.decode_unknown += 1
            return None
        # Live layouts.
        live = decode_live(inner)
        if live is not None:
            self.stats.decode_ok += 1
            return {"kind": live.kind, "packet_type": live.packet_type}
        self.stats.decode_unknown += 1
        return None

    # -- commands ----------------------------------------------------------

    async def send(self, opcode: int, body: bytes = b"", *, response: bool = True) -> None:
        inner = build_command(opcode, body, seq=self._seq)
        self._seq = (self._seq + 1) & 0xFF
        frame = build_frame(inner, GEN5_PROFILE)
        await self.link.write(GEN5.cmd_to, frame, response)
        await asyncio.sleep(0.12)

    async def subscribe_all(self) -> list[str]:
        subscribed: list[str] = []
        for uuid in GEN5.notifiable:
            try:
                await self.link.start_notify(uuid, self._handler(uuid))
                subscribed.append(uuid)
            except Exception:
                continue
        return subscribed

    async def close(self) -> None:
        for uuid in list(self._reassemblers):
            try:
                await self.link.stop_notify(uuid)
            except Exception:
                pass
        try:
            self._log.close()
        except Exception:
            pass

    def summary(self) -> dict:
        reassembly = {
            uuid[:8]: {
                "bad_frames": r.bad_frames,
                "dropped_bytes": r.dropped_bytes,
                "pending": r.pending,
            }
            for uuid, r in self._reassemblers.items()
            if r.bad_frames or r.dropped_bytes or r.pending
        }
        return {
            "schema": SUMMARY_SCHEMA,
            "raw_capture": self.raw_capture,
            "duration_s": round(time.monotonic() - self._t0, 3),
            "stats": self.stats.as_dict(),
            "reassembly": reassembly,
        }

    def request_stop(self) -> None:
        self._stop.set()

    @property
    def stopped(self) -> bool:
        return self._stop.is_set()


async def run_capture(
    bridge: CaptureBridge,
    *,
    seconds: float,
    on_ready: Callable[[], None] | None = None,
) -> dict:
    """Connect, subscribe, optionally send CLIENT_HELLO, capture, then clean up.

    Returns the summary dict. Bounded by ``seconds``; disconnects cleanly even on
    error. ``on_ready`` runs once after subscribe (used by the CLI to print).
    """
    await bridge.link.connect()
    try:
        subscribed = await bridge.subscribe_all()
        if not subscribed:
            raise RuntimeError("no notify characteristic could be subscribed")
        if on_ready is not None:
            on_ready()
        try:
            await asyncio.wait_for(bridge._stop.wait(), timeout=seconds)
        except asyncio.TimeoutError:
            pass
    finally:
        await bridge.close()
        try:
            await bridge.link.disconnect()
        except Exception:
            pass
    return bridge.summary()