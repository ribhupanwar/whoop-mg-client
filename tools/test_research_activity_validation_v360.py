"""Synthetic checks for experimental activity cycle and validation helpers."""
import unittest
import numpy as np
from tools import research_activity_cycles_workout_v354 as cycles
from tools import research_activity_validation_v360 as validation
from tools import research_activity_temporal_repair_v343 as temporal

def motion(reps=8):
    t=np.arange(reps*100)/50
    x=np.sin(np.pi*t)
    return np.column_stack([x,np.zeros_like(x),np.ones_like(x),x,np.zeros_like(x),np.zeros_like(x)])

class ResearchChecks(unittest.TestCase):
    def test_cycle_period(self):
        r=cycles.cycle_candidates(motion())
        self.assertEqual(r["accel_principal"]["count"],8)
        self.assertEqual(r["gyro_principal"]["count"],8)
    def test_variable_cadence_excursions(self):
        periods=[1.2,2.6]*4
        x=np.concatenate([np.sin(2*np.pi*np.arange(round(p*50))/round(p*50)) for p in periods])
        raw=np.column_stack([x,np.zeros_like(x),np.ones_like(x),x,np.zeros_like(x),np.zeros_like(x)])
        r=cycles.cycle_candidates(raw)
        self.assertEqual(r["accel_excursion"]["count"],8)
        self.assertEqual(r["gyro_excursion"]["count"],8)
    def test_excursion_gap_and_partial(self):
        s=np.sin(2*np.pi*np.arange(80)/20)
        self.assertIsNone(cycles.excursion_count(np.r_[s,np.zeros(50),s]))
        self.assertIsNone(cycles.excursion_count(s[:55]))
    def test_stationary_and_nonfinite(self):
        self.assertEqual(cycles.cycle_candidates(np.ones((800,6))),{})
        a=motion()
        a[3,0]=np.nan
        self.assertEqual(cycles.cycle_candidates(a),{})
    def test_gap_unknown(self):
        r=cycles.summarize([{"start":0,"end":4},{"start":7,"end":10}],[(0,4),(7,10)])
        self.assertEqual(r["activeSeconds"],7)
        self.assertEqual(r["gaps"][0]["kind"],"unknownCoverage")
    def test_overlap_rejected(self):
        with self.assertRaises(ValueError):
            cycles.summarize([{"start":0,"end":5},{"start":4,"end":7}],[(0,10)])
    def test_hr_causal(self):
        self.assertEqual(validation.align_hr([0,1,2,3,4],[(1,100),(4,120)],1),[None,100,100,None,120])
    def test_hr_nonmonotonic(self):
        with self.assertRaises(ValueError):
            validation.align_hr([1,0],[(0,90)])
    def test_participant_leakage(self):
        with self.assertRaises(ValueError):
            validation.evaluate([{"person":1}],[{"person":1}],[])
    def test_wrong_route_rejected(self):
        row={"split":"cal","person":1,"label":"press","truthLabel":"raise","completeTruth":True,"scored":True,"reps":8,"raw":motion()}
        self.assertEqual(validation.score([row],{"press":"accel_principal"})["wrongRoute"],1)
        self.assertEqual(validation.calibrate([row],{"press":"accel_principal"}),{})
    def test_no_temporal_bridge(self):
        self.assertEqual(temporal.repair(["a","b","a"],[{},{"a":.35,"b":.4},{}],[0,50,150],50),["a","b","a"])

if __name__=="__main__":
    unittest.main()
