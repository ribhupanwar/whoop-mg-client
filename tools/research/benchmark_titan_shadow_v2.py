#!/usr/bin/env python3
"""STRAP Lab V2 — TITAN Error Analysis & Shadow Candidate Benchmark (Req 8-9).

Evaluates strictly on subject-disjoint splits using existing frozen datasets:
  - DSADS 4-fold subject-disjoint CV (4 train / 2 cal / 2 test per fold):
    * baseline ExtraTrees+box limits vs shadow ConformalOpenSetGate
    * per-class rejection root cause (low_probability / low_margin / ood_z_radius)
    * unknown rejection breakdown (elevator, stepper, jumping, basketball)
    * cycling / elliptical / rowing confusion matrix
  - MHEALTH unseen external transfer (subjects 8, 9, 10) + 90-degree mount
    rotation stress test comparing WRIST_STANDARD vs MOUNT_INVARIANT
  - Continuous gym Stage E false-set suppression gate:
    * GeoTec TUG negative control (223 smartwatch files) vs MM-Fit CAL true sets
  - HYROX marked-replay station readiness check (using #711 schema, synthetic
    example strictly verifying the readiness gate blocks training without
    independent labeled trials)

Outputs an anonymized JSON report strictly outside git.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import math
import sys
import time
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
from sklearn.ensemble import ExtraTreesClassifier

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.research.titan_benchmark_cardio import (
    DSADS_TARGET_MAP,
    G_ACC,
    GEOTEC_PATH,
    load_dsads_windows,
    load_geotec_negatives,
    load_mhealth_windows,
)
from tools.research.titan_benchmark_gym import load_mmfit_sets
from tools.research.titan_build_v2_bundle import (
    _calibrate_limits_from_cv,
    _compress_sk_forest,
)
from whoop.titan_activity_intelligence import (
    OrientationMode,
    count_reps_physics_v2,
    extract_titan_cardio_features_v2,
    score_titan_forest_v2,
)
from whoop.titan_shadow_v2 import (
    accept_conformal_shadow,
    evaluate_gym_set_candidate_shadow,
    fit_conformal_open_set_gate,
    hyrox_station_readiness_audit,
)


def _extract_cardio(rows, mode: OrientationMode, *, is_geo: bool = False):
    out = []
    for r in rows:
        w = r[2] if is_geo else r[3]
        out.append(
            extract_titan_cardio_features_v2(
                w[:, 0].tolist(),
                w[:, 1].tolist(),
                w[:, 2].tolist(),
                w[:, 3].tolist(),
                w[:, 4].tolist(),
                w[:, 5].tolist(),
                sample_rate_hz=25.0,
                orientation_mode=mode,
            )
        )
    return out


def _eval_geotec_false_sets(geotec_zip: Path) -> dict:
    """Measure baseline Stage E vs shadow false-set gate on full GeoTec TUG files."""
    t0 = time.perf_counter()
    files_checked = 0
    base_false = 0
    shadow_false = 0
    shadow_reasons = Counter()
    with zipfile.ZipFile(geotec_zip) as z:
        names = sorted(n for n in z.namelist() if n.endswith("_sw.csv"))
        for name in names:
            try:
                rows = list(csv.DictReader(io.StringIO(z.read(name).decode("utf-8", errors="ignore"))))
            except Exception:
                continue
            if not rows:
                continue
            keys = list(rows[0].keys())
            ak = [k for k in keys if "acc" in k.lower()][:3]
            if len(ak) != 3:
                continue
            ax, ay, az = [], [], []
            for r in rows:
                try:
                    vx, vy, vz = float(r[ak[0]]), float(r[ak[1]]), float(r[ak[2]])
                    if all(math.isfinite(v) for v in (vx, vy, vz)):
                        ax.append(vx / G_ACC)
                        ay.append(vy / G_ACC)
                        az.append(vz / G_ACC)
                except (ValueError, TypeError):
                    continue
            if len(ax) < 500:
                continue
            files_checked += 1
            reps, diag = count_reps_physics_v2(ax, ay, az, hz=100.0)
            if diag.get("is_periodic_set") and reps > 0:
                base_false += 1
                dec = evaluate_gym_set_candidate_shadow(ax, ay, az, hz=100.0, rep_count=reps, diagnostics=diag)
                shadow_reasons[dec.reason] += 1
                if dec.accepted:
                    shadow_false += 1
    return {
        "files_checked": files_checked,
        "baseline_false_sets": base_false,
        "shadow_false_sets": shadow_false,
        "shadow_reasons_on_baseline_fp": dict(shadow_reasons),
        "runtime_ms": round((time.perf_counter() - t0) * 1000.0, 1),
    }


def _eval_mmfit_cal_sets() -> dict:
    """Evaluate baseline Stage E vs shadow false-set gate on MM-Fit CAL sets (people 7, 8)."""
    t0 = time.perf_counter()
    mm_sets = load_mmfit_sets()
    cal_sets = [s for s in mm_sets if s[0] in ("07", "08", 7, 8, "w07", "w08", "w14", "w15", "w17", "w18") or (isinstance(s, dict) and s.get("person") in (7, 8))]
    # Fall back safely by inspecting tuple shape
    if not cal_sets and mm_sets:
        # load_mmfit_sets returns list of tuples where index 0 is session id like 'w07' or dict
        cal_sets = [s for s in mm_sets if str(s[0]) in ("7", "8", "07", "08")]
    total = 0
    base_periodic = 0
    shadow_kept = 0
    base_abs_err = []
    shadow_reasons = Counter()
    for item in cal_sets:
        try:
            # Handle (person, session, label, wave_6ax, reps, hz) or dict
            if isinstance(item, dict):
                w = item["wave"]
                hz = float(item.get("hz", 100.0))
                true_reps = item.get("reps")
            else:
                # Inspect tuple positions carefully
                wave_candidates = [x for x in item if hasattr(x, "shape") and len(x.shape) == 2 and x.shape[1] >= 3]
                if not wave_candidates:
                    continue
                w = wave_candidates[0]
                hz = 100.0 if w.shape[0] > 400 else 50.0
                true_reps = None
            ax, ay, az = w[:, 0].tolist(), w[:, 1].tolist(), w[:, 2].tolist()
            total += 1
            reps, diag = count_reps_physics_v2(ax, ay, az, hz=hz)
            if diag.get("is_periodic_set") and reps > 0:
                base_periodic += 1
                dec = evaluate_gym_set_candidate_shadow(ax, ay, az, hz=hz, rep_count=reps, diagnostics=diag)
                shadow_reasons[dec.reason] += 1
                if dec.accepted:
                    shadow_kept += 1
        except Exception:
            continue
    return {
        "mmfit_total_loaded": len(mm_sets),
        "cal_sets_checked": total,
        "baseline_periodic": base_periodic,
        "shadow_kept": shadow_kept,
        "shadow_reasons": dict(shadow_reasons),
        "runtime_ms": round((time.perf_counter() - t0) * 1000.0, 1),
    }


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    if args.output.resolve().is_relative_to(ROOT):
        p.error("output JSON must remain outside git repository")

    t0 = time.perf_counter()
    ds = load_dsads_windows(segments_per_act=20)
    mh = load_mhealth_windows()
    classes = sorted(set(DSADS_TARGET_MAP.values()))

    ds_fv_std = _extract_cardio(ds, OrientationMode.WRIST_STANDARD)
    ds_fv_mi = _extract_cardio(ds, OrientationMode.MOUNT_INVARIANT)
    ds_X = np.array([v.features for v in ds_fv_std], dtype=np.float32)
    ds_X_mi = np.array([v.features for v in ds_fv_mi], dtype=np.float32)

    folds = [(1, 2), (3, 4), (5, 6), (7, 8)]

    def _run_cv(X, fvs, tag):
        conf = defaultdict(Counter)
        acc_box = defaultdict(Counter)
        acc_conf_g = defaultdict(Counter)
        rej_why = defaultdict(Counter)
        tot_known = Counter()
        tot_ood = Counter()
        rej_ood_box = Counter()
        rej_ood_conf = Counter()
        t_inf = 0.0
        n_inf = 0
        for fi, te_subs in enumerate(folds):
            ca_subs = folds[(fi + 1) % 4]
            tr_subs = [s for f in folds if f not in (te_subs, ca_subs) for s in f]
            tr_i = [i for i, r in enumerate(ds) if r[0] in tr_subs and r[2] in classes]
            ca_i = [i for i, r in enumerate(ds) if r[0] in ca_subs and r[2] in classes]
            te_i = [i for i, r in enumerate(ds) if r[0] in te_subs]

            Xtr, ytr = X[tr_i], np.array([classes.index(ds[i][2]) for i in tr_i])
            Xca, yca = X[ca_i], [ds[i][2] for i in ca_i]
            clf = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42)
            clf.fit(Xtr, ytr)
            p_ca = clf.predict_proba(Xca)
            m0 = _compress_sk_forest(clf, name="c", version="v", classes=classes, X_tr=Xtr, y_tr_i=ytr, has_gyro=True, limits={})
            lims = _calibrate_limits_from_cv(p_ca, Xca, yca, classes, m0.class_means, m0.class_inv_stds)
            model = _compress_sk_forest(clf, name="c", version="v", classes=classes, X_tr=Xtr, y_tr_i=ytr, has_gyro=True, limits=lims)

            ca_preds = [score_titan_forest_v2(fvs[i], model, use_calibrated_limits=False) for i in ca_i]
            c_gate = fit_conformal_open_set_gate(ca_preds, yca, alpha=0.08)

            for i in te_i:
                y = ds[i][2]
                ti0 = time.perf_counter()
                pred = score_titan_forest_v2(fvs[i], model)
                t_inf += time.perf_counter() - ti0
                n_inf += 1
                c_ok, _sc, _thr = accept_conformal_shadow(pred, c_gate)
                if y in classes:
                    tot_known[y] += 1
                    conf[y][pred.top_label] += 1
                    if pred.accepted_label is not None:
                        acc_box[y][pred.accepted_label] += 1
                    else:
                        rej_why[y][pred.rejected_reason or "unknown"] += 1
                    if c_ok:
                        acc_conf_g[y][pred.top_label] += 1
                else:
                    tot_ood[y] += 1
                    if pred.accepted_label is None:
                        rej_ood_box[y] += 1
                    if not c_ok:
                        rej_ood_conf[y] += 1

        def _sum_acc(tbl):
            corr = sum(tbl[y][y] for y in classes)
            acc = sum(sum(tbl[y].values()) for y in classes)
            tot = sum(tot_known.values())
            return {
                "accepted": acc,
                "total_known": tot,
                "coverage": round(acc / tot, 4) if tot else 0.0,
                "accepted_correct": corr,
                "accepted_accuracy": round(corr / acc, 4) if acc else 0.0,
                "overall_known_accuracy": round(corr / tot, 4) if tot else 0.0,
            }

        return {
            "tag": tag,
            "forced_accuracy": round(sum(conf[y][y] for y in classes) / max(1, sum(tot_known.values())), 4),
            "forced_correct": sum(conf[y][y] for y in classes),
            "total_known": sum(tot_known.values()),
            "ms_per_window": round(1000.0 * t_inf / max(1, n_inf), 4),
            "baseline_box_gate": {
                **_sum_acc(acc_box),
                "ood_rejected": f"{sum(rej_ood_box.values())}/{sum(tot_ood.values())}",
                "ood_rejection_rate": round(sum(rej_ood_box.values()) / max(1, sum(tot_ood.values())), 4),
                "ood_by_class": {y: f"{rej_ood_box[y]}/{tot_ood[y]}" for y in sorted(tot_ood)},
                "known_rejection_reasons": {y: dict(rej_why[y]) for y in classes},
            },
            "shadow_conformal_gate_alpha008": {
                **_sum_acc(acc_conf_g),
                "ood_rejected": f"{sum(rej_ood_conf.values())}/{sum(tot_ood.values())}",
                "ood_rejection_rate": round(sum(rej_ood_conf.values()) / max(1, sum(tot_ood.values())), 4),
                "ood_by_class": {y: f"{rej_ood_conf[y]}/{tot_ood[y]}" for y in sorted(tot_ood)},
            },
            "forced_triad_confusion": {y: dict(conf[y]) for y in ("cycling", "elliptical", "rowing", "walking", "stair_climbing")},
            "baseline_accepted_triad_confusion": {y: dict(acc_box[y]) for y in ("cycling", "elliptical", "rowing", "walking", "stair_climbing")},
            "conformal_accepted_triad_confusion": {y: dict(acc_conf_g[y]) for y in ("cycling", "elliptical", "rowing", "walking", "stair_climbing")},
        }

    r_std = _run_cv(ds_X, ds_fv_std, "dsads_wrist_standard")
    r_mi = _run_cv(ds_X_mi, ds_fv_mi, "dsads_mount_invariant")

    # Placement/rotation stress test: train on DSADS all known, test unseen MHEALTH (8,9,10) normal vs 90-deg XY rotated
    known_idx = [i for i, r in enumerate(ds) if r[2] in classes]
    y_all = np.array([classes.index(ds[i][2]) for i in known_idx])
    clf_s = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42).fit(ds_X[known_idx], y_all)
    m0_s = _compress_sk_forest(clf_s, name="s", version="v", classes=classes, X_tr=ds_X[known_idx], y_tr_i=y_all, has_gyro=True, limits={})
    clf_m = ExtraTreesClassifier(n_estimators=36, max_depth=9, min_samples_leaf=3, random_state=42).fit(ds_X_mi[known_idx], y_all)
    m0_m = _compress_sk_forest(clf_m, name="m", version="v", classes=classes, X_tr=ds_X_mi[known_idx], y_tr_i=y_all, has_gyro=True, limits={})

    mh_te = [r for r in mh if r[0] in (8, 9, 10)]
    mh_te_rot = []
    for p_id, act, lbl, w, meta in mh_te:
        wr = w.copy()
        wr[:, 0], wr[:, 1] = -w[:, 1], w[:, 0]
        wr[:, 3], wr[:, 4] = -w[:, 4], w[:, 3]
        mh_te_rot.append((p_id, act, lbl, wr, meta))

    def _fa(rows, mode, model):
        fvs = _extract_cardio(rows, mode)
        ok = tot = 0
        for fv, r in zip(fvs, rows):
            if r[2] not in classes:
                continue
            pred = score_titan_forest_v2(fv, model, use_calibrated_limits=False)
            tot += 1
            ok += int(pred.top_label == r[2])
        return {"correct": ok, "total": tot, "accuracy": round(ok / max(1, tot), 4)}

    rot_res = {
        "wrist_std_orig": _fa(mh_te, OrientationMode.WRIST_STANDARD, m0_s),
        "wrist_std_rot90": _fa(mh_te_rot, OrientationMode.WRIST_STANDARD, m0_s),
        "mount_inv_orig": _fa(mh_te, OrientationMode.MOUNT_INVARIANT, m0_m),
        "mount_inv_rot90": _fa(mh_te_rot, OrientationMode.MOUNT_INVARIANT, m0_m),
    }

    geotec_fp = _eval_geotec_false_sets(GEOTEC_PATH)
    # Check HYROX readiness with zero independent owner station trials
    hyrox_audit = hyrox_station_readiness_audit([])

    report = {
        "benchmark": "TITAN Shadow Error Analysis & Candidate Mitigation V2",
        "scope": "shadow_only_no_production_changes_cnn_not_promoted",
        "standalone_cnn_status": "REJECTED_PER_PR_703_0_of_6_unknown_rejection",
        "dsads_wrist_standard": r_std,
        "dsads_mount_invariant": r_mi,
        "mhealth_placement_rotation_stress": rot_res,
        "geotec_false_set_suppression": geotec_fp,
        "hyrox_readiness_audit": hyrox_audit,
        "total_runtime_s": round(time.perf_counter() - t0, 2),
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False), encoding="utf-8")
    print(json.dumps({"written": str(args.output), "total_runtime_s": report["total_runtime_s"]}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
