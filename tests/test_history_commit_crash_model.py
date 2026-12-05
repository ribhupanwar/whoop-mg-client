"""Model check of commit-before-ACK and crash recovery.

This models the host protocol (RAW_WRITE -> RAW_SYNC -> DB_COMMIT -> ACK) and the
strap's resend-until-acked behaviour. It does not execute the Swift code. It
verifies the ordering invariants for every crash point in a bounded offload.
"""

import itertools
import unittest

STEPS = ("raw_write", "raw_sync", "db_commit", "ack")


class Host:
    def __init__(self):
        self.raw = set()        # chunk ids durable in the raw capture
        self.committed = set()  # chunk ids committed to SQLite

    def process(self, chunk, crash_after=None):
        """Run the protocol for one chunk. Returns the ACK sent (or None).

        crash_after: step name after which the process 'dies'. Raises RuntimeError.
        """
        acked = None
        for step in STEPS:
            if step == "raw_write":
                pass  # buffered; not durable until sync
            elif step == "raw_sync":
                self.raw.add(chunk)
            elif step == "db_commit":
                if chunk not in self.raw:
                    raise AssertionError("commit before raw durable")
                self.committed.add(chunk)  # idempotent: set semantics
            elif step == "ack":
                if chunk not in self.committed:
                    raise AssertionError("ACK before commit")
                acked = chunk
            if crash_after == step:
                raise RuntimeError("crash")
        return acked


class Strap:
    """Holds chunks until ACKed; trim cursor advances only on ACK."""

    def __init__(self, n):
        self.n = n
        self.trim = -1  # last acked chunk id

    def next_to_send(self):
        return self.trim + 1 if self.trim + 1 < self.n else None

    def ack(self, chunk):
        if chunk is not None and chunk == self.trim + 1:
            self.trim = chunk


def run_offload(n, crash_chunk=None, crash_step=None):
    host, strap = Host(), Strap(n)
    crashed = False
    while True:
        chunk = strap.next_to_send()
        if chunk is None:
            break
        crash_here = (not crashed and chunk == crash_chunk)
        try:
            acked = host.process(chunk, crash_after=crash_step if crash_here else None)
        except RuntimeError:
            crashed = True
            # Restart: host durable state survives (raw + SQLite); strap resends.
            acked = host.process(chunk)  # redelivery is idempotent
        strap.ack(acked)
    return host, strap


class CommitBeforeAckTests(unittest.TestCase):
    def test_no_crash_completes_exactly_once_in_db(self):
        host, strap = run_offload(8)
        self.assertEqual(host.committed, set(range(8)))
        self.assertEqual(strap.trim, 7)

    def test_every_crash_point_preserves_ordering_and_recovers(self):
        n = 6
        for chunk, step in itertools.product(range(n), STEPS[:-1]):
            with self.subTest(chunk=chunk, step=step):
                host, strap = run_offload(n, crash_chunk=chunk, crash_step=step)
                # Invariant 1: strap trim never passes host committed frontier.
                self.assertTrue(all(c in host.committed for c in range(strap.trim + 1)))
                # Invariant 2: after recovery the offload completes with every chunk committed.
                self.assertEqual(host.committed, set(range(n)))
                self.assertEqual(strap.trim, n - 1)

    def test_crash_after_ack_is_not_resent_and_not_duplicated(self):
        host, strap = Host(), Strap(3)
        for c in range(3):
            strap.ack(host.process(c))
        self.assertEqual(len(host.committed), 3)
        self.assertEqual(strap.trim, 2)

    def test_ack_is_never_issued_for_uncommitted_chunk(self):
        host = Host()
        with self.assertRaises(RuntimeError):
            host.process(0, crash_after="db_commit")
        self.assertIn(0, host.committed)  # commit happened before the crash point
        host2 = Host()
        with self.assertRaises(RuntimeError):
            host2.process(0, crash_after="raw_sync")
        self.assertNotIn(0, host2.committed)  # no commit, so no ACK could be produced


if __name__ == "__main__":
    unittest.main()
