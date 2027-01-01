"""V344 research adapter: retain RF probabilities and evaluate bounded repair.
No model retraining, production export, or test-cohort policy selection.
"""
import numpy as np
from tools import research_activity_recofit_window_v336 as base
from tools.research_activity_temporal_repair_v343 import repair

def infer_repaired(sessions, model, targets, min_support=.25, max_competitor=.45):
    targets=set(targets)
    for session in sessions:
        for run in session["runs"]:
            p=model.predict_proba(base.matrix(run,"combined")) if len(run["x"]) else np.empty((0,len(model.classes_)))
            classes=list(map(str,model.classes_))
            order=np.argsort(-p,axis=1)
            original=[classes[i] for i in order[:,0]]
            safe=[x if x in targets else "@other" for x in original]
            fixed=repair(safe,[dict(zip(classes,row)) for row in p],list(run["starts"]),base.STRIDE,min_support,max_competitor)
            labels=[b if a!=b else c for a,b,c in zip(safe,fixed,original)]
            idx=np.array([classes.index(x) for x in labels],dtype=int)
            confidence=p[np.arange(len(p)),idx]
            # Repaired windows retain their true class probability; do not
            # fabricate a positive margin. Seed growth must use explicit support.
            run["originalRank"]=np.asarray(original)
            run["rank"]=np.asarray(labels)
            run["confidence"]=confidence
            run["margin"]=np.array([float(row[j]-max(np.delete(row,j))) for row,j in zip(p,idx)])
            run["temporalRepaired"]=np.asarray([a!=b for a,b in zip(original,labels)],dtype=bool)

def repair_census(sessions):
    return {"windows":sum(len(r["rank"]) for s in sessions for r in s["runs"]),
            "repaired":sum(int(r["temporalRepaired"].sum()) for s in sessions for r in s["runs"]),
            "productionEligible":False}
