import unittest
from dataclasses import replace

from tests.test_activity_mg_capture import imu, records
from whoop.accuracy.activity_sensor_fusion_v27 import Summary, TICK, MOTION_DOMAIN
from whoop.accuracy.activity_fusion_model_v28 import (
    Example, JOINT_DOMAIN, R21_HYBRID_DOMAIN, DSADS_DOMAIN, descriptor, fit,
    evaluate, capture_replay,
)


class FusionModelTests(unittest.TestCase):
    def examples(self,domain=MOTION_DOMAIN,width=48,offset=None):
        origin=tuple(offset) if offset is not None else (0.,)*width
        def row(p,y,x):
            return Example(p,domain,"wrist",y,tuple(v+x for v in origin))
        tr=[row(str(p),y,x+d) for p,d in [(1,0),(2,.1),(3,-.1)]
            for y,x in [("work",0),("rest",10)]]
        cal=[row(str(p),y,x+d) for p,d in [(4,0),(5,.02)]
             for y,x in [("work",0),("rest",10),(None,50)] for _ in range(2)]
        te=[row("6","work",0),row("6","rest",10),row("6",None,50)]
        return tr,cal,te

    def test_subject_disjoint_calibration_and_unknown_rejection(self):
        tr,cal,te=self.examples()
        m=fit(tr,cal,MOTION_DOMAIN,"wrist")
        self.assertEqual(evaluate(m,te),dict(known=2,correct=2,wrong_accepted=0,
                            known_abstained=0,non_target=1,non_target_rejected=1))
        self.assertEqual(set(dict(m.gates)),{"work","rest"})
        self.assertTrue(all(g.participants>=2 and g.support>=3 for _,g in m.gates))

    def test_domain_placement_width_and_invalid_values(self):
        tr,cal,te=self.examples()
        m=fit(tr,cal,MOTION_DOMAIN,"wrist")
        self.assertIsNone(m.decide(te[0].values,DSADS_DOMAIN,"wrist").label)
        self.assertIsNone(m.decide(te[0].values,MOTION_DOMAIN,"ankle").label)
        self.assertIsNone(m.decide(te[0].values[:32],MOTION_DOMAIN,"wrist").label)
        self.assertIsNone(m.decide((float("nan"),)*48,MOTION_DOMAIN,"wrist").label)

    def test_overlap_missing_negatives_and_mixed_domain_fail(self):
        tr,cal,te=self.examples()
        with self.assertRaises(ValueError):
            fit(tr,cal+[replace(cal[0],participant="1")],MOTION_DOMAIN,"wrist")
        with self.assertRaises(ValueError):
            fit(tr,[r for r in cal if r.label is not None],MOTION_DOMAIN,"wrist")
        with self.assertRaises(ValueError):
            fit(tr,[replace(cal[0],domain=DSADS_DOMAIN)]+cal[1:],MOTION_DOMAIN,"wrist")
        m=fit(tr,cal,MOTION_DOMAIN,"wrist")
        with self.assertRaises(ValueError):
            evaluate(m,[replace(te[0],participant="4")])

    def test_ambiguous_class_or_single_person_support_abstains(self):
        tr,cal,_=self.examples()
        cal=[replace(r,label=None) if r.participant=="5" and r.label=="work" else r for r in cal]
        m=fit(tr,cal,MOTION_DOMAIN,"wrist")
        self.assertNotIn("work",dict(m.gates))
        self.assertIsNone(m.decide(tr[0].values,MOTION_DOMAIN,"wrist").label)

    def test_explicit_joint_context_not_fallback(self):
        blocks=[imu(i) for i in range(10)]
        t=1000*TICK+123
        rows=[Summary("a","c",t+i*TICK,t+(i+1)*TICK,True,True,100,1) for i in range(10)]
        motion=descriptor(blocks,MOTION_DOMAIN)
        joint=descriptor(blocks,JOINT_DOMAIN,source="a",clock="c",summaries=rows)
        self.assertEqual(len(joint),58)
        self.assertEqual(joint[:48],motion)
        self.assertEqual(joint[:32],descriptor(blocks,R21_HYBRID_DOMAIN))
        self.assertIsNone(descriptor(blocks,JOINT_DOMAIN,source="a",clock="c",summaries=rows[:9]))
        self.assertIsNone(descriptor(blocks,JOINT_DOMAIN,source="b",clock="c",summaries=rows))
        self.assertIsNone(descriptor(blocks,JOINT_DOMAIN))

    def test_actual_crc_descriptor_to_research_model(self):
        blocks=[imu(i) for i in range(10)]
        wire=sum((records(b) for b in blocks),[])
        origin=descriptor(blocks,MOTION_DOMAIN)
        tr,cal,_=self.examples(offset=origin)
        model=fit(tr,cal,MOTION_DOMAIN,"wrist")
        self.assertEqual(capture_replay(wire,MOTION_DOMAIN,"wrist")["no_model"],1)
        result=capture_replay(wire,MOTION_DOMAIN,"wrist",model=model)
        self.assertEqual((result["inferred"],result["accepted"],result["workouts_persisted"]),(1,1,0))
        self.assertEqual(capture_replay(wire,JOINT_DOMAIN,"wrist")["descriptor_missing"],1)
        with self.assertRaises(ValueError):
            capture_replay(wire,JOINT_DOMAIN,"wrist",model=model)
        broken=wire[:15]+wire[18:]
        self.assertEqual(capture_replay(broken,MOTION_DOMAIN,"wrist",model=model)["inferred"],0)
