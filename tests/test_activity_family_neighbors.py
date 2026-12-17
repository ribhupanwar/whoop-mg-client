import unittest
from whoop.accuracy.activity_family import MHEALTH_DOMAIN, R21_DOMAIN
from whoop.accuracy.activity_family_calibration import calibrate
from whoop.accuracy.activity_family_neighbors import fit_neighbors, select_k


def vector(x):
    return (float(x),)*16


class NeighborTests(unittest.TestCase):
    def test_multimodal_and_domain(self):
        rows = [(vector(-10),'a'),(vector(10),'a'),(vector(0),'b'),(vector(1),'b')]
        model = fit_neighbors(rows,MHEALTH_DOMAIN)
        self.assertEqual(model.rank(vector(10),MHEALTH_DOMAIN)[0],('a',0))
        self.assertIsNone(model.rank(vector(10),R21_DOMAIN))
        self.assertIsNone(model.rank(vector(float('nan')),MHEALTH_DOMAIN))
        self.assertEqual(fit_neighbors(rows,MHEALTH_DOMAIN,2).rank(vector(10),MHEALTH_DOMAIN)[0][0],'b')

    def test_calibration_and_unknown(self):
        model = fit_neighbors([(vector(0),'a'),(vector(2),'b')],MHEALTH_DOMAIN)
        policy = calibrate(model,[(vector(0),'a')]*3+[(vector(2),'b')]*3,MHEALTH_DOMAIN)
        self.assertEqual(policy.decide(vector(0),MHEALTH_DOMAIN),'a')
        self.assertIsNone(policy.decide(vector(1),MHEALTH_DOMAIN))
        self.assertIsNone(policy.decide(vector(100),MHEALTH_DOMAIN))

    def test_training_subject_selection(self):
        rows = [(s,vector(x),y) for s in (2,3,4) for x,y in ((-10,'a'),(10,'a'),(0,'b'),(1,'b'))]
        chosen,scores = select_k(rows,MHEALTH_DOMAIN,(0,1,2))
        self.assertEqual(chosen,1)
        self.assertGreater(scores[1],scores[0])
        with self.assertRaises(ValueError):
            select_k(rows[:4],MHEALTH_DOMAIN)
