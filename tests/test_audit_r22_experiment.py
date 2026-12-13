import json
import struct
import unittest

from tools.audit_r22_experiment import audit_lines, COMMAND, DATA, MASTER_KEY
from whoop.crc import crc16_modbus
from whoop.framing import build_frame


def marker(name, **fields):
    return {"marker": name, **fields}


def wire(inner, uuid=DATA, inbound=True):
    raw = bytearray(build_frame(inner))
    if inbound:
        raw[4:6] = b"\x01\x00"
        raw[6:8] = crc16_modbus(raw[:6]).to_bytes(2, "little")
    return {"uuid": uuid, "chunk": raw.hex()}


def policy(op, seq, value, *, response_value=None):
    key = MASTER_KEY.encode().ljust(32, b"\0")
    request = bytes((35, seq, op, 1)) + key
    if op == 120:
        request += str(value).encode().ljust(32, b"\0")
    response = (bytes((36, seq, op, seq, 1, 1)) + key
                + str(value if response_value is None else response_value).encode().ljust(32, b"\0"))
    return [{"type": "command_tx", "seq": seq, "opcode": op, "frame": build_frame(request).hex()},
            wire(response, COMMAND)]


def record(revision=18, epoch=900, index=1, changed=False):
    raw = bytearray(112 if revision == 18 else 176)
    raw[:2] = bytes((47, revision))
    struct.pack_into("<IIH", raw, 3, index, epoch, 0)
    raw[-1] = int(changed)
    return bytes(raw)


def experiment(baseline=None, enabled=None):
    baseline = [record()] if baseline is None else baseline
    enabled = [record()] if enabled is None else enabled
    return [marker("session_start"), *policy(128, 1, 2), marker("r22_peek_start", phase="baseline"),
            *(wire(p) for p in baseline), marker("r22_peek_end", phase="baseline"),
            *policy(120, 2, 1), *policy(128, 3, 1), marker("r22_enabled_window", cutoff_estimated_unix=1000),
            marker("r22_peek_start", phase="enabled"), *(wire(p) for p in enabled),
            marker("r22_peek_end", phase="enabled"), *policy(120, 4, 2), *policy(128, 5, 2),
            *policy(128, 6, 2), marker("r22_restore_end"), marker("session_end")]


def run(rows, **kwargs):
    return audit_lines((json.dumps(row) for row in rows), **kwargs)


class R22ExperimentAuditTests(unittest.TestCase):
    def test_identical_archive_is_inconclusive_even_with_verified_policy(self):
        result = run(experiment())
        self.assertEqual(result["outcome"], "inconclusive_stale_history_replay")
        self.assertTrue(result["stored_master_enable_confirmed"])
        self.assertTrue(result["stored_master_restoration_confirmed"])
        self.assertEqual(result["verified_policy_responses"], {"get": 4, "set_ack": 2})
        self.assertFalse(result["effective_policy_verified"])

    def test_new_records_are_distinct_and_cutoff_inclusive(self):
        payload = record(22, 1000, 2)
        result = run(experiment(enabled=[payload, payload, record(18, 999, 3)]))
        self.assertEqual(result["outcome"], "r22_observed_after_estimated_cutoff")
        self.assertEqual(result["new_distinct_at_or_after_estimated_cutoff"], {22: 1})
        self.assertFalse(result["band_clock_alignment_verified"])

    def test_equal_identity_changed_payload_is_not_fresh(self):
        result = run(experiment([record(22, 1000)], [record(22, 1000, changed=True)]))
        self.assertEqual(result["outcome"], "inconclusive_conflicting_record_identity")
        self.assertEqual(result["new_distinct_at_or_after_estimated_cutoff"], {})

    def test_asserted_markers_cannot_replace_raw_readback(self):
        rows = experiment(enabled=[record(22, 1001)])
        rows = [r for r in rows if not (r.get("type") == "command_tx" or r.get("uuid") == COMMAND)]
        result = run(rows)
        self.assertEqual(result["outcome"], "inconclusive_integrity_or_lifecycle")
        self.assertFalse(result["stored_master_enable_confirmed"])

    def test_corrupt_or_wrong_value_restore_is_inconclusive(self):
        rows = experiment()
        pos = next(i for i, r in enumerate(rows) if r.get("seq") == 4)
        rows[pos:pos+2] = policy(120, 4, 2, response_value=1)
        self.assertFalse(run(rows)["stored_master_restoration_confirmed"])
        rows = experiment()
        pos = next(i for i, r in enumerate(rows) if r.get("uuid") == DATA)
        raw = bytearray.fromhex(rows[pos]["chunk"])
        raw[-1] ^= 1
        rows[pos]["chunk"] = raw.hex()
        self.assertFalse(run(rows)["complete_experiment_evidence"])

    def test_split_across_phase_boundary_is_not_a_record(self):
        rows = experiment()
        pos = next(i for i, r in enumerate(rows) if r.get("uuid") == DATA)
        raw = rows[pos]["chunk"]
        rows[pos]["chunk"] = raw[:38]
        rows.insert(pos+2, {"uuid": DATA, "chunk": raw[38:]})
        result = run(rows)
        self.assertFalse(result["complete_experiment_evidence"])
        self.assertEqual(result["archived_observations"]["baseline"], 0)
        self.assertGreater(result["problems"]["abandoned_partial_bytes"], 0)

    def test_late_policy_commands_cannot_reuse_completed_restoration(self):
        rows = experiment() + policy(120, 7, 1)
        result = run(rows)
        self.assertFalse(result["complete_experiment_evidence"])
        self.assertFalse(result["stored_master_restoration_confirmed"])
        self.assertEqual(result["problems"]["policy_request_outside_expected_phase"], 1)

    def test_bounded_tracking_and_incomplete_lifecycle(self):
        result = run(experiment(enabled=[record(), record(index=2)]), max_archived=1)
        self.assertEqual(result["problems"]["archive_tracking_limit"], 1)
        self.assertFalse(result["complete_experiment_evidence"])
        self.assertFalse(run(experiment()[:-1])["complete_experiment_evidence"])

    def test_unknown_direction_and_mirror_only_do_not_count(self):
        rows = experiment(enabled=[])
        pos = next(i for i, r in enumerate(rows) if r.get("marker") == "r22_peek_end" and r.get("phase") == "enabled")
        rows[pos:pos] = [wire(record(22, 1000), inbound=False), {"frame": {"uuid": DATA, "inner": record(22, 1000).hex()}}]
        result = run(rows)
        self.assertEqual(result["archived_observations"]["enabled"], 0)
        self.assertEqual(result["problems"]["non_inbound_wire"], 1)
        self.assertFalse(result["complete_experiment_evidence"])


if __name__ == "__main__":
    unittest.main()
