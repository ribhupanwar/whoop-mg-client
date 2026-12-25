import struct
import unittest
from whoop.packets import decode_event
from whoop.contact_event_diagnostics import ContactEventShadow


def frame(seq, eid, unix=1_800_000_000, sub=0, body=b"", declared=None):
    return struct.pack("<BBHIHH", 0x30, seq, eid, unix, sub,
                       len(body) if declared is None else declared) + body


class ContactEventDiagnosticsTests(unittest.TestCase):
    def test_sequence_and_envelope_evidence_preserved(self):
        a = decode_event(frame(255, 9, sub=32767))
        b = decode_event(frame(0, 9, sub=32767))
        self.assertEqual((a.sequence_raw, b.sequence_raw), (255, 0))
        self.assertNotEqual(a, b)
        self.assertTrue(a.complete_envelope)
        self.assertEqual(a.subsec_q15, 32767)
        malformed = decode_event(frame(1, 9, declared=4))
        self.assertFalse(malformed.complete_envelope)
        self.assertEqual(malformed.sequence_raw, 1)
        short = decode_event(bytes([0x30, 2, 9, 0]))
        self.assertFalse(short.complete_envelope)
        self.assertIsNone(short.unix)

    def test_scope_replay_conflicts_and_wrap_without_loss_inference(self):
        shadow = ContactEventShadow()
        def observe(raw, receipt=100.0, peer="fixtureA", generation=1, revision=0, usable=True):
            return shadow.observe(decode_event(raw), received_at=receipt, peer=peer,
                                  generation=generation, clock_revision=revision,
                                  clock_available=usable)

        off = frame(254, 10, sub=4)
        battery = frame(255, 3, sub=5, body=bytes(20))
        on = frame(0, 9, sub=6)
        self.assertEqual(observe(off), "first")
        self.assertIsNone(observe(battery))
        self.assertEqual(observe(on), "newer")
        self.assertEqual(observe(off, receipt=101.0), "contradictory_source_regression")
        self.assertEqual(observe(on, receipt=102.0), "repeat_compatible")
        self.assertEqual(observe(frame(1, 10, sub=6)), "same_tick_conflict")
        self.assertEqual(observe(frame(2, 9, sub=6)), "same_tick_compatible")
        self.assertEqual(observe(frame(3, 9, sub=32768)), "incomparable")
        self.assertEqual(observe(frame(4, 9, unix=0)), "incomparable")
        self.assertEqual(observe(frame(5, 9, sub=7, declared=4)), "incomparable")
        self.assertEqual(observe(frame(6, 10, sub=7, body=b"x")), "incomparable")
        self.assertEqual(observe(frame(7, 9, sub=3)), "source_time_regression")
        self.assertEqual(observe(off, peer="fixtureB"), "first")
        self.assertEqual(observe(off, peer="fixtureB", generation=2), "first")
        self.assertEqual(observe(frame(8, 9, sub=7), peer="fixtureB", generation=2, usable=False), "incomparable")
        self.assertEqual(observe(off, peer="fixtureB", generation=2), "first")
        self.assertIsNone(observe(frame(9, 16), peer="fixtureB", generation=2))
        self.assertEqual(observe(on, peer="fixtureB", generation=2), "first")
        self.assertEqual(observe(on, peer="fixtureB", generation=2, revision=1), "first")
        self.assertEqual(observe(on, peer=None), "incomparable")
        self.assertEqual(shadow.last.sequence_raw, 0)
        self.assertEqual(shadow.last.received_at, 100.0)

if __name__ == "__main__":
    unittest.main()

