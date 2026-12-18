import struct
import unittest
from tools.research.cycling_context import decode_csc,CrankEvidence,Cadence,ExternalRide,cycling_shadow

def msg(revs,ticks,wheel=False):
    prefix=bytes([3 if wheel else 2])
    return prefix+(struct.pack('<IH',200,400) if wheel else b'')+struct.pack('<HH',revs,ticks)

class EvidenceTests(unittest.TestCase):
    def test_length_flags_and_wheel_only(self):
        self.assertIsNone(decode_csc(bytes([1])+struct.pack('<IH',200,400)))
        for p in (b'',b'\x00',b'\x04',msg(1,2)[:-1],msg(1,2)+b'\x00'):
            with self.assertRaises(ValueError):decode_csc(p)
        self.assertEqual(decode_csc(msg(12,1200,True)).revolutions,12)
    def test_wrapped_crank_counter_and_64_second_clock(self):
        p=CrankEvidence('bike')
        self.assertIsNone(p.feed('bike',1000,msg(65534,64512)))
        v=p.feed('bike',4000,msg(2,2048))
        self.assertEqual(v.rpm,80)
    def test_disconnect_and_stale_no_claim(self):
        p=CrankEvidence('bike')
        p.feed('bike',1000,msg(10,1000))
        self.assertIsNone(p.feed('bike',66000,msg(12,3048)))
        p.reset()
        self.assertIsNone(p.feed('bike',67000,msg(14,5000)))
    def test_coasting_repeat_no_vote(self):
        p=CrankEvidence('bike')
        p.feed('bike',1000,msg(10,1000))
        self.assertIsNone(p.feed('bike',2000,msg(10,1000)))
        v=p.feed('bike',4000,msg(14,4072));self.assertEqual(v.start,1000)
    def test_out_of_order_resets_no_vote(self):
        p=CrankEvidence('bike')
        p.feed('bike',1000,msg(10,1000))
        self.assertIsNone(p.feed('bike',900,msg(11,1200)))
        self.assertIsNone(p.feed('bike',3000,msg(12,3048)))
    def call(self,**options):
        vals=dict(proposed='workout',start=1000,end=10000,now=10200,worn=True,clock_verified=True,
                  allowed_cadence_source='bike',allowed_watch_source='watch')
        vals.update(options);return cycling_shadow(**vals)
    def test_aligned_independent_pedal_support(self):
        p=CrankEvidence('bike')
        p.feed('bike',1000,msg(10,1000))
        a=p.feed('bike',5000,msg(16,5096)); b=p.feed('bike',9000,msg(22,9192))
        self.assertTrue(self.call(cadence=[a,b])['would_support_cycling'])
        self.assertFalse(self.call(cadence=[a,a])['would_support_cycling'])
        self.assertFalse(self.call(cadence=[a,Cadence('amy-other-bike',5000,9000,90)])['would_support_cycling'])
        self.assertFalse(self.call(cadence=[a,b],manual_label=True)['would_support_cycling'])
        self.assertFalse(self.call(cadence=[a,b],proposed='rowing')['would_support_cycling'])
    def test_gps_is_not_a_bike_sensor(self):
        for kph in (0,8,27,85):
            r=self.call(gps_speed_kph=kph)
            self.assertFalse(r['would_support_cycling'])
            self.assertTrue(r['diagnostic_only'])
    def test_watch_corroboration_and_no_circular_export(self):
        p=ExternalRide('watch','independent-session','cycling',500,10001)
        self.assertTrue(self.call(watch_ride=p)['would_support_cycling'])
        q=ExternalRide('watch','reimported-session','cycling',500,10001,True)
        self.assertFalse(self.call(watch_ride=q)['would_support_cycling'])
        self.assertFalse(self.call(watch_ride=p,allowed_watch_source='another-device')['would_support_cycling'])
        self.assertFalse(self.call(watch_ride=p,clock_verified=False)['would_support_cycling'])
        self.assertFalse(self.call(watch_ride=p,worn=False)['would_support_cycling'])
        self.assertFalse(self.call(watch_ride=p,start=499)['would_support_cycling'])
