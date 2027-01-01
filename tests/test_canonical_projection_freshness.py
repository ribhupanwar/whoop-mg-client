"""Source-derived durable-tail contract using synthetic SQLite rows; not native execution."""
import json, re, sqlite3, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
BASE = 1_800_000_000


def decide(tail, published, has_metrics, missing=False, outdated=False):
    if tail is None: return 'deferred' if has_metrics else 'current'
    if published is not None and published > tail: return 'deferred'
    if published != tail or missing or outdated: return 'refresh'
    return 'current'


class CanonicalProjectionFreshnessTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:'); self.addCleanup(self.db.close)
        self.source = (ROOT/'ios/Strap/Band/HistoryDatabase.swift').read_text()
        ddl = re.search(r'try execute\("(CREATE TABLE IF NOT EXISTS history_sample [^"\n]+)"\)',self.source).group(1)
        self.db.execute(ddl)
    def put(self, sql_unix, payload_unix=None, raw=None):
        if raw is None: raw=json.dumps({'header':{'unix':sql_unix if payload_unix is None else payload_unix,'version':18}}).encode()
        self.db.execute('INSERT INTO history_sample VALUES (?,?)',(sql_unix,raw)); self.db.commit()
    def probe(self, now=BASE+100):
        m=re.search(r'func verifiedCanonicalProjectionTail\(.*?let statement = try prepare\("([^"\n]+)"\)',self.source,re.S)
        if m is None: self.fail('Missing production query')
        row=self.db.execute(m.group(1)).fetchone()
        if row is None: return None
        unix,raw=row; header=json.loads(raw)['header']
        if not (1_600_000_000<=unix<=min(now,2_500_000_000) and header['unix']==unix and header['version']==18): raise ValueError('unverified tail')
        return unix
    def test_idempotent_relaunch_new_tail_and_equal_control(self):
        self.put(BASE); self.put(BASE+60)
        self.assertEqual(decide(self.probe(),BASE,True),'refresh')
        self.assertEqual(decide(self.probe(),BASE+60,True),'current')
        self.assertEqual(decide(self.probe(),BASE+61,True),'deferred')
    def test_empty_corrupt_mismatched_future_do_not_certify_current(self):
        self.assertIsNone(self.probe()); self.assertEqual(decide(None,None,False),'current'); self.assertEqual(decide(None,BASE,True),'deferred')
        self.put(BASE); self.put(BASE+1,BASE)
        with self.assertRaises(ValueError): self.probe()
        self.put(BASE+2,raw=b'{')
        with self.assertRaises(json.JSONDecodeError): self.probe()
        self.put(BASE+101)
        with self.assertRaises(ValueError): self.probe()
        self.assertEqual(self.db.execute('SELECT COUNT(*) FROM history_sample').fetchone()[0],4)
    def test_same_tail_hints_and_bounded_watermark(self):
        self.put(BASE)
        self.assertEqual(decide(self.probe(),BASE,True,missing=True),'refresh')
        self.assertEqual(decide(self.probe(),BASE,True,outdated=True),'refresh')
        self.assertEqual(decide(self.probe(),BASE,True),'current')
        link=(ROOT/'ios/Strap/Band/BandLink.swift').read_text()
        self.assertIn('if lastSameTailRepair == stamp { return true }',link)
    def test_real_route_and_stale_callback_guards(self):
        link=(ROOT/'ios/Strap/Band/BandLink.swift').read_text()
        foreground=link.split('private func runForegroundHistoryMaintenance()',1)[1].split('private func retainCanonicalProjectionPending()',1)[0]
        recovery=link.split('private func recoverSavedCaptures()',1)[1].split('private func cancelHistoricalBackfill()',1)[0]
        self.assertIn('refreshCanonicalProjectionAndContinue()',foreground); self.assertIn('refreshCanonicalProjectionAndContinue()',recovery)
        probe=link.split('private func inspectCanonicalProjectionFreshness(',1)[1].split('private func refreshCanonicalProjectionAndContinue()',1)[0]
        for gate in ('self.preferredBandID == preferred','self.pendingPairID == pendingPair','self.activeRevisionDeviceID == source','self.connectionGeneration == connection','self.historySyncGeneration == sync','self.retainedHistoryRevision == retained','!self.isSavingHistory'):
            self.assertIn(gate,probe)
        self.assertIn('completion(false)',probe); self.assertIn('continueAfterHydratedArchive(outcome)',link)
        self.assertIn('failed/no-record foreground drain',link)

    def test_one_coalesced_external_request_after_stale_callback(self):
        # Independent behavioral model of request/consume, including a denied
        # callback and a genuinely new intent while A is active.
        class Probe:
            def __init__(self): self.pending=None; self.running=False; self.started=0
            def resume(self, owner, eligible=True):
                if self.pending is not None and self.pending != owner: self.pending=None
                if not self.running and eligible and self.pending == owner:
                    self.pending=None; self.running=True; self.started+=1
            def request(self, owner, eligible=True): self.pending=owner; self.resume(owner,eligible)
            def complete(self, owner, eligible=True): self.running=False; self.resume(owner,eligible)
        p=Probe(); p.request('A'); p.request('A'); self.assertEqual(p.started,1)
        p.complete('A'); self.assertEqual(p.started,2)
        p.complete('A'); self.assertEqual(p.started,2)
        p.request('A'); p.request('A'); p.complete('B'); self.assertEqual(p.started,3); self.assertIsNone(p.pending)
        p.request('B',False); self.assertEqual(p.pending,'B'); p.resume('B'); self.assertEqual(p.started,4)
        link=(ROOT/'ios/Strap/Band/BandLink.swift').read_text()
        self.assertIn('pendingCanonicalProjectionOwner = canonicalProjectionOwner',link)
        self.assertIn('guard requestedOwner == canonicalProjectionOwner else',link)
        self.assertIn('pendingCanonicalProjectionOwner = nil // consume exactly one external intent',link)
        self.assertIn('defer { self.resumePendingCanonicalProjectionProbe() }',link)
        self.assertNotIn('canonicalActive: isAnalyzingHistory || historyNeedsHydration',link)
