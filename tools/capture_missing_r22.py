"""Owner-run, reversible MG R22 acquisition experiment.

Reference: NOOP PROTOCOL_CONFIGURATION.md (50.42.1.0). On MG 7175
50.44.1.0 the owner verified stored SET 1 and restoration to 2 on 2026-12-14;
effective emission remains unverified. Requires explicit opt-in, same MG
7175, firmware 50.44.1.0, WS50_r00, and original master value 2.
Only the master feature can be written (1 for test, 2 for restoration).
No version-selector changes, history trim, erase, reboot, or save-mode changes.
A disconnect/power loss may leave the persistent feature changed: retain the
pending journal and use --restore-only on the same device. Never claim that
readback proves effective sensor policy or rollback of deferred internal state.
"""
import argparse
import asyncio
from collections import Counter, defaultdict
import hashlib
import json
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path.cwd()))
from whoop.constants import build_command
from whoop.framing import build_frame, GEN5_PROFILE
from whoop.gatt import GEN5
from whoop.records import decode_v22
from whoop.windows_bridge import (
    BridgeState, PrivateJsonlWriter, WhoopWindowsBridgeSession,
    _find_whoop_target, resolve_non_clobber_out_path,
    build_r22_readback_body, decode_r22_readback,
)

MASTER = "enable_r22_packets"
SELECTORS = {"enable_r22_v" + str(v) + "_packets": (1 if v == 4 else 2)
             for v in (2, 3, 4, 5, 6, 8, 9)}
EXPECTED = {MASTER: 2, **SELECTORS, "disable_pip_r26_packets": 2}
JOURNAL = {"schema": 1, "model": "MG", "serial_suffix": "7175",
           "firmware": "50.44.1.0", "hardware": "WS50_r00",
           "key": MASTER, "original": 2, "test": 1}
KNOWN_LENGTHS = {16: 1572, 17: 228, 18: 112, 20: 2128, 21: 1232,
                 22: 176, 26: 76}
MAX_TRACKED_HISTORY_PER_PHASE = 8192


def set_master_body(value):
    if value not in (1, 2):
        raise ValueError("Only the documented R22 master test/restore values are allowed")
    return b"\x01" + MASTER.encode("ascii").ljust(32, b"\x00") + str(value).encode("ascii").ljust(32, b"\x00")


def create_pending(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("x", encoding="utf-8") as fp:
        json.dump(JOURNAL, fp, sort_keys=True)
        fp.write("\n")
        fp.flush()
        os.fsync(fp.fileno())


def check_pending(path):
    if json.loads(path.read_text(encoding="utf-8")) != JOURNAL:
        raise RuntimeError("Unexpected recovery journal; no device writes allowed")


def attest(session):
    info, hello = session.dis_info, session.state.hello_info or {}
    if (str(info.get("model", "")).strip().upper() != "MG"
            or info.get("firmware_revision") != JOURNAL["firmware"]
            or info.get("hardware_revision") != JOURNAL["hardware"]
            or not str(hello.get("serial_redacted", "")).endswith(JOURNAL["serial_suffix"])
            or hello.get("firmware_version") != JOURNAL["firmware"]):
        raise RuntimeError("This experiment is restricted to the previously verified MG 7175 and firmware")


class R22State(BridgeState):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.phase = "preflight"
        self.history = defaultdict(Counter)
        self.latest = {}
        self.r22_shapes = defaultdict(Counter)
        self.r22_valid = Counter()
        self.r22_fresh = Counter()
        self.fresh_cutoff = None
        # Track exact CRC-accepted, known-length record identities without
        # changing the raw archive or advancing the firmware trim cursor.
        self.history_ids = defaultdict(set)
        self.history_duplicates = Counter()
        self.history_baseline_replays = Counter()
        self.history_fresh = Counter()
        self.history_tracking_overflow = set()
        self.history_end_last = {}
        self.history_end_repeats = Counter()
        self.history_end_repeat_without_progress = Counter()
        self.history_frame_generation = Counter()

    def _handle_inner(self, uuid_lower, char_key, inner, t):
        # Stored Type-48 events delivered by history replay are not live
        # wear/charging state. Preserve their evidence, but do not let an old
        # wrist-off (or wrist-on) override the current HELLO/live event state.
        historical_event = (uuid_lower == GEN5.data.lower() and
                            bool(inner) and inner[0] == 48)
        previous = (self.wrist_on, self.charging)
        try:
            super()._handle_inner(uuid_lower, char_key, inner, t)
        finally:
            if historical_event:
                self.wrist_on, self.charging = previous
        if historical_event:
            self.marker("r22_history_event_preserved", phase=self.phase,
                        current_wrist_on=self.wrist_on, current_charging=self.charging)
        if uuid_lower != GEN5.data.lower() or not inner:
            return
        if self.phase in ("baseline", "enabled"):
            # Gen5 HISTORY_END count/token offsets are shared with the
            # independent PC history backup parser. Repeated END is evidence
            # of a stalled nontrim peek, NOT permission to ACK/trim a burst.
            if inner[0] in (47, 48, 50, 54) or (inner[0] == 49 and len(inner) >= 3 and inner[2] == 1):
                self.history_frame_generation[self.phase] += 1
                self.history_end_repeat_without_progress[self.phase] = 0
            elif inner[0] == 49 and len(inner) >= 21 and inner[2] == 2:
                count = int.from_bytes(inner[9:13], "little")
                if 0 < count <= MAX_TRACKED_HISTORY_PER_PHASE:
                    token = inner[13:21]
                    previous = self.history_end_last.get(self.phase)
                    current = (token, count, self.history_frame_generation[self.phase])
                    if previous == current:
                        self.history_end_repeats[self.phase] += 1
                        self.history_end_repeat_without_progress[self.phase] += 1
                    else:
                        self.history_end_repeat_without_progress[self.phase] = 0
                    self.history_end_last[self.phase] = current
        if len(inner) < 13 or inner[0] != 47:
            return
        revision = inner[1]
        self.history[self.phase][revision] += 1
        if KNOWN_LENGTHS.get(revision) != len(inner):
            if revision == 22:
                self.r22_shapes[self.phase]["invalid_length"] += 1
            return
        stamp = int.from_bytes(inner[7:11], "little")
        if stamp:
            self.latest[self.phase] = max(stamp, self.latest.get(self.phase, 0))
        # Only the bounded capture phases contribute evidence. Duplicate
        # comparison uses the complete inner frame, not a guessed sequence.
        phase = self.phase
        unique = False
        fresh = False
        if stamp and phase in ("baseline", "enabled"):
            key = hashlib.sha256(inner).digest()
            seen = self.history_ids[phase]
            if key in seen:
                self.history_duplicates[phase] += 1
            elif len(seen) >= MAX_TRACKED_HISTORY_PER_PHASE:
                self.history_tracking_overflow.add(phase)
            else:
                seen.add(key)
                unique = True
                replayed = phase == "enabled" and key in self.history_ids["baseline"]
                if replayed:
                    self.history_baseline_replays[phase] += 1
                fresh = (phase == "enabled" and not replayed
                         and "baseline" not in self.history_tracking_overflow
                         and self.fresh_cutoff is not None and stamp >= self.fresh_cutoff)
                if fresh:
                    self.history_fresh[phase] += 1
        if revision != 22:
            return
        record = decode_v22(inner)
        if record is None or not stamp:
            self.r22_shapes[self.phase]["invalid_identity"] += 1
            return
        self.r22_valid[self.phase] += 1
        tag = f"v{inner[13]}/sub{inner[14]}"
        known = bool(getattr(record, "has_known_layout", False))
        shape = tag + (":known" if known else ":opaque")
        self.r22_shapes[self.phase][shape] += 1
        if fresh:
            self.r22_fresh[self.phase] += 1
        self.marker("r22_observed", phase=self.phase, layout=tag,
                    known=known, record_unix=stamp, unique_in_phase=unique,
                    after_cutoff=(self.fresh_cutoff is not None and stamp >= self.fresh_cutoff),
                    fresh_distinct_record=fresh)

    def snapshot(self, phase):
        return {"history_by_revision": dict(self.history[phase]),
                "latest_record_unix": self.latest.get(phase),
                "r22_shapes": dict(self.r22_shapes[phase]),
                "r22_valid_records": self.r22_valid[phase],
                "r22_after_cutoff": self.r22_fresh[phase],
                "history_unique_records": len(self.history_ids[phase]),
                "history_duplicate_records": self.history_duplicates[phase],
                "history_replayed_from_baseline": self.history_baseline_replays[phase],
                "history_after_cutoff": self.history_fresh[phase],
                "history_tracking_complete": phase not in self.history_tracking_overflow,
                "history_end_repeats_without_progress": self.history_end_repeat_without_progress[phase],
                "history_end_repeats_total": self.history_end_repeats[phase]}


def classify_emission(base, result):
    """Describe evidence, never infer disabled acquisition from stale history."""
    if result["r22_after_cutoff"] > 0:
        return "fresh_r22_observed"
    if not (base.get("history_tracking_complete") and result.get("history_tracking_complete")):
        return "inconclusive_tracking_incomplete"
    if result["history_after_cutoff"] > 0:
        return "fresh_history_no_r22_observed"
    unique = result["history_unique_records"]
    if unique and unique == result["history_replayed_from_baseline"]:
        return "inconclusive_stale_history_replay"
    if unique:
        return "inconclusive_pre_enable_history_only"
    return "inconclusive_no_qualified_history"


async def get_master(session):
    seq = session._next_seq()
    ack = await asyncio.wait_for(session.send_command_and_await_ack(
        128, body=build_r22_readback_body(MASTER), seq=seq, force_response=True), 15)
    value = decode_r22_readback(ack, MASTER, seq)
    session.state.marker("r22_master_get", **value)
    print("Master readback:", value.get("stored_policy"), value["status"])
    return value["stored_policy"] if value["status"] == "readback" else None


async def set_master(session, value):
    # Separate owner-run experiment: do not expand the remote bridge's GET-only
    # feature policy. No arbitrary opcode/key/value input is exposed.
    seq = session._next_seq()
    frame = build_frame(build_command(120, body=set_master_body(value), seq=seq), GEN5_PROFILE)
    waiter = session.state.ack_tracker.expect(120, seq)
    try:
        session.state.record_command_tx(120, seq, frame)
        await asyncio.wait_for(session.client.write_gatt_char(GEN5.cmd_to, frame, response=True), 8)
        ack = await asyncio.wait_for(waiter, 8)
        accepted = ack.opcode == 120 and ack.origin_seq == seq and ack.is_success
        session.state.marker("r22_master_set", requested=value, accepted=accepted,
                             seq=seq, origin=ack.origin_seq, result=ack.result_name)
        print(f"Master SET {value}: {ack.result_name} correlated={accepted}")
        return accepted
    except Exception as exc:
        session.state.marker("r22_master_set", requested=value, accepted=False,
                             seq=seq, error=type(exc).__name__)
        return False
    finally:
        session.state.ack_tracker.cancel(waiter)


async def restore(session, pending):
    check_pending(pending)
    restored = False
    try:
        if session.client.is_connected:
            accepted = await set_master(session, 2)
            await asyncio.sleep(1)
            read1 = await get_master(session)
            await asyncio.sleep(1)
            read2 = await get_master(session)
            restored = accepted and read1 == 2 and read2 == 2
        if restored:
            pending.unlink()
        return restored
    finally:
        session.state.marker("r22_restore_end", confirmed_stored_policy=restored)
        if restored:
            print("RESTORE CONFIRMED: master readback 2 (twice); other settings untouched")
        else:
            print("WARNING: RESTORE UNCONFIRMED. Keep journal and run --restore-only on MG 7175.")


async def peek(session, phase, seconds):
    state = session.state
    state.phase = phase
    state.marker("r22_peek_start", phase=phase, seconds=seconds)
    requested = False
    accepted = False
    aborted = False
    try:
        requested = True
        ack = await asyncio.wait_for(session.send_command_and_await_ack(22, force_response=True), 15)
        accepted = bool(ack and ack.is_success)
        if not accepted:
            raise RuntimeError("History SEND not positively acknowledged")
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if not session.client.is_connected:
                raise RuntimeError("Link disconnected during history peek")
            await asyncio.sleep(min(3, max(0, deadline-time.monotonic())))
            print(phase, state.snapshot(phase))
            # A fresh R22 record is sufficient evidence; no endless drain.
            if phase == "enabled" and state.r22_fresh[phase]:
                break
            if state.history_end_repeat_without_progress[phase] >= 2:
                state.marker("r22_nontrim_peek_stalled", phase=phase,
                             reason="repeated_end_without_archived_frame_progress",
                             **state.snapshot(phase))
                break
    finally:
        if requested and session.client.is_connected:
            try:
                ack = await asyncio.wait_for(session.send_command_and_await_ack(20, force_response=True), 15)
                aborted = bool(ack and ack.is_success)
                if aborted:
                    await asyncio.sleep(1)
            finally:
                state.marker("r22_peek_end", phase=phase, send_ack=accepted,
                             abort_ack=aborted, **state.snapshot(phase))
        else:
            state.marker("r22_peek_end", phase=phase, send_ack=accepted,
                         abort_ack=False, **state.snapshot(phase))
        state.phase = "preflight"
    if not aborted:
        raise RuntimeError("Non-trimming history abort was not confirmed")
    return state.snapshot(phase)


def baseline_recent(snapshot, clock, empty_confirmed):
    latest = snapshot.get("latest_record_unix")
    return empty_confirmed or (isinstance(latest, int) and clock - 180 <= latest <= clock + 10)


async def run_experiment(session, pending, seconds):
    state = session.state
    hello = state.hello_info or {}
    if not state.wrist_on or state.charging or float(hello.get("battery_pct") or 0) < 30:
        raise RuntimeError("Before test: wear MG, remove charger, battery at least 30 percent")
    anchor = time.monotonic()
    epoch = int(hello["ts_seconds"])
    clock = lambda: epoch + int(time.monotonic() - anchor)
    report = await asyncio.wait_for(session.probe_r22_readback(), 90)
    readings = report["readings"]
    if any(readings.get(k, {}).get("status") != "readback"
           or readings[k].get("stored_policy") != v for k, v in EXPECTED.items()):
        raise RuntimeError("Current configuration differs from verified baseline; no writes")
    base = await peek(session, "baseline", 15)
    if base["r22_valid_records"]:
        print("R22 already observed in baseline; no setting change needed.")
        return 0
    if base["r22_shapes"]:
        raise RuntimeError("Malformed R22-like frames in baseline; inspect before any SET")
    if base.get("history_tracking_complete") is False:
        raise RuntimeError("Baseline identity tracking limit reached; no settings changed")
    state.data_range_info = None
    range_ack = await asyncio.wait_for(session.send_command_and_await_ack(34, force_response=True), 15)
    empty = bool(range_ack and range_ack.is_success and state.data_range_info
                 and state.data_range_info.get("is_empty") is True)
    state.marker("r22_baseline_range", range_confirmed=bool(range_ack and range_ack.is_success and state.data_range_info),
                 data_range=state.data_range_info if range_ack and range_ack.is_success else None,
                 latest_observed_record_unix=base.get("latest_record_unix"))
    if not baseline_recent(base, clock(), empty):
        raise RuntimeError("Recent history not reached in bounded nontrim peek. Sync normally first; no settings changed.")
    if not state.wrist_on or state.charging:
        raise RuntimeError("Wear state changed; no settings changed")
    create_pending(pending)  # fsynced BEFORE any persistent feature SET.
    confirmed = False
    restored = False
    try:
        if not await set_master(session, 1):
            raise RuntimeError("SET 1 refused/unconfirmed; restoring original value")
        await asyncio.sleep(1)
        if await get_master(session) != 1:
            raise RuntimeError("Master enable readback mismatch; restoring original value")
        # Require a timestamp beyond the estimated strap-clock enable boundary;
        # hello-based estimate is not a calibrated clock.
        state.fresh_cutoff = clock() + 2
        state.marker("r22_enabled_window", cutoff_estimated_unix=state.fresh_cutoff, seconds=seconds)
        print("Enabled readback verified. Keep the band on wrist, no ECG or other app.")
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if not session.client.is_connected or state.charging or not state.wrist_on:
                raise RuntimeError("Connection or wear state lost during enabled window")
            await asyncio.sleep(min(10, max(0, deadline-time.monotonic())))
            print("Collecting ordinary sensor records with R22 permission enabled.")
        result = await peek(session, "enabled", 30)
        confirmed = result["r22_after_cutoff"] > 0
        evidence = classify_emission(base, result)
        state.marker("r22_experiment_result", fresh_record_observed=confirmed,
                     emission_evidence=evidence, **result)
        print("Emission evidence:", evidence)
        if evidence.startswith("inconclusive_"):
            print("No conclusion about R22 generation; nontrim read cannot prove access to the newest records.")
    finally:
        restored = await restore(session, pending)
    if not restored:
        return 3
    # Range diagnostics are read-only and strictly after confirmed restoration;
    # an unavailable range must never mask restoration or trigger another SET.
    state.data_range_info = None
    try:
        range_ack = await asyncio.wait_for(session.send_command_and_await_ack(34, force_response=True), 15)
        state.marker("r22_post_restore_range", data_range=state.data_range_info
                     if range_ack and range_ack.is_success else None)
    except Exception as exc:
        state.marker("r22_post_restore_range", data_range=None, error=type(exc).__name__)
    return 0 if confirmed else 2


async def capture(args):
    from bleak import BleakClient
    pending = Path(args.journal)
    if args.restore_only:
        check_pending(pending)
    elif pending.exists():
        raise RuntimeError("Unresolved journal exists; run --restore-only before another test")
    path = resolve_non_clobber_out_path(Path(args.out))
    writer = PrivateJsonlWriter(path)
    state = R22State(writer=writer)
    try:
        target = await _find_whoop_target(25, name_filter="WHOOP MG")
        async with BleakClient(target, timeout=45) as client:
            session = WhoopWindowsBridgeSession(client, state, ack_timeout=8, verbose=True)
            try:
                hello = await asyncio.wait_for(session.initialize(), 45)
                if hello is None or not hello.is_success or GEN5.data not in session.subscribed_uuids:
                    raise RuntimeError("Positive handshake and data notification subscription required")
                attest(session)
                if args.restore_only:
                    return 0 if await restore(session, pending) else 3
                return await run_experiment(session, pending, args.seconds)
            finally:
                await session.cleanup()
    finally:
        writer.close()
        print("Saved:", path)
        if pending.exists():
            print("PERSISTENT CONFIGURATION RECOVERY REQUIRED:", pending)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--enable-and-restore", action="store_true",
                      help="Explicitly accept the bounded persistent master SET 1 / restore 2 experiment")
    mode.add_argument("--restore-only", action="store_true")
    p.add_argument("--seconds", type=int, choices=range(60, 181), default=90)
    p.add_argument("--out", required=True)
    p.add_argument("--journal", required=True)
    return asyncio.run(capture(p.parse_args()))


if __name__ == "__main__":
    raise SystemExit(main())
