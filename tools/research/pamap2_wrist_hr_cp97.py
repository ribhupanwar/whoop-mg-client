#!/usr/bin/env python3
"""CP97-100 research-only PAMAP2 wrist/HR ablation.
Source: UCI Reiss (2012), doi:10.24432/C5NW2H, CC BY 4.0; author-attributed
third-party CSV mirror rnicrosoft/PAMAP2 commit 410a188ac7fb87a1f5e1b7bd1c552faa195f6723.
Accept only one matching CSV in each of nine explicitly numbered ZIPs.
No raw participant readings, trained weights, or model deployment exported.
"""
import argparse
import hashlib
import json
import pathlib
import zipfile
from collections import Counter
import numpy as np
import pandas as pd
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import confusion_matrix, f1_score, balanced_accuracy_score

PINS = {101: '73bfb7f0659fd3bca9ff0072a415268738e5677c56a226256438277909212edd', 102: '1d65bf5c113ddafbad7d039dbd9e674929d468b6ccc175ca5e4ea65d9853f8f8', 103: '25a85b1556e57cda75f60f4a64fc9a58c4589386b46d0a9829d942b9ecf0a72e', 104: '48714355c1b3c5b345e60ecc543fb09fcc3a6d25b0967740b1548fc2caff85f1', 105: 'a861c8d804b1c6261a6c6ebf74cf16786036860cc2fde78b765f9d333049c5ad', 106: 'faf9049e6fabfc66015ea7ebce5d654b6d5e43ed9d9e1efb57ea9190357cf0a3', 107: '69cb53d9670b30c49fc9e58fe7ce376fa3ece0fd2027102c7baf59befd17e2e7', 108: '6586c608a8863cdcda5b24c5998d15af6a56d3451fbcac9c6d71fdd911ed08ff', 109: 'f3bd61479faed0becd353f156f85e7ef17031b97ff5b189e2260269292bcce7f'}
LABELS = [0,4,5,6] # other (all non-target including transition), walk, run, cycle
ACC = [f"IMU_hand_acceleration_16g_{i}" for i in (1,2,3)]
GYRO = [f"IMU_hand_gyroscope_{i}" for i in (1,2,3)]
COLS = ["timestamps", "activityID", "heart_rate"]+ACC+GYRO
# Full schema fixed in original UCI documentation and mirror conversion script.
FULL = ["timestamps","activityID","heart_rate"] + [
    f"IMU_{site}_{f}" for site in ("hand","chest","ankle")
    for f in (["temperature"] + [f"acceleration_16g_{i}" for i in (1,2,3)] +
              [f"acceleration_6g_{i}" for i in (1,2,3)] +
              [f"gyroscope_{i}" for i in (1,2,3)] +
              [f"magnetometer_{i}" for i in (1,2,3)] +
              [f"orientation_{i}" for i in (1,2,3,4)])]
VALID_IDS = {0,1,2,3,4,5,6,7,9,10,11,12,13,16,17,18,19,20,24}


def sha256(p):
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda:f.read(8*1024*1024),b""): h.update(chunk)
    return h.hexdigest()


def vector_features(arr):
    norm=np.linalg.norm(arr,axis=1)
    return list(arr.mean(axis=0))+list(arr.std(axis=0))+[
        float(norm.mean()),float(norm.std()),*np.percentile(norm,[10,50,90]),
        float(np.sqrt(np.mean(np.sum((arr-arr.mean(axis=0))**2,axis=1))))]


def collect(p,subject):
    stats=Counter(); records=[]; actual_labels=Counter()
    expected=f"subject{subject}.csv"
    with zipfile.ZipFile(p) as z:
        assert z.namelist()==[expected], "Unexpected archive members"
        with z.open(expected) as f:
            header=f.readline().decode().strip().split(",")
            assert header==FULL, "Unexpected header"
        with z.open(expected) as f:
            carry=None
            origin=None
            last=None
            for df in pd.read_csv(f,usecols=COLS,chunksize=100_000):
                stats["raw_rows"]+=len(df)
                t=df.timestamps.to_numpy(dtype=float)
                lab=df.activityID.to_numpy(dtype=float)
                assert np.isfinite(t).all() and np.isfinite(lab).all() and np.all(lab==lab.astype(int))
                assert set(lab.astype(int))<=VALID_IDS
                assert np.all(np.diff(t)>0) and (last is None or t[0]>last), "Nonmonotonic file"
                actual_labels.update(lab.astype(int).tolist())
                last=t[-1]
                if origin is None: origin=t[0]
                # Timestamp bins based on a fixed 30 s grid, not on label boundaries.
                df["bin"]=np.floor((t-origin+1e-7)/30).astype(np.int64)
                if carry is not None: df=pd.concat([carry,df],ignore_index=True)
                final=int(df.bin.iloc[-1])
                carry=df[df.bin==final].copy()
                for k,w in df[df.bin!=final].groupby("bin",sort=False):
                    stats["candidate_windows"]+=1
                    # Require near-complete acquisition and no large timestamp jumps.
                    wt=w.timestamps.to_numpy()
                    if len(w)<2970 or len(w)>3001 or np.max(np.diff(wt))>.031:
                        stats["reject_time_coverage"]+=1; continue
                    if abs(wt[0]-(origin+30*k))>.05 or abs(wt[-1]-(origin+30*(k+1)))>.05:
                        stats["reject_time_coverage"]+=1; continue
                    labels=w.activityID.to_numpy(dtype=int)
                    # Pure target labels or pure original non-target label. No cross-activity blends.
                    labels_count=Counter(labels.tolist()); label,n=labels_count.most_common(1)[0]
                    if n<.95*len(w):
                        stats["reject_label_purity"]+=1; continue
                    a=w[ACC].to_numpy(dtype=float); g=w[GYRO].to_numpy(dtype=float)
                    finite_a=np.isfinite(a).all(axis=1); finite_g=np.isfinite(g).all(axis=1)
                    both=finite_a & finite_g
                    if both.sum()<.95*len(w):
                        stats["reject_motion_coverage"]+=1; continue
                    hrs=w.heart_rate.to_numpy(dtype=float)
                    valid=np.isfinite(hrs)&(hrs>0)&(hrs<=250)
                    # HR sampled irregularly (~9 Hz); require observations in each third.
                    thirds=[valid & (wt>=origin+30*k+10*j) & (wt<origin+30*k+10*(j+1)) for j in range(3)]
                    if valid.sum()<90 or any(m.sum()<20 for m in thirds):
                        stats["reject_hr_coverage"]+=1; continue
                    hr=hrs[valid]
                    af=vector_features(a[both]); gf=vector_features(g[both])
                    hf=[float(hr.mean()),float(hr.std()),*np.percentile(hr,[10,50,90]),
                        float(np.median(hrs[thirds[2]])-np.median(hrs[thirds[0]]))]
                    rel_time=[float(30*k+30)] # negative control, never added to motion model
                    records.append((subject,label if label in LABELS[1:] else 0,af,gf,hf,rel_time,label))
                    stats["accepted_windows"]+=1
            # Always exclude each file's last partial/complete bin by predefined rule.
            if carry is not None: stats["excluded_final_bin"]+=1
    return records,dict(stats),dict(sorted(actual_labels.items()))


def evaluate(rows):
    subjects=np.array([r[0] for r in rows]); y=np.array([r[1] for r in rows])
    a=np.array([r[2] for r in rows]);g=np.array([r[3] for r in rows])
    h=np.array([r[4] for r in rows]);t=np.array([r[5] for r in rows])
    arms={"accel_only":a,"motion_accel_gyro":np.column_stack((a,g)),
          "hr_only":h,"motion_plus_hr":np.column_stack((a,g,h)),"time_only_control":t}
    results={}
    predictions={}
    original_ids=np.array([r[6] for r in rows])
    for name,x in arms.items():
        assert np.isfinite(x).all()
        pred=np.full(len(y),-1); fold=[]
        for s in sorted(set(subjects)):
            train=subjects!=s; test=~train
            assert set(subjects[train]).isdisjoint(set(subjects[test]))
            assert set(y[train])==set(LABELS)
            model=make_pipeline(StandardScaler(),LogisticRegression(C=1.0,class_weight="balanced",
                                       max_iter=1000,random_state=0))
            model.fit(x[train],y[train])
            pred[test]=model.predict(x[test])
            fold.append({"subject":int(s),"windows":int(test.sum()),"correct":int((pred[test]==y[test]).sum())})
        cm=confusion_matrix(y,pred,labels=LABELS)
        predictions[name]=pred.copy()
        results[name]={"correct":int((pred==y).sum()),"n":len(y),
            "macro_f1":float(f1_score(y,pred,labels=LABELS,average="macro",zero_division=0)),
            "balanced_accuracy":float(balanced_accuracy_score(y,pred)),
            "confusion_rows_true_cols_pred":cm.tolist(),
            "background_as_target":int(cm[0,1:].sum()),"folds":fold,
            "background_by_original_label":[{"activity_id":int(k),"n":int((original_ids==k).sum()),
                 "as_walk":int(np.sum((original_ids==k)&(pred==4))),
                 "as_run":int(np.sum((original_ids==k)&(pred==5))),
                 "as_cycle":int(np.sum((original_ids==k)&(pred==6)))}
                 for k in sorted(set(original_ids)-set(LABELS[1:]))]}
    old=predictions["motion_accel_gyro"]==y; new=predictions["motion_plus_hr"]==y
    return results,{"wrong_to_correct":int(np.sum(~old&new)),
                    "correct_to_wrong":int(np.sum(old&~new)),
                    "both_correct":int(np.sum(old&new)),"both_wrong":int(np.sum(~old&~new))}


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("directory",type=pathlib.Path)
    a=p.parse_args();rows=[];files=[]
    for s in range(101,110):
        file=a.directory/f"subject{s}.csv.zip"
        digest=sha256(file)
        assert digest==PINS[s],f"Pinned observed file mismatch: {file.name}"
        data,stats,labels=collect(file,s)
        rows.extend(data)
        files.append({"subject_file":s,"bytes":file.stat().st_size,"sha256":digest,"stats":stats,
                      "original_label_rows":labels,
                      "matched_target_group_windows":dict(Counter(r[1] for r in data))})
        print(f"validated subject{s}, rows={stats.get('raw_rows')}, matched={len(data)}",flush=True)
    results,paired=evaluate(rows)
    print(json.dumps({"files":files,"total_archive_bytes":sum(f["bytes"] for f in files),
                      "raw_rows":sum(f["stats"]["raw_rows"] for f in files),
                      "matched_windows":len(rows),"label_order":LABELS,"matched_counts":dict(Counter(r[1] for r in rows)),
                      "results":results,"paired_motion_hr":paired},indent=2))


if __name__=="__main__":
    main()
