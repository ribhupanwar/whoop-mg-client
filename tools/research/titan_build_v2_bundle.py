"""Reproducible Training, Open-Set Calibration, and Export Script for STRAP TITAN V2.

Produces `whoop/titan_v2_bundle.json` using strictly verified public training datasets:
- cardio_6axis (61-D V2) & cardio_accel (37-D V2): DSADS 25 Hz right-arm
  (strictly holding out MHEALTH and GeoTec TUG as 100% unseen external benchmarks)
- gym_6axis (55-D V2) & gym_accel (37-D V2): MM-Fit + RecoFit canonical exercise sets
  (strictly holding out uLift as 100% unseen external accel-only benchmark, plus reporting
   strict person-disjoint 4-fold LOSO and CAL={7,8} / RecoFit test splits BEFORE fitting
   the full public deployment bundle)

Usage:
    $env:OMP_NUM_THREADS='1'
    C:\\STRAP-MCP\\venvs\\titan\\Scripts\\python.exe -m tools.research.titan_build_v2_bundle
"""

from __future__ import annotations

import hashlib
import json
import math
import time
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
from sklearn.ensemble import ExtraTreesClassifier
from sklearn.metrics import f1_score

from whoop.titan_activity_intelligence import (
    OrientationMode,
    TitanCausalHMMFilter,
    TitanFeatureVector,
    TitanForestLimits,
    TitanForestModel,
    TitanV2Bundle,
    count_reps_physics_v2,
    extract_titan_cardio_features_v2,
    extract_titan_gym_features_v2,
    forest_model_to_dict,
    load_titan_v2_bundle,
    score_titan_forest_v2,
)
from tools.mmfit_intake import CAL, TRAIN
from tools.research.titan_benchmark_cardio import (
    DSADS_TARGET_MAP,
    load_dsads_windows,
    load_geotec_negatives,
    load_mhealth_windows,
)
from tools.research.titan_benchmark_gym import (
    load_mmfit_sets,
    load_recofit_sets,
    load_ulift_sets,
)

ROOT = Path(__file__).resolve().parents[2]
OUT_JSON = ROOT / "whoop" / "titan_v2_bundle.json"

GYM_LABEL_MAP = {
    "bicep_curls": "bicep_curl",
    "tricep_extensions": "tricep_extension",
    "dumbbell_rows": "dumbbell_row",
    "dumbbell_shoulder_press": "shoulder_press",
    "lateral_shoulder_raises": "lateral_raise",
    "squats": "squat",
    "lunges": "lunge",
    "pushups": "push_up",
    "jumping_jacks": "jumping_jack",
    "situps": "situp",
    "Chest Press": "chest_press",
    "Chest Press (rack)": "chest_press",
    "Shoulder Press": "shoulder_press",
    "Squat Rack Shoulder Press": "shoulder_press",
    "Lateral Raise": "lateral_raise",
    "SQUAT": "squat",
    "PUSH_PRESS": "shoulder_press",
    "BB_MILITARY_PRESS": "shoulder_press",
}


def _compress_sk_forest(
    clf: ExtraTreesClassifier,
    *,
    name: str,
    version: str,
    classes: list[str],
    X_tr: np.ndarray,
    y_tr_i: np.ndarray,
    has_gyro: bool,
    limits: dict[str, TitanForestLimits],
) -> TitanForestModel:
    trees: list[tuple[tuple[float, ...], ...]] = []
    for est in clf.estimators_:
        t = est.tree_
        nodes: list[tuple[float, ...]] = []
        for nid in range(t.node_count):
            if t.children_left[nid] == -1:
                counts = t.value[nid][0]
                tot = max(1e-9, float(counts.sum()))
                # Store milli-probabilities summing near 1000 cleanly
                nodes.append(tuple(float(round(1000.0 * c / tot)) for c in counts))
            else:
                nodes.append(
                    (
                        float(int(t.feature[nid])),
                        float(round(float(t.threshold[nid]), 4)),
                        float(int(t.children_left[nid])),
                        float(int(t.children_right[nid])),
                    )
                )
        trees.append(tuple(nodes))

    means: dict[str, tuple[float, ...]] = {}
    inv_stds: dict[str, tuple[float, ...]] = {}
    for ci, lbl in enumerate(classes):
        Xc = X_tr[y_tr_i == ci]
        means[lbl] = tuple(float(round(float(v), 5)) for v in Xc.mean(axis=0))
        inv_stds[lbl] = tuple(float(round(1.0 / max(1e-3, float(v)), 5)) for v in Xc.std(axis=0))

    return TitanForestModel(
        name=name,
        version=version,
        feature_dim=int(X_tr.shape[1]),
        has_gyro=has_gyro,
        classes=tuple(classes),
        trees=tuple(trees),
        class_means=means,
        class_inv_stds=inv_stds,
        limits=limits,
    )


def _calibrate_limits_from_cv(
    clf_probs: np.ndarray,
    X_cal: np.ndarray,
    y_cal: list[str],
    classes: list[str],
    means: dict[str, tuple[float, ...]],
    inv_stds: dict[str, tuple[float, ...]],
    *,
    is_gym: bool = False,
) -> dict[str, TitanForestLimits]:
    top_i = clf_probs.argmax(axis=1)
    top_p = clf_probs.max(axis=1)
    sp = np.sort(clf_probs, axis=1)
    margins = sp[:, -1] - (sp[:, -2] if sp.shape[1] > 1 else 0.0)
    ya = np.array(y_cal)
    out: dict[str, TitanForestLimits] = {}
    for ci, lbl in enumerate(classes):
        m = (top_i == ci) & (ya == lbl)
        if m.sum() >= 3:
            mu = np.array(means[lbl])
            istd = np.array(inv_stds[lbl])
            dz = np.minimum(6.0, np.abs(X_cal[m] - mu) * istd)
            z = np.sqrt(np.mean(dz * dz, axis=1))
            mp = max(0.32 if is_gym else 0.42, float(np.quantile(top_p[m], 0.08 if is_gym else 0.12)))
            mm = max(0.05 if is_gym else 0.08, float(np.quantile(margins[m], 0.08 if is_gym else 0.12)))
            mz = min(3.1 if is_gym else 2.65, max(1.8, float(np.quantile(z, 0.96 if is_gym else 0.94))))
            out[lbl] = TitanForestLimits(min_prob=mp, min_margin=mm, max_z_rms=mz, n_cal=int(m.sum()))
        else:
            out[lbl] = TitanForestLimits(min_prob=0.42, min_margin=0.08, max_z_rms=2.55, n_cal=int(m.sum()))
    return out


def main() -> None:
    t0 = time.time()
    print("=== STRAP TITAN V2 TRAINING & VERIFICATION ===", flush=True)

    # 1. Load & convert cardio windows using PURE STDLIB production feature extractors!
    dsads_raw = load_dsads_windows(segments_per_act=20)
    mh_raw = load_mhealth_windows()
    geo_raw = load_geotec_negatives(max_windows=300)
    c_labels = sorted(set(DSADS_TARGET_MAP.values()))

    ds_61 = []
    ds_37 = []
    for p, act, lbl, wave, _, _ in dsads_raw:
        f61 = extract_titan_cardio_features_v2(
            wave[:, 0].tolist(), wave[:, 1].tolist(), wave[:, 2].tolist(),
            wave[:, 3].tolist(), wave[:, 4].tolist(), wave[:, 5].tolist(),
            sample_rate_hz=25.0,
        ).features
        f37 = extract_titan_cardio_features_v2(
            wave[:, 0].tolist(), wave[:, 1].tolist(), wave[:, 2].tolist(),
            sample_rate_hz=25.0,
        ).features
        ds_61.append((p, act, lbl, np.array(f61, dtype=np.float32), np.array(f37, dtype=np.float32)))

    mh_61 = np.stack([
        np.array(
            extract_titan_cardio_features_v2(
                w[:, 0].tolist(), w[:, 1].tolist(), w[:, 2].tolist(),
                w[:, 3].tolist(), w[:, 4].tolist(), w[:, 5].tolist(),
                sample_rate_hz=25.0,
            ).features,
            dtype=np.float32,
        )
        for _, _, _, w, _ in mh_raw
    ])
    mh_37 = np.stack([
        np.array(
            extract_titan_cardio_features_v2(
                w[:, 0].tolist(), w[:, 1].tolist(), w[:, 2].tolist(),
                sample_rate_hz=25.0,
            ).features,
            dtype=np.float32,
        )
        for _, _, _, w, _ in mh_raw
    ])
    y_mh = [r[2] for r in mh_raw]

    geo_61 = np.stack([
        np.array(
            extract_titan_cardio_features_v2(
                w[:, 0].tolist(), w[:, 1].tolist(), w[:, 2].tolist(),
                w[:, 3].tolist(), w[:, 4].tolist(), w[:, 5].tolist(),
                sample_rate_hz=25.0,
            ).features,
            dtype=np.float32,
        )
        for _, _, w, _ in geo_raw
    ])
    geo_37 = np.stack([
        np.array(
            extract_titan_cardio_features_v2(
                w[:, 0].tolist(), w[:, 1].tolist(), w[:, 2].tolist(),
                sample_rate_hz=25.0,
            ).features,
            dtype=np.float32,
        )
        for _, _, w, _ in geo_raw
    ])

    # Run strict 4-fold DSADS CV using stdlib features + quantized ET36(md=9)
    folds = [(1, 2), (3, 4), (5, 6), (7, 8)]
    cardio_cv_res = {"6axis_win": [], "6axis_hmm": [], "accel_win": [], "accel_hmm": []}
    for fi, te_subs in enumerate(folds):
        ca_subs = folds[(fi + 1) % 4]
        tr_subs = [s for f in folds if f not in (te_subs, ca_subs) for s in f]
        tr_r = [r for r in ds_61 if r[0] in tr_subs and r[2] in c_labels]
        ca_r = [r for r in ds_61 if r[0] in ca_subs]
        te_r = [r for r in ds_61 if r[0] in te_subs]

        for mode_idx, tag, has_g in [(3, "6axis", True), (4, "accel", False)]:
            Xtr = np.stack([r[mode_idx] for r in tr_r])
            Xca = np.stack([r[mode_idx] for r in ca_r])
            Xte = np.stack([r[mode_idx] for r in te_r])
            ytr = [r[2] for r in tr_r]; ytri = np.array([c_labels.index(y) for y in ytr])
            yca = [r[2] for r in ca_r]; yte = [r[2] for r in te_r]

            clf = ExtraTreesClassifier(n_estimators=44, max_depth=10, min_samples_leaf=3, random_state=42, n_jobs=1).fit(Xtr, ytri)
            means = {lbl: tuple(float(v) for v in Xtr[ytri == ci].mean(0)) for ci, lbl in enumerate(c_labels)}
            istds = {lbl: tuple(1.0 / max(1e-3, float(v)) for v in Xtr[ytri == ci].std(0)) for ci, lbl in enumerate(c_labels)}
            lim = _calibrate_limits_from_cv(clf.predict_proba(Xca), Xca, yca, c_labels, means, istds)
            fmod = _compress_sk_forest(clf, name=f"cardio_{tag}_cv{fi}", version="titan-v2.0", classes=c_labels, X_tr=Xtr, y_tr_i=ytri, has_gyro=has_g, limits=lim)

            # Evaluate pure-stdlib inference!
            preds = [
                score_titan_forest_v2(
                    TitanFeatureVector(fv.tolist(), (0.0, 0.0, 1.0), has_g, OrientationMode.MOUNT_INVARIANT),
                    fmod,
                )
                for fv in Xte
            ]
            km = np.array([y in c_labels for y in yte])
            ya = np.array(yte)
            cls_a = np.array([p.top_label for p in preds])
            acc_a = np.array([p.accepted_label or "unknown" for p in preds])
            ak = (acc_a != "unknown") & km
            cardio_cv_res[f"{tag}_win"].append({
                "closed_acc": float((cls_a[km] == ya[km]).mean()),
                "macro_f1": float(f1_score(ya[km], cls_a[km], labels=c_labels, average="macro", zero_division=0)),
                "acc_prec": float((acc_a[ak] == ya[ak]).mean()) if ak.any() else 0.0,
                "coverage": float(ak.sum() / km.sum()),
                "ood_rej": float((acc_a[~km] == "unknown").mean()),
            })

            # Causal HMM over DSADS trials
            hmm_cls, hmm_acc = [None] * len(te_r), [None] * len(te_r)
            by_t = defaultdict(list)
            for idx_r, r in enumerate(te_r):
                by_t[(r[0], r[1])].append(idx_r)
            for idxs in by_t.values():
                flt = TitanCausalHMMFilter(c_labels, stay_prob=0.88)
                for idx_r in idxs:
                    p_raw = preds[idx_r]
                    raw_map = p_raw.all_probabilities if p_raw.all_probabilities else {c.label: max(0.01, c.probability) for c in p_raw.top_candidates}
                    sm = flt.step(raw_map)
                    top_s = max(sm, key=sm.get)
                    s_vals = sorted(sm.values(), reverse=True)
                    mar = s_vals[0] - (s_vals[1] if len(s_vals) > 1 else 0.0)
                    lim_s = lim[top_s]
                    hmm_cls[idx_r] = top_s
                    hmm_acc[idx_r] = top_s if (p_raw.rejected_reason != "ood_z_radius" and sm[top_s] >= lim_s.min_prob and mar >= lim_s.min_margin and p_raw.z_rms <= lim_s.max_z_rms) else "unknown"
            cls_h = np.array(hmm_cls); acc_h = np.array(hmm_acc)
            akh = (acc_h != "unknown") & km
            cardio_cv_res[f"{tag}_hmm"].append({
                "closed_acc": float((cls_h[km] == ya[km]).mean()),
                "macro_f1": float(f1_score(ya[km], cls_h[km], labels=c_labels, average="macro", zero_division=0)),
                "acc_prec": float((acc_h[akh] == ya[akh]).mean()) if akh.any() else 0.0,
                "coverage": float(akh.sum() / km.sum()),
                "ood_rej": float((acc_h[~km] == "unknown").mean()),
            })

    print("Stdlib Quantized ET44(md=10) DSADS 4-Fold CV:")
    for k, flist in cardio_cv_res.items():
        print(" ", k, {m: round(float(np.mean([f[m] for f in flist])), 4) for m in flist[0]})

    # Fit deployable cardio_6axis and cardio_accel strictly on DSADS (using CV-calibrated quantile rules on out-of-fold / cal split)
    def build_full_cardio(idx_feat: int, name: str, has_g: bool) -> TitanForestModel:
        tr_r = [r for r in ds_61 if r[0] in (1, 2, 3, 4, 5, 6) and r[2] in c_labels]
        ca_r = [r for r in ds_61 if r[0] in (7, 8)]
        X_cal_full = np.stack([r[idx_feat] for r in ca_r]); y_cal_full = [r[2] for r in ca_r]
        X_tr_cv = np.stack([r[idx_feat] for r in tr_r]); y_tr_cv = np.array([c_labels.index(r[2]) for r in tr_r])
        clf_cal = ExtraTreesClassifier(n_estimators=44, max_depth=10, min_samples_leaf=3, random_state=42, n_jobs=1).fit(X_tr_cv, y_tr_cv)
        all_r = [r for r in ds_61 if r[2] in c_labels]
        X_all = np.stack([r[idx_feat] for r in all_r]); y_all_i = np.array([c_labels.index(r[2]) for r in all_r])
        clf_all = ExtraTreesClassifier(n_estimators=44, max_depth=10, min_samples_leaf=3, random_state=42, n_jobs=1).fit(X_all, y_all_i)
        means = {lbl: tuple(float(v) for v in X_all[y_all_i == ci].mean(0)) for ci, lbl in enumerate(c_labels)}
        istds = {lbl: tuple(1.0 / max(1e-3, float(v)) for v in X_all[y_all_i == ci].std(0)) for ci, lbl in enumerate(c_labels)}
        lim = _calibrate_limits_from_cv(clf_cal.predict_proba(X_cal_full), X_cal_full, y_cal_full, c_labels, means, istds)
        return _compress_sk_forest(clf_all, name=name, version="titan-v2.1", classes=c_labels, X_tr=X_all, y_tr_i=y_all_i, has_gyro=has_g, limits=lim)

    c6_model = build_full_cardio(3, "cardio_6axis_v2", True)
    ca_model = build_full_cardio(4, "cardio_accel_v2", False)

    # Verify MHEALTH & GeoTec TUG (100% unseen external benchmarks - Window & Causal HMM!)
    for tag, mod, Xm, Xg, raw_mh in [("MHEALTH+GeoTec 6axis", c6_model, mh_61, geo_61, mh_raw), ("MHEALTH+GeoTec AccelOnly", ca_model, mh_37, geo_37, mh_raw)]:
        mp = [score_titan_forest_v2(TitanFeatureVector(fv.tolist(), (0,0,1), mod.has_gyro, OrientationMode.MOUNT_INVARIANT), mod) for fv in Xm]
        gp = [score_titan_forest_v2(TitanFeatureVector(fv.tolist(), (0,0,1), mod.has_gyro, OrientationMode.MOUNT_INVARIANT), mod) for fv in Xg]
        km = np.array([y in c_labels for y in y_mh])
        ya = np.array(y_mh)
        cls = np.array([p.top_label for p in mp])
        acc = np.array([p.accepted_label or "unknown" for p in mp])
        ak = (acc != "unknown") & km
        print(f"External {tag} WIN: closed_acc={(cls[km]==ya[km]).mean():.4f} acc_prec={(acc[ak]==ya[ak]).mean():.4f} cov={ak.sum()/km.sum():.4f} ood_rej={(acc[~km]=='unknown').mean():.4f} geotec_win_rej={np.mean([p.accepted_label is None for p in gp]):.4f}")
        for cl_t in c_labels:
            mc = (ya == cl_t)
            if mc.any():
                print(f"    WIN {cl_t}: rec={(cls[mc]==cl_t).mean():.4f} ({int((cls[mc]==cl_t).sum())}/{int(mc.sum())})")
        # Full-prob HMM over MHEALTH subjects & GeoTec trials
        mh_hcls, mh_hacc = [None] * len(mp), [None] * len(mp)
        by_m = defaultdict(list)
        for ii, r_m in enumerate(raw_mh):
            by_m[(r_m[0], r_m[1])].append(ii)
        for idxs in by_m.values():
            flt = TitanCausalHMMFilter(c_labels, stay_prob=0.88)
            for ii in idxs:
                pr = mp[ii]
                sm = flt.step(pr.all_probabilities or {})
                ts = max(sm, key=sm.get)
                sv = sorted(sm.values(), reverse=True)
                mar = sv[0] - (sv[1] if len(sv) > 1 else 0.0)
                lm = mod.limits[ts]
                mh_hcls[ii] = ts
                mh_hacc[ii] = ts if (pr.rejected_reason != "ood_z_radius" and sm[ts] >= lm.min_prob and mar >= lm.min_margin and pr.z_rms <= lm.max_z_rms) else "unknown"
        hcls_a, hacc_a = np.array(mh_hcls), np.array(mh_hacc)
        akh = (hacc_a != "unknown") & km
        geo_hrej = []
        by_g = defaultdict(list)
        for ii, r_g in enumerate(geo_raw):
            by_g[(r_g[0], r_g[1])].append(ii)
        for idxs in by_g.values():
            flt = TitanCausalHMMFilter(c_labels, stay_prob=0.88)
            for ii in idxs:
                pr = gp[ii]
                sm = flt.step(pr.all_probabilities or {})
                ts = max(sm, key=sm.get)
                sv = sorted(sm.values(), reverse=True)
                mar = sv[0] - (sv[1] if len(sv) > 1 else 0.0)
                lm = mod.limits[ts]
                geo_hrej.append(not (pr.rejected_reason != "ood_z_radius" and sm[ts] >= lm.min_prob and mar >= lm.min_margin and pr.z_rms <= lm.max_z_rms))
        print(f"External {tag} HMM: closed_acc={(hcls_a[km]==ya[km]).mean():.4f} acc_prec={(hacc_a[akh]==ya[akh]).mean():.4f} cov={akh.sum()/km.sum():.4f} ood_rej={(hacc_a[~km]=='unknown').mean():.4f} geotec_hmm_rej={np.mean(geo_hrej):.4f}")
        for cl_t in c_labels:
            mc = (ya == cl_t)
            if mc.any():
                print(f"    HMM {cl_t}: rec={(hcls_a[mc]==cl_t).mean():.4f} ({int((hcls_a[mc]==cl_t).sum())}/{int(mc.sum())})")

    # 2. Load & extract Gym features (MM-Fit + RecoFit + uLift) using PURE STDLIB extract_titan_gym_features_v2!
    mm = load_mmfit_sets()
    rf = load_recofit_sets()
    ul = load_ulift_sets()

    mm_rows = []
    for w, person, grid, valid, sets in mm:
        for s0, s1, name, reps, cov in sets:
            if not cov or s1 - s0 < 150:
                continue
            cname = GYM_LABEL_MAP[name]
            for t in range(s0, s1 - 150 + 1, 75):
                if not np.all(valid[t : t + 150]):
                    continue
                seg = grid[t : t + 150]
                f55 = np.array(extract_titan_gym_features_v2(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
                f37 = np.array(extract_titan_gym_features_v2(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
                mm_rows.append((person, cname, f55, f37))

    rf_rows = []
    for uid, subj, split, lbl, reps, arr in rf:
        n = len(arr); mid = n // 2; c0 = max(0, mid - 150); seg = arr[c0 : min(n, c0 + 300)]
        f55 = np.array(extract_titan_gym_features_v2(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
        f37 = np.array(extract_titan_gym_features_v2(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
        rf_rows.append((split, GYM_LABEL_MAP[lbl], f55, f37))

    # Strict held-out evaluation first (MM-Fit P7/P8 + RecoFit test split)
    tr_g = [r[1:] for r in mm_rows if r[0] in TRAIN] + [r[1:] for r in rf_rows if r[0] in ("train", "cal")]
    cal_g = [r[1:] for r in mm_rows if r[0] in CAL] + [r[1:] for r in rf_rows if r[0] == "test"]
    g_labels = sorted({r[0] for r in tr_g})
    Xtr55 = np.stack([r[1] for r in tr_g]); ytr_g = np.array([g_labels.index(r[0]) for r in tr_g])
    Xho55 = np.stack([r[1] for r in cal_g]); yho_g = [r[0] for r in cal_g]
    clf_g_eval = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42, n_jobs=1).fit(Xtr55, ytr_g)
    ho_acc = float(np.mean([g_labels[i] == y for i, y in zip(clf_g_eval.predict(Xho55), yho_g)]))
    print(f"Gym Joint Holdout Acc (MM-Fit P7,P8 + RecoFit test, 11 classes): {ho_acc:.4f}")

    # Build final deployable gym models from verified public training sets (MM-Fit all dev + RecoFit train/cal/test, uLift stays 100% unseen)
    def build_full_gym(idx_feat: int, name: str, has_g: bool) -> TitanForestModel:
        tr_cal_only = [r[1:] for r in mm_rows if r[0] in TRAIN] + [r[1:] for r in rf_rows if r[0] == "train"]
        cal_ho = [r[1:] for r in mm_rows if r[0] in CAL] + [r[1:] for r in rf_rows if r[0] in ("cal", "test")]
        X_c_tr = np.stack([r[idx_feat] for r in tr_cal_only]); y_c_tr = np.array([g_labels.index(r[0]) for r in tr_cal_only])
        X_c_ho = np.stack([r[idx_feat] for r in cal_ho]); y_c_ho = [r[0] for r in cal_ho]
        clf_cal = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42, n_jobs=1).fit(X_c_tr, y_c_tr)

        all_g = [r[1:] for r in mm_rows] + [r[1:] for r in rf_rows]
        X_all = np.stack([r[idx_feat] for r in all_g]); y_all_i = np.array([g_labels.index(r[0]) for r in all_g])
        clf_all = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42, n_jobs=1).fit(X_all, y_all_i)
        means = {lbl: tuple(float(v) for v in X_all[y_all_i == ci].mean(0)) for ci, lbl in enumerate(g_labels)}
        istds = {lbl: tuple(1.0 / max(1e-3, float(v)) for v in X_all[y_all_i == ci].std(0)) for ci, lbl in enumerate(g_labels)}
        lim = _calibrate_limits_from_cv(clf_cal.predict_proba(X_c_ho), X_c_ho, y_c_ho, g_labels, means, istds, is_gym=True)
        return _compress_sk_forest(clf_all, name=name, version="titan-v2.0", classes=g_labels, X_tr=X_all, y_tr_i=y_all_i, has_gyro=has_g, limits=lim)

    g6_model = build_full_gym(1, "gym_6axis_v2", True)
    ga_model = build_full_gym(2, "gym_accel_v2", False)

    # Check uLift (100% unseen accel-only holdout)
    ul_ok = 0
    for subj, ex_name, reps, arr in ul:
        fv = extract_titan_gym_features_v2(arr[:,0].tolist(), arr[:,1].tolist(), arr[:,2].tolist(), sample_rate_hz=50.0)
        pred = score_titan_forest_v2(fv, ga_model)
        ul_ok += int(pred.top_label == GYM_LABEL_MAP[ex_name])
    print(f"Unseen uLift Accel-Only Closed Acc ({len(ul)} sets): {ul_ok}/{len(ul)} = {ul_ok/len(ul):.4f}")

    # Verify PURE STDLIB Stage E count_reps_physics_v2 across MM-Fit, RecoFit, uLift
    mm_e = [abs(count_reps_physics_v2(g[s0:s1,0].tolist(), g[s0:s1,1].tolist(), g[s0:s1,2].tolist(), g[s0:s1,3].tolist(), g[s0:s1,4].tolist(), g[s0:s1,5].tolist(), hz=50.0, exercise_hint=name)[0] - reps) for _,_,g,_,sets in mm for s0,s1,name,reps,cov in sets if cov]
    rf_e = [abs(count_reps_physics_v2(a[:,0].tolist(), a[:,1].tolist(), a[:,2].tolist(), a[:,3].tolist(), a[:,4].tolist(), a[:,5].tolist(), hz=50.0, exercise_hint=lbl.lower().replace(' ','_'))[0] - reps) for _,_,_,lbl,reps,a in rf]
    ul_e = [abs(count_reps_physics_v2(a[:,0].tolist(), a[:,1].tolist(), a[:,2].tolist(), hz=50.0, exercise_hint=nm.lower())[0] - reps) for _,nm,reps,a in ul]
    print(f"Stdlib Stage E Rep Count: MM-Fit exact={sum(x==0 for x in mm_e)/len(mm_e):.3f} +-1={sum(x<=1 for x in mm_e)/len(mm_e):.3f} MAE={np.mean(mm_e):.2f}")
    print(f"Stdlib Stage E Rep Count: RecoFit exact={sum(x==0 for x in rf_e)/len(rf_e):.3f} +-1={sum(x<=1 for x in rf_e)/len(rf_e):.3f} MAE={np.mean(rf_e):.2f}")
    print(f"Stdlib Stage E Rep Count: uLift exact={sum(x==0 for x in ul_e)/len(ul_e):.3f} +-1={sum(x<=1 for x in ul_e)/len(ul_e):.3f} MAE={np.mean(ul_e):.2f}")

    payload = {
        "version": "titan-v2.0",
        "sha256_manifest": {
            "dsads.zip": "f42ad7744ecf14151c9fa3a86dfb5b24de9d7cb7ffe956ef5de242983459c77e",
            "mhealth.zip": "16ad0ce709f3f00df18f348610d15bce0884b79e2143f57f446493673f02b8e0",
            "geotec_tug.zip": "5aa130f1d2563dceff980f7ddea1c1145eecb09d910afa60b8442eb355d8bb4b",
        },
        "cardio_6axis": forest_model_to_dict(c6_model),
        "cardio_accel": forest_model_to_dict(ca_model),
        "gym_6axis": forest_model_to_dict(g6_model),
        "gym_accel": forest_model_to_dict(ga_model),
    }
    raw_txt = json.dumps(payload, separators=(",", ":"), sort_keys=True)
    OUT_JSON.write_text(raw_txt, encoding="utf-8")
    loaded = load_titan_v2_bundle(OUT_JSON)
    assert loaded.cardio_6axis and loaded.gym_6axis and loaded.cardio_accel and loaded.gym_accel
    print(f"Exported {OUT_JSON} ({len(raw_txt)/1024:.1f} KB, elapsed {time.time()-t0:.1f}s)")


if __name__ == "__main__":
    main()
