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
        self.assertTrue(a.has_exact_framed_envelope)
        self.assertEqual(a.subsec_q15, 32767)
        malformed = decode_event(frame(1, 9, declared=4))
        self.assertFalse(malformed.has_exact_framed_envelope)
        self.assertEqual(malformed.sequence_raw, 1)
        short = decode_event(bytes([0x30, 2, 9, 0]))
        self.assertFalse(short.has_exact_framed_envelope)
        self.assertIsNone(short.unix)

    def test_live_decode_and_shadow_qualification_are_distinct(self):
        for raw, live, strict in (
            (frame(2, 9), True, True),
            (frame(2, 9) + b"x", True, False),
            (frame(2, 9, declared=3), False, False),
            (frame(2, 9)[:8], False, False),
            (frame(2, 9)[:4], True, False),  # existing Python compact form
        ):
            with self.subTest(raw=raw):
                parsed = decode_event(raw)
                self.assertEqual(parsed.sequence_raw, 2)
                self.assertEqual(parsed.envelope_complete, live)
                self.assertEqual(parsed.has_exact_framed_envelope, strict)
                self.assertEqual(ContactEventShadow().observe(
                    parsed, received_at=0, peer="a", generation=1,
                    clock_revision=1, clock_available=True),
                    "first" if strict else "incomparable")
                if not live:
                    self.assertEqual(parsed.decoded, {})
                    self.assertIsNotNone(parsed.rejection_reason)

    def test_unqualified_clock_events_cannot_erase_shadow_frontier(self):
        for eid in (13, 15, 16):
            for raw in (frame(3, eid, declared=4), frame(3, eid) + b"x", frame(3, eid)[:8]):
                with self.subTest(eid=eid, raw=raw):
                    shadow = ContactEventShadow()
                    def observe(b):
                        return shadow.observe(decode_event(b), received_at=0, peer="a",
                                              generation=1, clock_revision=1, clock_available=True)
                    self.assertEqual(observe(frame(1, 9, sub=5)), "first")
                    self.assertIsNone(observe(raw))
                    self.assertEqual(observe(frame(2, 10, sub=3)), "contradictory_source_regression")
                    self.assertIsNone(observe(frame(4, eid)))
                    self.assertEqual(observe(frame(2, 10, sub=3)), "first")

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
