from pathlib import Path
import json, unittest
import numpy as np
import struct
from tools.research.walking_stairs_shadow import probability,shadow,parse_model
from whoop.records import V21_INNER_LEN

def packet(sec,seq):
    b=bytearray(V21_INNER_LEN)
    b[0:2]=bytes((0x2f,21))
    struct.pack_into('<IIH',b,3,seq,sec,8192)
    b[13:20]=bytes((4,100,0,100,0,3,0))
    b[620:632]=bytes((100,0,100,0,5,2,0,0,0,0,0,0))
    return bytes(b)



MODEL=json.loads((Path(__file__).resolve().parents[1] / 'docs/research/walking-stairs-shadow-v1.json').read_text())
def frames(first=1000):
    return [packet(first+i,i) for i in range(10)]
class WalkingShadowTests(unittest.TestCase):
    def test_nonwalking_and_unknown_never_changed(self):
        for sport in ('cycling','rowing','elliptical','strength_training','running','unknown'):
            self.assertEqual(shadow(sport,frames(),MODEL,crc_provenance=True),[])
    def test_requires_crc_and_full_window(self):
        self.assertEqual(shadow('walking',frames(),MODEL),[])
        self.assertEqual(shadow('walking',frames()[:9],MODEL,crc_provenance=True),[])
    def test_original_packet_time_is_kept(self):
        result=shadow('walking',frames(),MODEL,crc_provenance=True)
        self.assertEqual(len(result),1)
        self.assertEqual(result[0]['clock_q15'],1000*32768+8192)
        self.assertTrue(result[0]['diagnostic_only'])
    def test_missing_second_never_compacted(self):
        p=frames()
        self.assertEqual(shadow('walking',p[:5]+p[6:]+[packet(1075,80)],MODEL,crc_provenance=True),[])
    def test_rotation_and_modality_gain_invariance(self):
        rng=np.random.default_rng(23)
        x=rng.normal(size=(250,6));x[:,2]+=9.81
        R,_=np.linalg.qr(rng.normal(size=(3,3)))
        if np.linalg.det(R)<0:R[:,0]*=-1
        y=np.hstack([2.4*x[:,:3]@R,.61*x[:,3:]@R])
        self.assertAlmostEqual(probability(MODEL,x),probability(MODEL,y),places=8)
    def test_shadow_model_is_not_activation_authority(self):
        clone=dict(MODEL,validated_for_production=True)
        with self.assertRaises(ValueError): parse_model(clone)
    def test_same_packet_on_both_transports_not_added_as_extra_motion(self):
        p=frames()
        dup=bytearray(p[2]);dup[0]=0x2b
        self.assertEqual(shadow('walking',p,MODEL,crc_provenance=True),
                         shadow('walking',p[:3]+[bytes(dup)]+p[3:],MODEL,crc_provenance=True))

if __name__ == "__main__":
    unittest.main()
