"""Extended research-only integrity audit of 9 verified DynamicWHAR feature files.

Run in a folder containing the source-named 10 labels and 9 features.
Sub7 features are not admitted by this release. No model fitting or sensor/label
semantics are inferred. Exact duplicate detection does not establish identity.
"""
import argparse
import hashlib
import json
from collections import defaultdict
from pathlib import Path
import numpy as np

from realdisp_dynamicwhar_census_cp61 import COUNTS, LABEL_HASHES, verify

FEATURE_HASHES = {
    0: "e8acd0e3a531a9784272d26734578e62c864a6dab1a3f81c048ba22df23d545e",
    1: "cd378c12f884a4df4fdf72abf37d0df3b2fdfdfc2837b4c4a242afba310cf2cc",
    2: "d27267db3686e6b0fe6c72b8e1edc2a0cd767873f9b0168802fb2d8215572cda",
    3: "bc97154998e5dd924d79ed3d7cfbf4f60dddc34db70fec1d45daf6f2edf924aa",
    4: "471e7d8e2398fd49ad4f8196e6d3cd412bc07f36a4f5f07e7f785b3f44ade71e",
    5: "d826afef4d2f082aad9b1e662d7c9c6c4fe0debe237cc7fdb887e89db5f48934",
    6: "363eb386d8faeb344b02c75dd6f0c214a7aef7a2dfc5eb98e33b4bcf6eb91b37",
    8: "1c8d4b1cd20c5cdbfe78e4b70f5f94923736318bbedd0d764958953a4ad6e7fc",
    9: "cad1293e193e709e23e438dcd3f04e3c5ad5e9fd6aabaaa8cad697f541d5acdf",
}
BLOCK = 32


def add_hashes(x, subject, full, half):
    # Exact float64 byte equality only; near duplicates or transformed data are not tested.
    for row in x:
        full[hashlib.sha256(row.tobytes()).digest()].add(subject)
        half[hashlib.sha256(row[:50].tobytes()).digest()].add(subject)
        half[hashlib.sha256(row[50:].tobytes()).digest()].add(subject)


def audit(root):
    labels = {}
    for i, n in enumerate(COUNTS):
        p = root / f"sub{i}_labels.npy"
        verify(p, 128 + n*8, LABEL_HASHES[i])
        y = np.load(p, allow_pickle=False)
        if y.dtype != np.dtype("int64") or y.shape != (n,) or set(np.unique(y)) != set(range(33)):
            raise ValueError(f"Unexpected label payload: {p.name}")
        labels[i] = y
    rows=[]; minima=[]; maxima=[]
    full=defaultdict(set); half=defaultdict(set)
    for i, digest in FEATURE_HASHES.items():
        p=root / f"sub{i}_features.npy"
        n=COUNTS[i]
        verify(p, 128+n*100*117*8, digest)
        x=np.load(p,mmap_mode="r",allow_pickle=False)
        if x.dtype != np.dtype("float64") or x.shape != (n,100,117):
            raise ValueError(f"Unexpected feature payload: {p.name}")
        mn=np.full(117,np.inf); mx=np.full(117,-np.inf)
        overlap=same_label=0
        y=labels[i]
        for a in range(0,n,BLOCK):
            chunk=x[a:a+BLOCK]
            if not np.isfinite(chunk).all():
                raise ValueError(f"Nonfinite data: {p.name}")
            mn=np.minimum(mn,chunk.min(axis=(0,1)))
            mx=np.maximum(mx,chunk.max(axis=(0,1)))
            end=min(a+BLOCK,n-1)
            if end>a:
                same=(x[a:end,50:,:]==x[a+1:end+1,:50,:]).all(axis=(1,2))
                overlap+=int(same.sum())
                same_label+=int(np.sum(same & (y[a:end]==y[a+1:end+1])))
        add_hashes(x,i,full,half)
        minima.append(mn);maxima.append(mx)
        rows.append({"file":p.name,"sha256":digest,"bytes":p.stat().st_size,
                     "shape":list(x.shape),"finite":True,"adjacent_pairs":n-1,
                     "exact_half_overlap":overlap,"same_label_half_overlap":same_label,
                     "global_range":[float(mn.min()),float(mx.max())],
                     "channels_reach_minus_one":int(np.isclose(mn,-1).sum()),
                     "channels_reach_plus_one":int(np.isclose(mx,1).sum()),
                     "numeric_label_runs":int(np.sum(np.diff(y)!=0)+1),
                     "numeric_label_decreases":int(np.sum(np.diff(y)<0))})
    lower=np.isclose(np.array(minima),-1).sum(axis=0)
    upper=np.isclose(np.array(maxima),1).sum(axis=0)
    return {"label_file_count":len(labels),"feature_file_count":len(rows),
            "unadmitted_feature_indices":[i for i in range(len(COUNTS)) if i not in FEATURE_HASHES],
            "all_label_windows":sum(COUNTS),
            "matched_windows":sum(r["shape"][0] for r in rows),
            "feature_bytes":sum(r["bytes"] for r in rows),
            "adjacent_pairs":sum(r["adjacent_pairs"] for r in rows),
            "exact_half_overlap":sum(r["exact_half_overlap"] for r in rows),
            "same_label_half_overlap":sum(r["same_label_half_overlap"] for r in rows),
            "unique_full_window_hashes":len(full),
            "cross_file_exact_full_hash_groups":sum(len(v)>1 for v in full.values()),
            "unique_half_window_hashes":len(half),
            "cross_file_exact_half_hash_groups":sum(len(v)>1 for v in half.values()),
            "endpoint_minus_one_file_support_hist":np.bincount(lower,minlength=len(rows)+1).tolist(),
            "endpoint_plus_one_file_support_hist":np.bincount(upper,minlength=len(rows)+1).tolist(),
            "files":rows,
            "scope":"Pinned source bytes for 9 feature/10 label files; source identity manifest, class-to-name map, channel order, normalization fitting scope and raw-unit calibration unverified. Exact hash non-overlap is not proof of truly distinct people. No model fitting, classifier accuracy, native timing, or proprietary WHOOP inference claims."}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory",type=Path)
    print(json.dumps(audit(p.parse_args().directory),indent=2))
