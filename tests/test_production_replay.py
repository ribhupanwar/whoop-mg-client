"""Regression tests for tools.replay_production_archive and strict frame gating."""

from contextlib import closing
import json
import sqlite3
import struct
import tempfile
import unittest
from pathlib import Path

from tools.full_corpus_replay import WireCensus
from tools.v18_corpus_bytes import census as v18_byte_census
from whoop.framing import build_frame
from tools.replay_production_archive import SCHEMA_SQL, run_replay, validate_revision_frame
from whoop.revision_verification import CapturedFrame
from whoop.records import R17_FIXED_LEN, V21_INNER_LEN


def _make_r17(pkt: int = 0x2B, unix: int = 1_769_000_000, seq: int = 1, sample_count: int = 0, sample: int = 42) -> bytes:
    buf = bytearray(228)
    buf[0] = pkt
    buf[1] = 17
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, seq, unix, 0)
    struct.pack_into("<H", buf, 24, sample_count)
    for i in range(sample_count):
        struct.pack_into("<h", buf, 26 + i * 2, sample)
    return bytes(buf)


def _make_v21(pkt: int = 0x2F, unix: int = 1_769_000_000, seq: int = 2, accel_z: int = 4096) -> bytes:
    buf = bytearray(V21_INNER_LEN)
    buf[0] = pkt
    buf[1] = 21
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, seq, unix, 0)
    struct.pack_into("<H", buf, 16, 100)
    struct.pack_into("<H", buf, 622, 100)
    for i in range(100):
        struct.pack_into("<h", buf, 420 + i * 2, accel_z)
    return bytes(buf)


def _write_jsonl(path: Path, inners: list[bytes]) -> None:
    lines = [
        json.dumps({"t": float(i), "uuid": "fd4b0005-cce1-4033-93ce-002d5875f58a",
                    "chunk": build_frame(inner).hex()})
        for i, inner in enumerate(inners)
    ]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class ProductionReplayTests(unittest.TestCase):
    def test_v18_byte_census_requires_verified_wire_and_accounts_for_every_offset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            nested = root / "captures"
            nested.mkdir()
            path = nested / "sample.jsonl"
            inner = bytes([0x2F, 18] + list(range(2, 112)))
            asserted = bytearray(inner)
            asserted[97] = 255
            wire = build_frame(inner)
            uuid = "fd4b0005-cce1-4033-93ce-002d5875f58a"
            records = [
                {"uuid": uuid, "chunk": wire[:37].hex()},
                {"uuid": uuid, "chunk": wire[37:].hex()},
                {"frame": {"uuid": uuid, "inner": inner.hex()}},
                {"frame": {"uuid": uuid, "inner": bytes(asserted).hex()}},
                {"event": "frame", "uuid": uuid, "inner_hex": bytes(asserted).hex(), "crc_ok": False},
            ]
            path.write_text("\n".join(json.dumps(row) for row in records), encoding="utf-8")
            # Overlapping roots must not count the same capture twice.
            counts, provenance = v18_byte_census([root, nested, path])
            self.assertEqual(provenance["files_read"], 1)
            self.assertEqual(provenance["wire_crc_verified"], 1)
            self.assertEqual(provenance["mirrors_suppressed"], 1)
            self.assertEqual(provenance["asserted_only"], 1)
            self.assertEqual(provenance["crc_rejected"], 1)
            self.assertEqual(len(counts), 112)
            for offset, counter in counts.items():
                self.assertEqual(dict(counter), {inner[offset]: 1})
            self.assertEqual(counts[97][255], 0)

    def test_v18_byte_census_empty_inputs_never_claim_constant_or_zero_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            counts, provenance = v18_byte_census([tmp])
            self.assertEqual(provenance["wire_crc_verified"], 0)
            self.assertEqual(len(counts), 112)
            self.assertTrue(all(not counter for counter in counts.values()))

    def test_wire_census_counts_non_revision_types_and_crc_provenance(self):
        census = WireCensus()
        frames = [
            CapturedFrame("history", bytes([0x2F, 28])),
            CapturedFrame("history", bytes([0x2F, 24])),
            CapturedFrame("history", bytes([0x2F, 250])),
            CapturedFrame("raw", bytes([0x33, 22])),
            CapturedFrame("raw", bytes([0x24, 19]), crc_verified=False),
            CapturedFrame("raw", bytes([0x28, 18]), crc_validated=False, crc_verified=False),
            CapturedFrame("raw", bytes([0x34, 28]), synthetic=True),
            CapturedFrame("raw", b""),
        ]
        for frame in frames:
            census.observe(frame)
        result = census.to_dict()
        self.assertEqual(result["frames"], len(frames))
        self.assertEqual(sum(row["frames"] for row in result["packet_types"].values()), len(frames))
        self.assertEqual(sum(result["classifications"].values()), len(frames))
        self.assertEqual(result["packet_types"]["0x33"]["wire_crc_verified"], 1)
        self.assertEqual(result["packet_types"]["0x34"]["wire_crc_verified"], 0)
        self.assertEqual(result["packet_types"]["0x34"]["synthetic"], 1)
        self.assertEqual(result["packet_types"]["0x24"]["asserted_only"], 1)
        self.assertEqual(result["packet_types"]["0x28"]["crc_rejected"], 1)
        self.assertEqual(result["packet_types"]["0x2B"]["frames"], 0)
        self.assertEqual(list(result["revision_selectors"]), ["0x2F/R24", "0x2F/R250", "0x2F/R28"])
        self.assertEqual(result["classifications"]["revision_28_registered_unsupported"], 1)
        self.assertEqual(result["classifications"]["revision_24_registered_unsupported"], 1)
        self.assertEqual(result["classifications"]["revision_250_unregistered"], 1)
        self.assertEqual(result["classifications"]["empty_inner"], 1)

    def test_validate_revision_frame_live_control_and_unsupported_rejection(self):
        self.assertTrue(validate_revision_frame(_make_r17(pkt=0x2B, unix=1_769_000_000, sample_count=0))[0])
        self.assertTrue(validate_revision_frame(_make_r17(pkt=0x2B, unix=0, sample_count=3))[0])

        zero_control_r17 = bytearray(228)
        zero_control_r17[0] = 0x2B
        zero_control_r17[1] = 17
        ok, reason = validate_revision_frame(bytes(zero_control_r17))
        self.assertFalse(ok)
        self.assertIn("control", reason)

        for unsupported in (9, 10, 11, 12, 19, 25, 28):
            bad = bytearray(64)
            bad[0] = 0x2F
            bad[1] = unsupported
            struct.pack_into("<I", bad, 7, 1_769_000_000)
            ok, _ = validate_revision_frame(bytes(bad))
            self.assertFalse(ok)

    def test_strict_replay_does_not_promote_asserted_or_guessed_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "orig.sqlite"
            conn = sqlite3.connect(str(archive))
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
            conn.executescript(SCHEMA_SQL)
            conn.executemany(
                "INSERT INTO capture_inventory(filename, source, source_confidence) VALUES (?,?,?)",
                [("verified.jsonl", "BAND-TEST", "explicit_runtime"),
                 ("guessed.jsonl", "BAND-TEST", "unverified_hint")],
            )
            conn.commit()
            conn.close()
            cap = root / "captures"
            cap.mkdir()
            valid = _make_v21(seq=10)
            asserted = _make_v21(seq=11)
            rejected = _make_v21(seq=12)
            uuid = "fd4b0005-cce1-4033-93ce-002d5875f58a"
            rows = [
                {"t": 1, "uuid": uuid, "chunk": build_frame(valid).hex()},
                {"frame": {"t": 1, "uuid": uuid, "inner": valid.hex()}},
                {"frame": {"t": 2, "uuid": uuid, "inner": asserted.hex()}},
                {"event": "frame", "uuid": uuid, "inner_hex": rejected.hex(), "crc_ok": False},
            ]
            (cap / "verified.jsonl").write_text(
                "\n".join(json.dumps(row) for row in rows) + "\n", encoding="utf-8")
            _write_jsonl(cap / "guessed.jsonl", [_make_v21(seq=13)])
            copy = root / "copy.sqlite"
            report = run_replay(archive, copy, [cap])
            self.assertEqual(report["source_resolution_files"],
                             {"recorded_source": 1, "unverified_registry": 1})
            rev = report["per_revision"]["21"]
            self.assertEqual(rev["crc_provenance"],
                             {"wire_crc_verified": 2, "asserted_only": 1, "crc_rejected": 1})
            self.assertEqual(rev["newly_persisted"], 1)
            self.assertEqual(rev["unattributed"], 1)
            with closing(sqlite3.connect(str(copy))) as db:
                self.assertEqual(db.execute("SELECT sequence FROM revision_evidence").fetchall(), [(10,)])
                self.assertEqual(db.execute(
                    "SELECT source_confidence FROM capture_inventory WHERE filename='verified.jsonl'"
                ).fetchone()[0], "explicit_runtime")
            with closing(sqlite3.connect(str(archive))) as db:
                self.assertEqual(db.execute("SELECT COUNT(*) FROM revision_evidence").fetchone()[0], 0)

    def test_v18_epoch_presence_is_not_exact_payload_match_or_restore(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "orig.sqlite"
            epoch = 1_769_100_000
            conn = sqlite3.connect(str(archive))
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
            conn.execute("INSERT INTO history_sample VALUES (?, ?)", (epoch, b"stored"))
            conn.executescript(SCHEMA_SQL)
            conn.commit()
            conn.close()
            def frame(second, seq):
                inner = bytearray(112)
                inner[:2] = bytes([0x2F, 18])
                struct.pack_into("<IIH", inner, 3, seq, second, 0)
                return bytes(inner)
            cap = root / "captures"
            cap.mkdir()
            _write_jsonl(cap / "v18.jsonl", [frame(epoch, 1), frame(epoch + 1, 2), frame(epoch + 1, 2)])
            copy = root / "copy.sqlite"
            report = run_replay(archive, copy, [cap])
            self.assertEqual(report["v18_epoch_comparison"], {
                "existing_distinct_epochs": 1, "missing_distinct_epochs": 1,
                "comparison_scope": "timestamp_only_not_payload_or_source",
                "inserted_by_reference_harness": 0,
            })
            self.assertEqual(report["per_revision"]["18"]["exact_duplicates"], 0)
            self.assertEqual(report["after"]["history_sample"], 1)
            with closing(sqlite3.connect(str(copy))) as db:
                self.assertEqual(db.execute("SELECT v18_complete FROM capture_inventory").fetchone()[0], 0)

    def test_ambiguous_basename_cannot_inherit_flat_source_registration(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "orig.sqlite"
            conn = sqlite3.connect(str(archive))
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
            conn.executescript(SCHEMA_SQL)
            conn.execute(
                "INSERT INTO capture_inventory(filename, source, source_confidence) VALUES (?,?,?)",
                ("capture.jsonl", "BAND-TEST", "verified_registry"))
            conn.commit()
            conn.close()
            caps = root / "captures"
            for i in (1, 2):
                folder = caps / str(i) / "same"
                folder.mkdir(parents=True)
                _write_jsonl(folder / "capture.jsonl", [_make_v21(seq=i)])
            copy = root / "copy.sqlite"
            report = run_replay(archive, copy, [caps])
            self.assertEqual(report["source_resolution_files"], {"ambiguous_basename": 2})
            self.assertEqual(report["per_revision"]["21"]["unattributed"], 2)
            self.assertEqual(report["after"]["revision_evidence"], {})
            with closing(sqlite3.connect(str(copy))) as db:
                self.assertEqual(db.execute("SELECT COUNT(*) FROM capture_inventory").fetchone()[0], 3)

    def test_cross_transport_vs_same_transport_conflict_and_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "orig.sqlite"
            conn = sqlite3.connect(str(archive))
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
            conn.executescript(SCHEMA_SQL)
            conn.commit()
            conn.close()

            cap_dir = root / "captures"
            cap_dir.mkdir()
            v21_live = _make_v21(pkt=0x2B, unix=1_769_100_000, seq=10, accel_z=4096)
            v21_hist = _make_v21(pkt=0x2F, unix=1_769_100_000, seq=10, accel_z=4096)
            v21_conf = _make_v21(pkt=0x2F, unix=1_769_100_000, seq=10, accel_z=1234)
            r17_live = _make_r17(pkt=0x2B, unix=1_769_100_001, seq=11, sample_count=0)
            _write_jsonl(cap_dir / "cap.jsonl", [v21_live, v21_hist, v21_conf, r17_live])

            strict_copy = root / "strict.sqlite"
            res_strict = run_replay(archive, strict_copy, [cap_dir], attributed_source=None)
            self.assertEqual(res_strict["after"]["revision_evidence"], {})
            self.assertEqual(res_strict["after"]["unattributed_isolated_total"], 4)

            attr_copy = root / "attr.sqlite"
            res_attr = run_replay(archive, attr_copy, [cap_dir], attributed_source="BAND-TEST")
            self.assertEqual(res_attr["per_revision"]["21"]["newly_persisted"], 1)
            self.assertEqual(res_attr["per_revision"]["21"]["cross_transport_duplicates"], 1)
            self.assertEqual(res_attr["per_revision"]["21"]["conflicts"], 1)
            self.assertEqual(res_attr["per_revision"]["21"]["hydrated_and_decodable"], 1)
            self.assertEqual(res_attr["per_revision"]["21"]["native_swift_consumer_reach"]["relaunch_raw_tail_cap"], 1)
            self.assertEqual(res_attr["per_revision"]["17"]["newly_persisted"], 1)
            self.assertEqual(res_attr["per_revision"]["17"]["native_swift_consumer_reach"]["frames_with_waveform_samples"], 0)
            self.assertEqual(res_attr["after"]["revision_evidence_conflict"].get(21), 1)
            self.assertEqual(res_attr["restart_o1_skipped_files"], 0)
            self.assertEqual(res_attr["restart_eligible_files"], 1)
            self.assertIsNotNone(res_attr["peak_rss_mib"])
            self.assertGreater(res_attr["peak_rss_mib"], 0)


    def test_v20_quality_reports_declared_samples_without_counting_empty_slots(self):
        from whoop.records import V20DrainQuality, decode_v20

        inner = bytearray(2128)
        inner[:2] = b"\x2f\x14"
        struct.pack_into("<IIH", inner, 3, 1, 1_769_000_000, 0)
        inner[13] = 4
        struct.pack_into("<H", inner, 15, 25)
        # Two detector slots of three declared samples each; other slots empty.
        start = 17
        inner[start + 1] = 3
        struct.pack_into("<H", inner, start + 3, 200)
        struct.pack_into("<3i", inner, start + 22, -524288, 524288, 1)
        struct.pack_into("<3i", inner, start + 222, 7, 7, 7)
        record = decode_v20(bytes(inner))
        self.assertIsNotNone(record)
        quality = V20DrainQuality()
        self.assertIsNone(quality.valid_sample_fraction)
        quality.record(record)
        expected = {
            "frames": 1, "declared_samples": 6, "valid_samples": 5,
            "invalid_samples": 1, "valid_sample_fraction": 5 / 6,
            "saturated_samples": 1, "empty_detector_slots": 8,
            "flatline_slots": 1, "dark_active_blocks": 0,
        }
        self.assertEqual(quality.diagnostic_summary(), expected)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "orig.sqlite"
            with closing(sqlite3.connect(str(archive))) as conn:
                conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
                conn.executescript(SCHEMA_SQL)
                conn.commit()
            caps = root / "captures"
            caps.mkdir()
            _write_jsonl(caps / "v20.jsonl", [bytes(inner)])
            strict = run_replay(archive, root / "strict.sqlite", [caps])
            self.assertIsNone(strict["v20_optical_container_quality"])
            attributed = run_replay(archive, root / "attributed.sqlite", [caps],
                                    attributed_source="BAND-TEST")
            self.assertEqual(attributed["v20_optical_container_quality"], expected)
            self.assertEqual(attributed["per_revision"]["20"]["hydrated_and_decodable"], 1)


if __name__ == "__main__":
    unittest.main()
