import unittest
try:
    import io
    import numpy as np
    from tools.research_activity_recgym import read_archive,read_rows,features,prepare,fit,predict,spans,segment_metrics,calibrate,window_metrics,LABELS
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None


@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class RecGymTests(unittest.TestCase):
    def test_wrist_and_identity_split(self):
        h="Subject,Session,Position,Workout,A_x,A_y,A_z,G_x,G_y,G_z,C_1\n"
        a=("1,1,wrist,Squat,1,2,3,4,5,6,99\n"
           "1,1,pocket,Null,0,0,0,0,0,0,98\n"
           "7,1,wrist,StairsClimber,1,2,3,4,5,6,97\n"
           "10,5,wrist,Null,1,2,3,4,5,6,96\n")
        r,q=read_rows(io.StringIO(h+a),False)
        self.assertEqual([s["split"] for s in r],["train","cal","test"])
        self.assertEqual([s["x"].shape for s in r],[(1,6)]*3)
        self.assertEqual(q["wristRows"],3)
        self.assertEqual(q["sourceRows"],4)
        self.assertEqual(int(r[1]["labels"][0]),LABELS.index("StairClimber"))
        with self.assertRaisesRegex(ValueError,"census"):read_rows(io.StringIO(h+a))
        with self.assertRaisesRegex(ValueError,"unknown workout"):read_rows(io.StringIO(h+a.replace("Squat","invented")),False)

    def test_official_archive_contract_and_model_fit(self):
        import tempfile,zipfile,hashlib
        from pathlib import Path
        h="Object,Session,Position,Workout,A_x,A_y,A_z,G_x,G_y,G_z,C_1\n"
        lines=[h]
        for person in range(1,11):
            for day in range(1,6):
                for pos in ("wrist","calf","pocket"):
                    for label in LABELS:
                        lines.append(f"{person},{day},{pos},{label},.1,.2,.3,.4,.5,.6,.9\n")
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"source.zip"
            with zipfile.ZipFile(p,"w",compression=zipfile.ZIP_DEFLATED) as z:
                z.writestr("RecGym.csv","".join(lines))
            streams,audit=read_archive(p)
            self.assertEqual(len(streams),50)
            self.assertEqual(audit["archiveSha256"],hashlib.sha256(p.read_bytes()).hexdigest())
            self.assertEqual(audit["wristRows"],50*len(LABELS))
            self.assertEqual(audit["identityColumn"],"Object")
        # Small synthetic fit verifies all classes, dimensionality and inference.
        rows=[]
        for person in range(1,7):
            rows.append({"person":person,"day":1,"split":"train",
                "features":{"motion":np.repeat(np.arange(12)[:,None],20,axis=1)},
                "truth":np.arange(12),"pure":np.ones(12,bool)})
        model,audit=fit(rows,"motion")
        self.assertEqual(audit["trainingWindows"],72)
        self.assertEqual(len(predict(rows,"motion",model)[0]["rank"]),12)
        with self.assertRaisesRegex(ValueError,"training-only"):
            fit([{**rows[0],"split":"test"}],"motion")

    def test_features_no_absolute_units_and_rotation_shape(self):
        a=np.random.default_rng(1).normal(size=(2,80,6))
        angle=.5;c,s=np.cos(angle),np.sin(angle)
        rot=np.array([[c,-s,0],[s,c,0],[0,0,1.]])
        b=a.copy();b[:,:,:3]=a[:,:,:3]@rot;b[:,:,3:]=a[:,:,3:]@rot
        x=features(a);z=features(b)
        self.assertEqual(x["motion"].shape,(2,20))
        self.assertEqual(x["hybrid"].shape,(2,44))
        np.testing.assert_allclose(x["motion"],z["motion"],atol=1e-5)

    def test_session_windows_and_mixed_cells(self):
        y=np.zeros(200,dtype=np.uint8);y[94:150]=9
        r=prepare({"person":1,"day":1,"split":"train","x":np.ones((200,6)),"labels":y})
        self.assertEqual(len(r["truth"]),7)
        self.assertFalse(bool(r["pure"][3]))
        self.assertEqual(r["truth"][3],9)

    def test_gates_do_not_accept_errors_or_test_data(self):
        rows=[{"person":p,"split":"cal","truth":np.array([0,9]*30),
               "rank":np.array([9,9]*30),"confidence":np.array([.6,.95]*30),
               "margin":np.ones(60)*.5,"pure":np.ones(60,bool)} for p in (7,8)]
        gate=calibrate(rows);q=window_metrics(rows,gate)
        self.assertEqual(q["falseWorkoutOnNull"],0)
        self.assertEqual(q["correctWorkout"],60)
        with self.assertRaisesRegex(ValueError,"calibration"):calibrate([{**rows[0],"split":"test"},rows[1]])

    def test_segments_match_one_to_one_and_no_gap_bridge(self):
        self.assertEqual(spans([9,9,9,-1,9,9,9],3),[(0,3,9),(4,7,9)])
        r={"truth":np.array([0,0,0,9,9,9,9,9,9]),
           "rank":np.array([1,1,1,9,9,9,9,9,9]),
           "confidence":np.ones(9),"margin":np.ones(9)}
        q=segment_metrics([r],None)
        self.assertEqual(q["correctSpans"],1)
        self.assertEqual(q["wrongOrUnmatched"],1)
        self.assertEqual(q["falseOnNull"],1)

if __name__=="__main__":unittest.main()
