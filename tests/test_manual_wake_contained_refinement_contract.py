"""Portable source-derived wake-receipt identity witness, not native sleep execution.

Keep the physiological wake/tap boundary strict. A contained pre-tap detector
refinement may inherit an actual user acknowledgement, but not onset evidence.
"""
import datetime
import unittest
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Window:
    start: int
    end: int
    source: int
    edited: bool = False

    @property
    def identity(self):
        return f'{self.source}-{self.end}'


def same_night(window, identity):
    if not identity or window.end <= window.start:
        return False
    if window.identity == identity:
        return True
    try:
        old_start,old_end=map(int,identity.split('-'))
    except ValueError:
        return False
    if old_start<=0 or old_end<=old_start or abs(old_start-window.source)>7200:
        return False
    overlap=min(old_end,window.end)-max(old_start,window.start)
    return overlap>0 and overlap>=min(1800,min(old_end-old_start,window.end-window.start)//2)


def quick_target(window, mark_start, mark_wake, *, eligible=True, preview=False,
                 verdict='ok', strict):
    if preview or not eligible or verdict=='short' or window is None:
        return None
    if not (mark_start>0 and mark_wake>mark_start and window.start<mark_wake
            and window.end>mark_start and window.end>window.start and window.end-1<=mark_wake):
        return None
    if strict:
        if verdict!='ok' or window.edited or window.start<=0:
            return None
        overlap=min(window.end,mark_wake)-max(window.start,mark_start)
        intended=mark_wake-mark_start
        observed=window.end-window.start
        if overlap<max(3600,(intended+1)//2,(observed+1)//2):
            return None
        if (window.end-1)//86400 != mark_wake//86400 and window.end!=mark_wake:
            return None
    return window.identity


def manual_wake(window, identity, tap, *, contained):
    if window.edited or not identity or window.end<=window.start:
        return False
    if window.identity==identity:
        return True
    try:
        old_start,old_end=map(int,identity.split('-'))
    except ValueError:
        return False
    if old_start<=0 or old_end<=old_start or window.end>(tap if tap is not None else old_end):
        return False
    if same_night(window,identity):
        return True
    return (contained and tap is not None and old_end<=tap and window.start>0
            and window.source>0 and window.start<=old_start and window.source<=old_start
            and old_end<=window.end and old_end-old_start>=3600 and window.end-window.start<=86400)


class ManualWakeContract(unittest.TestCase):
    def setUp(self):
        self.base=int(datetime.datetime(2026,12,25,tzinfo=datetime.timezone.utc).timestamp())
        self.wake=self.base+7*3600
        self.tap=self.wake+300
        self.old=self.window(self.base+3*3600,self.wake)

    @staticmethod
    def window(start,end,edited=False):
        return Window(start,end,start,edited)

    def test_exact_and_fully_contained_pretap_refinement_survives_repeated_refresh(self):
        revised=self.window(self.base,self.wake)
        late=self.window(self.base,self.wake+120)
        self.assertFalse(same_night(revised,self.old.identity))
        self.assertFalse(manual_wake(revised,self.old.identity,self.tap,contained=False))
        for candidate in (self.old,revised,late,revised,late):
            self.assertTrue(manual_wake(candidate,self.old.identity,self.tap,contained=True))
        self.assertTrue(manual_wake(self.window(self.base+2*3600,self.wake),self.old.identity,self.tap,contained=False))

    def test_unrelated_posttap_ambiguous_and_incomplete_receipts_fail(self):
        bad=(self.window(self.base,self.tap+600),self.window(self.base,self.wake-60),
             self.window(self.base+19*3600,self.base+25*3600),self.window(self.base-19*3600,self.wake),
             self.window(self.base,self.wake,True))
        for candidate in bad:
            self.assertFalse(manual_wake(candidate,self.old.identity,self.tap,contained=True),candidate)
        revised=self.window(self.base,self.wake)
        for tap in (None,0,self.wake-1):
            self.assertFalse(manual_wake(revised,self.old.identity,tap,contained=True))
        self.assertFalse(manual_wake(revised,'invalid',self.tap,contained=True))
        # Legacy overlapping contraction remains supported; no new broad
        # identity or extension without a real tap.
        self.assertTrue(manual_wake(self.window(self.base+3*3600+60,self.wake-60),
            self.old.identity,None,contained=True))

    def test_shared_action_receipt_and_quick_wake_result(self):
        revised=self.window(self.base,self.wake)
        resumed=self.window(self.base,self.tap+600)
        # A stale pending bit is not permission if the existing receipt
        # already matches. A later resumed session may still offer End.
        self.assertTrue(manual_wake(revised,self.old.identity,self.tap,contained=True))
        self.assertFalse(manual_wake(resumed,self.old.identity,self.tap,contained=True))
        mark_start=self.base; mark_wake=self.tap
        def target(window, eligible=True, preview=False, short=False):
            return quick_target(window, mark_start, mark_wake,
                                eligible=eligible, preview=preview,
                                verdict='short' if short else 'ok', strict=True)
        self.assertEqual(target(self.old), self.old.identity)
        self.assertIsNone(target(self.old,eligible=False))
        self.assertIsNone(target(self.old,preview=True))
        self.assertIsNone(target(self.old,short=True))
        self.assertIsNone(target(resumed))
        self.assertIsNone(target(self.window(self.base-7*3600,self.base)))

    def test_quick_wake_reviewer_edge_source_derived_model(self):
        start=1_798_156_800  # arbitrary synthetic UTC date
        morning=start+7*3600
        old=Window(start,morning,start)
        for mark_from,mark_to,verdict in (
                (morning-1,morning+3600,'ok'),
                (morning-1,morning+24*3600,'long'),
                (start,start+24*3600,'long'),
                (morning-3600,morning+7*3600,'ok')):
            # Direct translation of old Swift gate demonstrates the false
            # selection; this is not execution of Swift or a device trace.
            self.assertEqual(quick_target(old,mark_from,mark_to,verdict=verdict,strict=False),old.identity)
            self.assertIsNone(quick_target(old,mark_from,mark_to,verdict=verdict,strict=True))
        original=Window(start+3*3600,morning,start+3*3600)
        self.assertEqual(quick_target(original,start,morning+300,strict=True),original.identity)
        midnight=(start//86400+1)*86400
        previous=Window(midnight-6*3600,midnight-1800,midnight-6*3600)
        self.assertIsNone(quick_target(previous,midnight-6*3600,midnight+3600,strict=True))
        exact=Window(midnight-7*3600,midnight,midnight-7*3600)
        self.assertEqual(quick_target(exact,exact.start,midnight,strict=True),exact.identity)
        next_night=Window(midnight,midnight+7*3600,midnight)
        self.assertEqual(quick_target(next_night,midnight,next_night.end+300,strict=True),next_night.identity)

    def test_source_paths_share_existing_wake_receipt_and_gate_action(self):
        root=Path(__file__).resolve().parents[1]
        session=(root/'ios/Strap/Analysis/SleepSession.swift').read_text()
        band=(root/'ios/Strap/Band/BandLink.swift').read_text()
        home=(root/'ios/Strap/HomeView.swift').read_text()
        presentation=(root/'ios/Strap/HomeSleepPresentation.swift').read_text()
        self.assertIn('SleepCorrectionStore.sourceDistance(oldStart, sourceStartUnix, toleranceS: 2 * 3600)',session)
        self.assertIn('guard endUnix <= (confirmedAtUnix ?? previousEnd)',session)
        self.assertIn('previousStart >= startUnix, previousStart >= sourceStartUnix',session)
        self.assertIn('previousEnd <= endUnix',session)
        self.assertIn('previousEnd - previousStart >= SleepDetect.minSleepS',session)
        self.assertIn('session.matchesManualWake(sessionID: manuallyEndedSleepID, confirmedAtUnix: manuallyEndedAt)',band)
        self.assertIn('session.matchesManualWake(sessionID: wakeID, confirmedAtUnix: wakeTap)',band)
        self.assertIn('SavedBandMetrics.restoringManualWake(in: saved, defaults: .standard)',band)
        self.assertIn('SavedBandMetrics.restoringManualWake(in: updated, defaults: .standard)',band)
        self.assertEqual(home.count('store.band.shouldOfferManualSleepEnd(for: session)'),2)
        self.assertIn('HomeSleepPresentation.shouldOfferEndSleep(session: latest,',band)
        self.assertNotIn('endSleepButton(sessionID: store.band.summary?.latestSleepWakePending == true ?',home)
        self.assertIn('guard let session, !session.isEdited, wakePending else { return false }',presentation)
        self.assertIn('return !session.matchesManualWake(sessionID: manualWakeSessionID',presentation)
        details=(root/'ios/Strap/SleepAnalysisView.swift').read_text()
        coach=(root/'ios/Strap/SleepCoachView.swift').read_text()
        store=(root/'ios/Strap/AppStore.swift').read_text()
        self.assertIn('store.band.shouldOfferManualSleepEnd(for: session)',details)
        self.assertIn('guard band.confirmManualSleepEnd(sessionID: session.lifecycleID) else { return false }',store)
        self.assertIn('let accepted = target.map { store.endSleepNow(expectedSessionID: $0) } ?? false',coach)
        self.assertNotIn('sleep lifecycle & morning metrics updated',coach)
        self.assertIn('no new sleep confirmation recorded',presentation)


if __name__=='__main__':
    unittest.main()
