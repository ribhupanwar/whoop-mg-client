"""Independent-source RecGym wrist-only activity recognition benchmark.

Bian, S. & Lukowicz, P. (2025), RecGym, UCI ML Repository,
DOI 10.24432/C5PW4K, CC BY 4.0. Normalized 20 Hz data, not native MG.
Train on RecGym only, never transfer physical sensor units or count reps.
Sample-order timing is a proxy: the published schema has no timestamps.
"""
import argparse
from array import array
from collections import Counter, defaultdict
import csv
import hashlib
import io
import json
from pathlib import Path
import zipfile

import numpy as np
from sklearn.ensemble import RandomForestClassifier

FS=20
WIDTH=80
STRIDE=20
LABELS=("Null","Adductor","ArmCurl","BenchPress","LegCurl","LegPress",
        "Riding","RopeSkipping","Running","Squat","StairClimber","Walking")
COLS=("A_x","A_y","A_z","G_x","G_y","G_z")
LABEL_CODE={s.casefold():i for i,s in enumerate(LABELS)}
LABEL_CODE["stairsclimber"]=LABEL_CODE["stairclimber"]
ROLE={p:("train" if p<=6 else "cal" if p<=8 else "test") for p in range(1,11)}
POLICIES=tuple((p,m) for p in (.50,.65,.80,.90,.95) for m in (.05,.15,.25))
MAX_CSV=700_000_000
EXPECTED_ROWS=4_432_070  # published metadata; report discrepancy, do not invent equality


def read_rows(stream,check_census=True):
    reader=csv.DictReader(stream)
    fields=reader.fieldnames or []
    # UCI metadata calls the identity Object; the author-associated CSV
    # schema may call it Subject. Demand an actual 1..10 identity census.
    idcol="Subject" if "Subject" in fields else "Object"
    if len(fields)!=len(set(fields)) or not set((idcol,"Session","Position","Workout",*COLS))<=set(fields):
        raise ValueError("unexpected RecGym CSV schema: "+str(fields))
    groups={};counts=Counter();people=defaultdict(set);positions=Counter();source_positions=Counter()
    total=0
    for r in reader:
        total+=1
        if None in r or any(v is None for v in r.values()):
            raise ValueError("malformed CSV row")
        who,day=int(r[idcol]),int(r["Session"])
        if who not in ROLE or day not in range(1,6):
            raise ValueError("invalid source participant or session")
        source_pos=r["Position"].strip().casefold()
        # Author's downloaded CSV uses "leg" for the calf-position sensor.
        # Preserve the original label census; neither leg nor calf is wrist data.
        source_positions[source_pos]+=1
        pos="calf" if source_pos=="leg" else source_pos
        if pos not in {"wrist","pocket","calf"}:
            raise ValueError("unknown sensor position: "+pos)
        positions[pos]+=1;people[who].add(day)
        if pos!="wrist":continue
        label=LABEL_CODE.get(r["Workout"].strip().casefold())
        if label is None:raise ValueError("unknown workout label: "+r["Workout"])
        key=(who,day)
        if key not in groups:groups[key]=(array("f"),array("B"))
        groups[key][0].extend(float(r[c]) for c in COLS)
        groups[key][1].append(label)
        counts[label]+=1
    if check_census:
        if set(people)!=set(ROLE) or any(v!=set(range(1,6)) for v in people.values()):
            raise ValueError("source identity/session census mismatch")
        if set(groups)!={(p,d) for p in ROLE for d in range(1,6)}:
            raise ValueError("wrist session census mismatch")
        if set(positions)!={"wrist","pocket","calf"} or set(counts)!=set(range(len(LABELS))):
            raise ValueError("source position/label census mismatch")
    output=[]
    for (p,d),(raw,y) in sorted(groups.items()):
        x=np.asarray(raw,dtype=np.float32).reshape(-1,6)
        y=np.asarray(y,dtype=np.uint8)
        if len(x)!=len(y) or not np.isfinite(x).all():
            raise ValueError("nonfinite or inconsistent measured samples")
        output.append({"person":p,"day":d,"split":ROLE[p],"x":x,"labels":y})
    if not output:raise ValueError("no wrist streams")
    return output,{"sourceRows":total,"metadataRows":EXPECTED_ROWS,
                   "metadataRowCountMatches":total==EXPECTED_ROWS,
                   "positions":dict(positions),"sourcePositionLabels":dict(source_positions),
                   "wristRows":sum(counts.values()),
                   "wristSessions":len(output),"wristPeople":len({s["person"] for s in output}),
                   "wristLabelSamples":{LABELS[k]:v for k,v in counts.items()},
                   "columns":fields,"identityColumn":idcol}


def sha_file(path):
    h=hashlib.sha256()
    with path.open("rb") as f:
        for b in iter(lambda:f.read(1024*1024),b""):h.update(b)
    return h.hexdigest()


def read_csv(path):
    if not 0<path.stat().st_size<=MAX_CSV:
        raise ValueError("unexpected CSV size")
    with path.open("r",encoding="utf-8-sig",newline="") as f:
        streams,audit=read_rows(f)
    audit.update(sourceFormat="csv",sourceSha256=sha_file(path),
                 sourceBytes=path.stat().st_size,csvBytes=path.stat().st_size)
    return streams,audit


def read_archive(path):
    digest=sha_file(path)
    with zipfile.ZipFile(path) as z:
        infos=[i for i in z.infolist() if i.filename.rsplit("/",1)[-1]=="RecGym.csv"]
        if len(infos)!=1 or not 0<infos[0].file_size<=MAX_CSV:
            raise ValueError("unexpected dataset ZIP member or size")
        info=infos[0]
        with z.open(info,"r") as binary,io.TextIOWrapper(binary,encoding="utf-8-sig",newline="") as f:
            streams,audit=read_rows(f)
        audit.update(sourceFormat="zip",sourceSha256=digest,sourceBytes=path.stat().st_size,
                     archiveSha256=digest,archiveBytes=path.stat().st_size,
                     csvBytes=info.file_size,csvCRC32=f"{info.CRC:08x}")
    return streams,audit


def features(block):
    """No IDs, activity labels, capacitance, other positions or session metadata."""
    x=np.asarray(block,dtype=float)
    if x.ndim!=3 or x.shape[1:]!=(WIDTH,6) or not np.isfinite(x).all():
        raise ValueError("invalid measured window")
    dz=np.diff(x,axis=1)
    raw=np.column_stack((x.mean(axis=1),x.std(axis=1),np.ptp(x,axis=1),
                         np.sqrt(np.mean(dz*dz,axis=1))))
    motion=[]
    for triad in (x[:,:,:3],x[:,:,3:]):
        z=triad-triad.mean(axis=1,keepdims=True)
        speed=np.linalg.norm(np.diff(triad,axis=1),axis=2)
        mag=np.linalg.norm(z,axis=2)
        covariance=np.einsum("bti,btj->bij",z,z)/WIDTH
        eigen=np.maximum(0.,np.linalg.eigvalsh(covariance))
        energy=np.sum(z*z,axis=(1,2))
        corr=np.stack([np.sum(z[:,:-lag]*z[:,lag:],axis=(1,2))/np.maximum(energy,1e-12)
                       for lag in range(8,41)],axis=1)
        peak=np.argmax(corr,axis=1)
        motion.append(np.column_stack((mag.mean(axis=1),mag.std(axis=1),
                      np.quantile(mag,.9,axis=1),speed.mean(axis=1),speed.std(axis=1),
                      eigen,np.max(corr,axis=1),(peak+8)/FS)))
    m=np.concatenate(motion,axis=1)
    return {"motion":m.astype(np.float32),"hybrid":np.column_stack((raw,m)).astype(np.float32)}


def prepare(session):
    raw,y=session["x"],session["labels"]
    starts=np.arange(0,len(raw)-WIDTH+1,STRIDE)
    if not len(starts):raise ValueError("short wrist session")
    parts=defaultdict(list)
    for k in range(0,len(starts),256):
        s=starts[k:k+256]
        for mode,f in features(raw[s[:,None]+np.arange(WIDTH)]).items():parts[mode].append(f)
    center=starts+WIDTH//2
    cell=y[center[:,None]+np.arange(-STRIDE//2,STRIDE//2)]
    truth=y[center].astype(np.int16)
    pure=np.all(cell==truth[:,None],axis=1)
    return {"person":session["person"],"day":session["day"],"split":session["split"],
            "features":{k:np.concatenate(v) for k,v in parts.items()},"truth":truth,"pure":pure}


def fit(train,mode):
    if any(s["split"]!="train" for s in train):raise ValueError("training-only fit")
    buckets=defaultdict(list)
    for s in train:
        for label in range(len(LABELS)):
            v=s["features"][mode][s["pure"]&(s["truth"]==label)]
            if len(v):buckets[s["person"],label].append(v)
    x=[];y=[];w=[]
    rng=np.random.default_rng(415)
    for (person,label),blocks in sorted(buckets.items()):
        a=np.concatenate(blocks)
        if len(a)>600:a=a[np.sort(rng.choice(len(a),600,replace=False))]
        x.append(a);y.extend([label]*len(a));w.extend([1/len(a)]*len(a))
    if set(y)!=set(range(len(LABELS))):raise ValueError("missing training label")
    model=RandomForestClassifier(n_estimators=80,max_depth=17,min_samples_leaf=4,
                    max_features="sqrt",n_jobs=2,random_state=415)
    model.fit(np.concatenate(x),np.asarray(y),sample_weight=np.asarray(w))
    return model,{"trainingWindows":len(y),"people":len({s["person"] for s in train}),
                  "participantClassBuckets":len(buckets)}


def predict(sessions,mode,model):
    if list(model.classes_)!=list(range(len(LABELS))):raise ValueError("incomplete model classes")
    out=[]
    for s in sessions:
        p=model.predict_proba(s["features"][mode])
        order=np.argsort(-p,axis=1);j=np.arange(len(p))
        out.append({**s,"posterior":p,"rank":order[:,0],"confidence":p[j,order[:,0]],
                    "margin":p[j,order[:,0]]-p[j,order[:,1]]})
    return out


def decoded(row,policy):
    if policy is None:return row["rank"].copy()
    p,m=policy
    keep=(row["confidence"]>=p)&(row["margin"]>=m)
    return np.where(keep,row["rank"],-1)


def window_metrics(rows,policy):
    n=Counter()
    confusion=np.zeros((len(LABELS),len(LABELS)+1),dtype=np.int64)
    for r in rows:
        t=r["truth"];p=decoded(r,policy);keep=p>0
        n["windows"]+=len(t);n["pureWindows"]+=int(r["pure"].sum())
        n["allCorrect"]+=int((p==t).sum());n["classified"]+=int((p>=0).sum())
        n["workoutTruth"]+=int((t>0).sum());n["nullTruth"]+=int((t==0).sum())
        n["acceptedWorkout"]+=int(keep.sum());n["correctWorkout"]+=int((keep&(p==t)).sum())
        n["falseWorkoutOnNull"]+=int((keep&(t==0)).sum())
        np.add.at(confusion,(t,np.where(p<0,len(LABELS),p)),1)
    a=dict(n)
    a["workoutPrecision"]=n["correctWorkout"]/max(1,n["acceptedWorkout"])
    a["workoutRecall"]=n["correctWorkout"]/max(1,n["workoutTruth"])
    a["nullFalseRate"]=n["falseWorkoutOnNull"]/max(1,n["nullTruth"])
    a["allWindowAccuracy"]=n["allCorrect"]/max(1,n["windows"])
    a["confusionRows"]=confusion.tolist()
    return a


def calibrate(rows):
    if any(s["split"]!="cal" for s in rows):raise ValueError("calibration-only gates")
    if len({s["person"] for s in rows})!=2:raise ValueError("calibration person census")
    candidates=[]
    for policy in POLICIES:
        m=window_metrics(rows,policy)
        if m["acceptedWorkout"]>=20 and m["workoutPrecision"]>=.90 and m["nullFalseRate"]<=.02:
            candidates.append((m["correctWorkout"],m["workoutPrecision"],policy))
    # Explicit reject-all, never silently claim the unqualified argmax is accepted.
    return max(candidates)[2] if candidates else (1.01,1.01)


def spans(labels,minimum):
    y=np.asarray(labels)
    if not len(y):return []
    ix=np.r_[0,np.flatnonzero(y[1:]!=y[:-1])+1,len(y)]
    return [(int(a),int(b),int(y[a])) for a,b in zip(ix,ix[1:])
            if y[a]>0 and b-a>=minimum]


def segment_metrics(rows,policy):
    n=Counter({k:0 for k in ("truthSpans","predictedSpans","matchedSpans","correctSpans",
                            "wrongOrUnmatched","falseOnNull","shortTruthSpans")})
    start_error=end_error=0
    for r in rows:
        t=spans(r["truth"],3);p=spans(decoded(r,policy),3)
        n["truthSpans"]+=len(t);n["predictedSpans"]+=len(p)
        n["shortTruthSpans"]+=len(spans(r["truth"],1))-len(t)
        pair=[]
        for i,(a,b,l) in enumerate(p):
            for j,(c,d,k) in enumerate(t):
                ov=max(0,min(b,d)-max(a,c))
                if ov and ov/(b-a+d-c-ov)>=.5:pair.append((ov/(b-a+d-c-ov),i,j))
        usedp=set();usedt=set()
        for _,i,j in sorted(pair,key=lambda x:(-x[0],x[1],x[2])):
            if i in usedp or j in usedt:continue
            usedp.add(i);usedt.add(j);n["matchedSpans"]+=1
            if p[i][2]==t[j][2]:
                n["correctSpans"]+=1
                start_error+=abs(p[i][0]-t[j][0]);end_error+=abs(p[i][1]-t[j][1])
        n["falseOnNull"]+=sum(int(np.mean(r["truth"][a:b]==0)>=.5) for a,b,_ in p)
    n["wrongOrUnmatched"]=n["predictedSpans"]-n["correctSpans"]
    return {**dict(n),"jointNameF1":2*n["correctSpans"]/max(1,n["truthSpans"]+n["predictedSpans"]),
            "matchedOnlyStartMAEGridSeconds":start_error*(STRIDE/FS)/n["correctSpans"] if n["correctSpans"] else None,
            "matchedOnlyEndMAEGridSeconds":end_error*(STRIDE/FS)/n["correctSpans"] if n["correctSpans"] else None}


def evaluate_streams(streams,source):
    from tools import research_activity_recgym_robust as robust
    from tools import research_activity_recgym_segments as segments
    from tools import research_activity_recgym_class_gates as class_gates
    from tools import research_activity_recgym_anchor_edges as anchor_edges
    train=[prepare(s) for s in streams if s["split"]=="train"]
    cal=[prepare(s) for s in streams if s["split"]=="cal"]
    reports={};models={};gates={};robust_gates={};cal_rows={};segment_gates={};class_policies={};anchor_policies={}
    for mode in ("motion","hybrid"):
        model,audit=fit(train,mode);models[mode]=model
        rows=predict(cal,mode,model);gates[mode]=calibrate(rows)
        cal_rows[mode]=rows;robust_gates[mode]=robust.calibrate(rows)
        segment_gates[mode]=segments.calibrate(rows,robust_gates[mode])
        class_policies[mode]=class_gates.calibrate(rows,robust_gates[mode],segment_gates[mode])
        anchor_policies[mode]=anchor_edges.calibrate(rows,robust_gates[mode],segment_gates[mode])
        reports[mode]={"training":audit,"gate":gates[mode],
                      "calibrationRaw":window_metrics(rows,None),
                      "calibrationGuarded":window_metrics(rows,gates[mode]),
                      "calibrationSpans":segment_metrics(rows,gates[mode])}
    # Select solely by calibration, then open the held-out participants.
    selected=max(reports,key=lambda k:(reports[k]["calibrationGuarded"]["correctWorkout"],
                 reports[k]["calibrationGuarded"]["workoutPrecision"],k))
    robust_selected=max(reports,key=lambda k:(robust.report(cal_rows[k],robust_gates[k])["pooled"]["correctWorkout"],
                        robust_gates[k]["qualified"],k))
    segment_selected=max(reports,key=lambda k:(segments.report(cal_rows[k],robust_gates[k],segment_gates[k])["spans"]["jointNameF1"],
                        segment_gates[k]["qualified"],k))
    class_selected=max(reports,key=lambda k:(class_gates.report(cal_rows[k],robust_gates[k],segment_gates[k],class_policies[k])["candidate"]["spans"]["jointNameF1"],class_policies[k]["qualified"],k))
    anchor_selected=max(reports,key=lambda k:(anchor_edges.report(cal_rows[k],robust_gates[k],segment_gates[k],anchor_policies[k])["candidate"]["spans"]["jointNameF1"],anchor_policies[k]["qualified"],k))
    test=[prepare(s) for s in streams if s["split"]=="test"]
    for mode,model in models.items():
        rows=predict(test,mode,model)
        reports[mode].update(testRaw=window_metrics(rows,None),
                            testGuarded=window_metrics(rows,gates[mode]),
                            testSpans=segment_metrics(rows,gates[mode]),
                            participantRobust=robust.evaluate_model(cal_rows[mode],rows,robust_gates[mode]),
                            segmentConsolidation=segments.evaluate_model(cal_rows[mode],rows,robust_gates[mode],segment_gates[mode]),
                            classGateRecovery=class_gates.evaluate_model(cal_rows[mode],rows,robust_gates[mode],segment_gates[mode],class_policies[mode]),
                            anchorEdgeRecovery=anchor_edges.evaluate_model(cal_rows[mode],rows,robust_gates[mode],segment_gates[mode],anchor_policies[mode]))
    return {"scope":"RecGym normalized 20Hz wrist-only; source-independent, trained within RecGym",
            "sourceCitation":"Bian & Lukowicz (2025), UCI, 10.24432/C5PW4K, CC BY 4.0",
            "productionEligible":False,"timing":"sample order proxy; offline 4s window; no rep truth",
            "source":source,"trainPeople":6,"calibrationPeople":2,"testPeople":2,
            "labels":LABELS,"confusionColumns":[*LABELS,"@rejected"],
            "selectedFromCalibration":selected,"participantRobustSelectedFromCalibration":robust_selected,
            "participantRobustTiming":"trailing 1/3/5 posterior windows, offline centered 4s features",
            "segmentSelectedFromCalibration":segment_selected,
            "classGateSelectedFromCalibration":class_selected,
            "anchorEdgeSelectedFromCalibration":anchor_selected,
            "anchorEdgeScope":"reused development; fixed sustained anchors; no accepted-label replacement or cross-session extension",
            "classGateScope":"reused development 9/10; calibration-only class gates; never overwrite accepted windows",
            "segmentConsolidationScope":"reused development 9/10; offline right-anchor gap fill; sample-order timing proxy",
            "results":reports}


def evaluate(path):
    streams,source=read_csv(path) if path.suffix.lower()==".csv" else read_archive(path)
    return evaluate_streams(streams,source)


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("archive",type=Path)
    a=p.parse_args()
    print(json.dumps(evaluate(a.archive),indent=2,allow_nan=False))
