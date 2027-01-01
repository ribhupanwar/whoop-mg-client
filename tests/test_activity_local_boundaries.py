import unittest
try:
    import numpy as np
    from tools.research_activity_local_boundaries import edge_matrix, edge_labels, choose_edge, paired_boundary, qualifies, training_edges, fit, refine
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None


@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class LocalBoundaryTests(unittest.TestCase):
    def test_edge_features_measured_and_oriented(self):
        raw=np.zeros((500,6));raw[225:,:3]=2.
        run={"starts":np.arange(0,301,50),"times":np.arange(500)/50.,"rows":raw,
             "x":np.ones((7,96))}
        t,x=edge_matrix(run)
        self.assertEqual(x.shape,(2,324))
        self.assertEqual(t[0],4.5)
        np.testing.assert_allclose(x[0,192:288],0.)
        np.testing.assert_allclose(x[0,288:291],0.)
        np.testing.assert_allclose(x[0,306:309],2.)
        run["times"][300:]+=1.
        with self.assertRaisesRegex(ValueError,"contiguous"):edge_matrix(run)

    def test_unknown_and_adjacent_edges(self):
        times=np.arange(45.)
        y=edge_labels(times,[17.,23.])
        self.assertEqual(y[0],-1)
        self.assertEqual(y[17],1)
        self.assertEqual(y[23],1)
        self.assertEqual(y[20],0)
        self.assertTrue(np.all(edge_labels(times,[])==-1))

    def test_edge_proposal_gain_and_limits(self):
        t=np.arange(0.,31.)
        p=np.ones(len(t))*.2;p[10]=.4;p[13]=.8;p[29]=1.
        self.assertEqual(choose_edge(t,p,10.,0.,30.,(.5,.1,.015)),13.)
        self.assertEqual(choose_edge(t,p,10.,0.,12.,(.5,.1,.015)),10.)
        self.assertEqual(choose_edge(t,p,10.2,0.,30.,(.5,.1,.015)),10.2)
        p[13]=.51
        self.assertEqual(choose_edge(t,p,10.,0.,30.,(.5,.1,.015)),10.)

    def test_pairing_only_same_truth(self):
        t={"label":"curl","start":10.,"end":30.}
        p={"truth":t,"label":"curl","start":7.,"end":34.,"scored":True}
        a=[{"person":1,"pred":[p]}]
        b=[{"person":1,"pred":[{**p,"start":9.,"end":31.}]}]
        q=paired_boundary(a,b)
        self.assertEqual(q["reference"],{"start":3.,"end":4.})
        self.assertEqual(q["candidate"],{"start":1.,"end":1.})
        self.assertEqual(q["commonMatched"],1)
        self.assertEqual(paired_boundary(a,[{"person":1,"pred":[]}])["commonMatched"],0)

    def test_fitted_models_and_measured_refinement(self):
        times=np.arange(3000)/50.
        starts=np.arange(0,2801,50)
        raw=np.zeros((len(times),6));raw[500:1500,:3]=2.
        run={"times":times,"starts":starts,"rows":raw,
             "x":np.repeat(np.arange(len(starts))[:,None],96,axis=1).astype(float)}
        ann=[{"label":"curl","start":10.5,"end":30.5,"reps":10}]
        train=[{"person":i,"split":"train","runs":[run],"annotations":ann} for i in range(3)]
        models,audit=fit(train,["curl"])
        self.assertEqual(audit["start"]["people"],3)
        self.assertEqual(audit["end"]["people"],3)
        self.assertTrue(all(list(m.classes_)==[0,1] for m in models.values()))
        # Force unambiguous measured edge scores; no truth is passed into the model.
        # First feature = average of the three preceding integer-index cells.
        # The corresponding edge time is that mean + 3.5 seconds.
        class Edge:
            def __init__(self,when):self.when=when
            def predict_proba(self,x):
                p=np.where(abs((x[:,0]+3.5)-self.when)<.01,.9,.2)
                return np.column_stack((1-p,p))
        s={"person":8,"split":"cal","runs":[run],"annotations":ann}
        p={"label":"curl","start":8.5,"end":34.5,"runStart":0.,"runEnd":60.,
           "raw":raw[425:1725]}
        r=refine([s],[{"person":8,"pred":[p]}],
                 {"start":Edge(10.5),"end":Edge(30.5)},["curl"],(.5,.1,.015))[0]["pred"][0]
        self.assertAlmostEqual(r["start"],10.5)
        self.assertAlmostEqual(r["end"],30.5)
        self.assertTrue(r["refined"])
        self.assertEqual(len(r["raw"]),1000)

    def test_veto_and_train_split(self):
        with self.assertRaisesRegex(ValueError,"split"):training_edges([{"split":"test"}],["curl"])
        n={"truthSets":10,"correctNames":5,"jointNameF1":.5,
           "wrongOrUnmatchedNames":2,"backgroundFalseNames":0,
           "otherExerciseFalseNames":0,"unscoredPredictions":0}
        c={"withinOne":0,"exact":0,"wrongRoute":0,"outsideOne":0,"unscored":0}
        a={"names":n,"qualifiedCounts":c}
        p={"referenceMatched":5,"commonMatched":5,"reference":{"start":4.,"end":4.},
           "candidate":{"start":2.,"end":3.}}
        b={**a,"pairedBoundary":p}
        self.assertTrue(qualifies(a,b))
        self.assertFalse(qualifies(a,{**b,"pairedBoundary":{**p,"commonMatched":4}}))
        self.assertFalse(qualifies(a,{**b,"qualifiedCounts":{**c,"outsideOne":1}}))

if __name__=="__main__":unittest.main()
