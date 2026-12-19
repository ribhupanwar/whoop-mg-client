"""Independent DSADS->MHEALTH transfer of a rotation/scale-invariant walking veto."""
import json, sys, hashlib
from pathlib import Path
from zipfile import ZipFile
import numpy as np
from sklearn.preprocessing import StandardScaler
from sklearn.linear_model import LogisticRegression

DS='f42ad7744ecf14151c9fa3a86dfb5b24de9d7cb7ffe956ef5de242983459c77e'
MH='16ad0ce709f3f00df18f348610d15bce0884b79e2143f57f446493673f02b8e0'
from tools.research.walking_stairs_shadow import shape

def data(path,fmt):
    with open(path,'rb') as f:assert hashlib.file_digest(f,'sha256').hexdigest()==(DS if fmt=='ds' else MH)
    rows=[]
    with ZipFile(path) as z:
      if fmt=='ds':
        for who in range(1,9):
          for a in (5,6,9,10,11,13):
            for s in range(1,61,2):
                x=np.concatenate([np.loadtxt(z.open(f'data/a{a:02d}/p{who}/s{i:02d}.txt'),delimiter=',',usecols=(9,10,11,12,13,14)) for i in (s,s+1)])
                rows.append((who,a in (9,10,11),a,shape(x)))
      else:
        for who in range(1,11):
            x=np.loadtxt(z.open(f'MHEALTHDATASET/mHealth_subject{who}.log'),usecols=(14,15,16,17,18,19,23));y=x[:,-1]
            idx=np.r_[0,np.flatnonzero(y[1:]!=y[:-1])+1,len(y)]
            for a,b in zip(idx[:-1],idx[1:]):
                if y[a] not in (4,5):continue
                for s in range(a,b-499,500):
                    rows.append((who,y[a]==4,int(y[a]),shape(x[s:s+500,:6].reshape(250,2,6).mean(1))))
    return tuple(np.array(x) for x in zip(*rows))
def run(ds,mh):
    g,y,a,x=data(ds,'ds'); q,v,b,w=data(mh,'mh');tr=g<=6;cl=g>6
    # A fresh externally scored domain. Only DSADS train/calibration may fit gate.
    scale=StandardScaler().fit(x[tr]);z=scale.transform(x)
    model=LogisticRegression(C=1,class_weight='balanced',max_iter=300).fit(z[tr],y[tr])
    proof=model.predict_proba(z)[:,1];p=model.predict_proba(scale.transform(w))[:,1]
    yes=cl&y;no=cl&~y;choices=[(0,int(yes.sum()),0.)]
    for t in (.05,.1,.15,.2,.25,.3,.35,.4,.45,.5,.55,.6,.65,.7,.75,.8,.85,.90,.95):
        kept=int((yes&(proof>=t)).sum());rejected=int((no&(proof<t)).sum())
        if kept>=.90*yes.sum():choices.append((rejected,kept,t))
    r,k,t=max(choices,key=lambda v:(v[0],v[1],-v[2]))
    return {'calibration_dsads_walk_kept':[k,int(yes.sum())],'calibration_dsads_nonwalk_rejected':[r,int(no.sum())],'threshold_frozen_before_mhealth':t,
            'mhealth_walk_kept':[int((v&(p>=t)).sum()),int(v.sum())],
            'mhealth_stairs_rejected':[int((~v&(p<t)).sum()),int((~v).sum())],
            'mhealth_person_results':[{ 'walk_kept':int(((q==u)&v&(p>=t)).sum()),'stairs_rejected':int(((q==u)&~v&(p<t)).sum())} for u in range(1,11)]}
def freeze(ds):
    people,y,_,x=data(ds,'ds')
    train=people<=6
    scale=StandardScaler().fit(x[train])
    classifier=LogisticRegression(C=1,class_weight='balanced',max_iter=300).fit(scale.transform(x[train]),y[train])
    return {'schema':'strap-research-walking-veto-v1','source_archive_sha256':DS,
            'fit_subjects':[1,2,3,4,5,6],'calibration_subjects':[7,8],
            'validated_for_production':False,'training_modality':'right-arm inertial',
            'model_scope':'walking versus stairs/stepper; never an autonomous activity classifier',
            'cutoff':0.15,'center':scale.mean_.tolist(),'scale':scale.scale_.tolist(),
            'weights':classifier.coef_[0].tolist(),'bias':float(classifier.intercept_[0])}

if __name__=='__main__':
    if len(sys.argv)==3 and sys.argv[1]=='--freeze':
        result=freeze(Path(sys.argv[2]))
    elif len(sys.argv)==3:
        result=run(Path(sys.argv[1]),Path(sys.argv[2]))
    else:
        raise SystemExit('usage: DSADS.zip MHEALTH.zip | --freeze DSADS.zip')
    print(json.dumps(result,indent=2))
