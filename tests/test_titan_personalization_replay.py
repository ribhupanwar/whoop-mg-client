"""Synthetic source/feedback/holdout gates; no claim of measured MG accuracy."""
from collections import Counter
from copy import deepcopy
from dataclasses import replace
from hashlib import sha256
import importlib.util
import json
import math
from pathlib import Path
import struct
import tempfile
import unittest

from tests.test_activity_mg_capture import imu, records
from tools.benchmark_titan_personalization import (
    ABSTAIN, CLOCK, DOMAIN, FORMAT, UNKNOWN, Session, Window, _unique_object,
    _guarded_prediction, _windows, evaluate_sessions, load_sessions, validate_manifest,
)
from whoop.titan_activity_intelligence import (
    OrientationMode, TitanFeatureVector, TitanPersonalizationOverlay,
    calibrate_titan_classifier, fit_titan_classifier, score_titan_classifier,
)


def fv(x, y):
    return TitanFeatureVector([x, y], (1.0, 0.0, 0.0), True, OrientationMode.MOUNT_INVARIANT)


def session(person, day, role, rows, *, start=None, end=None):
    return Session(person, day, role, sha256(f"{person}-{day}".encode()).hexdigest(),
                   tuple(Window(label, feature) for label, feature in rows), start, end)


def cohort():
    samples = {"walking": [fv(-1, -.1), fv(-.8, -.15), fv(-1.1, -.2)],
               "running": [fv(1, .1), fv(.8, .15), fv(1.1, .2)]}
    labels = [(label, feature) for label, values in samples.items() for feature in values]
    negative = [(UNKNOWN, fv(0, 20)), (UNKNOWN, fv(0, -20)), (UNKNOWN, fv(50, 50))]
    return [session("private-train", 1, "train", labels),
            session("private-cal", 1, "calibration", labels + negative),
            session("private-owner", 1, "feedback", [("running", fv(0, 20))] * 6),
            session("private-owner", 2, "holdout", [("running", fv(1, .1)),
                ("walking", fv(-1, -.1)), (UNKNOWN, fv(0, 20)), ("running", None), (None, fv(1, .1))])]


def manifest(entries):
    return {"format": FORMAT, "clock": CLOCK, "domain": DOMAIN, "sessions": entries}


def ann(start, end, label, *, confirmed=False):
    out = {"start_ms": start, "end_ms": end, "label": label}
    if confirmed:
        out["confirmed"] = True
    return out


def frame(index, variant=0, *, gyro=100):
    block = bytearray(imu(index, gyro=gyro))
    # Synthetic motion arrays deliberately distinct between recordings.
    for axis, offset in enumerate((20, 220, 420, 632, 832, 1032)):
        a = [int(variant + (4096 if axis == 2 else 0) + 42 * math.sin((j + index) * .31 + axis))
             for j in range(100)]
        struct.pack_into("<100h", block, offset, *a)
    return bytes(block)


def write_capture(directory, name, indices, *, variant=0, role="feedback", participant="private-owner", order=1,
                  annotations=None, marker=False, route=None, raw_mutator=None):
    entries = []
    for index in indices:
        entries.extend(records(frame(index, variant)))
    if marker:
        entries.insert(1, {"type": "marker", "marker": "changed session"})
    if route:
        for r in entries:
            if r["type"] == "chunk":
                r["char"] = route
            else:
                r["frame"]["char"] = route
    if raw_mutator:
        raw_mutator(entries)
    raw = "".join(json.dumps(row) + "\n" for row in entries).encode()
    (directory / name).write_bytes(raw)
    return {"role": role, "participant": participant, "order": order, "sensor_position": "wrist",
            "capture": name, "capture_sha256": sha256(raw).hexdigest(), "duration_ms": 30_000,
            "annotation_source": "owner_confirmed" if role == "feedback" else "independent_annotation",
            "annotations": annotations or [ann(0, 30_000, "running", confirmed=role == "feedback")]}


class PersonalizationReplayTests(unittest.TestCase):
    def test_actual_overlay_can_make_far_rejected_example_look_in_domain(self):
        train = {"walking": [fv(-1, -.1), fv(-.8, -.15), fv(-1.1, -.2)],
                 "running": [fv(1, .1), fv(.8, .15), fv(1.1, .2)]}
        bundle = calibrate_titan_classifier(fit_titan_classifier(train, k_per_class=2, top_k=3),
            [(label, feature) for label, values in train.items() for feature in values],
            ood_rows=[fv(0, 20), fv(0, -20), fv(50, 50)])
        candidate = fv(0, 20)
        baseline = score_titan_classifier(candidate, bundle)
        self.assertIsNone(baseline.accepted_label)
        self.assertGreater(baseline.z_rms, 80)
        overlay = TitanPersonalizationOverlay(bundle)
        for _ in range(6):
            self.assertTrue(overlay.record_confirmed_example("running", candidate, user_confirmed=True))
        raw = score_titan_classifier(candidate, bundle, overlay=overlay)
        self.assertEqual(raw.accepted_label, "running")
        self.assertEqual(raw.z_rms, 0.0)
        self.assertEqual(_guarded_prediction(baseline, raw, bundle), ABSTAIN)
        overlay.reset_personalization()
        self.assertEqual(score_titan_classifier(candidate, bundle, overlay=overlay), baseline)

    def test_full_crc_capture_to_fitted_paired_report(self):
        # Entire synthetic sensor-to-report path; no real accuracy assertion.
        def write_session(d, role, person, order, start, variant, quantities):
            annotation, log, elapsed = [], [], 0
            for label, count in quantities:
                annotation.append(ann(elapsed*1000,(elapsed+count*10)*1000,label,confirmed=role=="feedback"))
                hz, amp, gyro = {"walking":(1.1,220,130),"running":(2.2,1200,1200),UNKNOWN:(3.7,2200,1700)}[label]
                for sec in range(count*10):
                    source=bytearray(imu(start+elapsed+sec))
                    for axis, offset in enumerate((20,220,420,632,832,1032)):
                        size=amp if axis<3 else gyro
                        samples=[round((4096 if axis==2 else 0) + variant*(axis+1) + size*math.sin(
                            2*math.pi*hz*(sec+j/100)+axis*.7)) for j in range(100)]
                        struct.pack_into("<100h",source,offset,*samples)
                    log.extend(records(bytes(source)))
                elapsed+=count*10
            raw="".join(json.dumps(row)+"\n" for row in log).encode()
            name=f"{role}.jsonl"; (d/name).write_bytes(raw)
            return {"participant":person,"order":order,"role":role,"capture":name,
                    "capture_sha256":sha256(raw).hexdigest(),"sensor_position":"wrist",
                    "duration_ms":elapsed*1000,"annotations":annotation,
                    "annotation_source":"owner_confirmed" if role=="feedback" else "independent_annotation"}
        with tempfile.TemporaryDirectory() as folder:
            d=Path(folder)
            first=[("walking",4),("running",4)]
            entries=[write_session(d,"train","private-a",1,1000,1,first),
                     write_session(d,"calibration","private-b",1,2000,2,first+[(UNKNOWN,3)]),
                     write_session(d,"feedback","private-c",1,3000,3,[("walking",2),("running",2)]),
                     write_session(d,"holdout","private-c",2,4000,4,[("walking",2),("running",2),(UNKNOWN,2)])]
            sessions=load_sessions(manifest(entries),d)
            report=evaluate_sessions(sessions)
            self.assertTrue(report["evaluation_ready"],report)
            self.assertEqual(report["heldout_annotated_windows"],6)
            self.assertEqual(report["feedback_exemplars"],4)
            self.assertEqual(report["accepted_after_baseline_rejection"]["guarded_overlay_research"],0)
            self.assertFalse(report["promotion_eligible"])
            self.assertNotIn("private-",json.dumps(report))

    def test_earlier_feedback_only_and_guarded_unknown_denominators(self):
        data = cohort()
        result = evaluate_sessions(data, dimensions=2)
        self.assertTrue(result["evaluation_ready"], result)
        self.assertFalse(result["promotion_eligible"])
        self.assertEqual(result["feedback_exemplars"], 6)
        self.assertEqual(result["heldout_annotated_windows"], 4)
        self.assertEqual(result["coverage"]["holdout"]["missing_signal"], 1)
        base = result["pooled"]["baseline"]
        raw = result["pooled"]["raw_overlay_research"]
        guarded = result["pooled"]["guarded_overlay_research"]
        self.assertEqual(base["known_total"], 3)
        self.assertEqual(base["unknown_total"], 1)
        self.assertEqual(raw["unknown_false_accepted"], 1)
        self.assertEqual(guarded["unknown_false_accepted"], 0)
        self.assertEqual(result["accepted_after_baseline_rejection"]["guarded_overlay_research"], 0)
        self.assertGreater(result["accepted_after_baseline_rejection"]["raw_overlay_research"], 0)
        self.assertNotIn("private-", json.dumps(result))
        self.assertEqual(result, evaluate_sessions(reversed(data), dimensions=2))
        # Heldout labels may alter evaluation metrics, never fitting or inference.
        test = data[-1]
        swapped = replace(test, windows=tuple(replace(w, truth={"walking":"running", "running":"walking"}.get(w.truth,w.truth))
                                              for w in test.windows))
        other = evaluate_sessions([*data[:-1], swapped], dimensions=2)
        self.assertTrue(other["evaluation_ready"])
        for name in result["pooled"]:
            before, after = result["pooled"][name], other["pooled"][name]
            self.assertEqual(before["accepted_total"], after["accepted_total"])
            self.assertEqual([sum(row[c] for row in before["confusion"].values()) for c in ("walking","running",ABSTAIN)],
                             [sum(row[c] for row in after["confusion"].values()) for c in ("walking","running",ABSTAIN)])

    def test_feedback_is_not_shared_across_target_people(self):
        rows=cohort()
        second=[session("private-owner-b",1,"feedback",[("walking",fv(-1,-.1))]*3),
                session("private-owner-b",2,"holdout",[("running",fv(1,.1)),
                        ("walking",fv(-1,-.1)),(UNKNOWN,fv(0,20))])]
        report=evaluate_sessions(rows+second,dimensions=2)
        self.assertTrue(report["evaluation_ready"])
        self.assertEqual(report["coverage"]["holdout"]["participants"],2)
        self.assertEqual(report["feedback_exemplars"],9)
        self.assertEqual(report["pooled"]["raw_overlay_research"]["unknown_false_accepted"],1)
        self.assertEqual(report["pooled"]["guarded_overlay_research"]["unknown_false_accepted"],0)

    def test_guarded_switched_class_needs_original_unadapted_evidence(self):
        train={"walking":[fv(-1,-.1),fv(-.8,-.15),fv(-1.1,-.2)],
               "running":[fv(1,.1),fv(.8,.15),fv(1.1,.2)]}
        bundle=calibrate_titan_classifier(fit_titan_classifier(train,k_per_class=2,top_k=3),
            [(label,v) for label,values in train.items() for v in values])
        base=score_titan_classifier(fv(-1,-.1),bundle)
        self.assertEqual(base.accepted_label,"walking")
        proposal=replace(base,accepted_label="running")
        self.assertEqual(_guarded_prediction(base,proposal,bundle),ABSTAIN)
        limits=bundle.limits["running"]
        original=next(c for c in base.top_candidates if c.label=="running")
        eligible=replace(original,score=limits.min_score,z_rms=limits.max_z_rms)
        changed=replace(base,top_candidates=(eligible,))
        self.assertEqual(_guarded_prediction(changed,proposal,bundle),"running")
        for invalid in (replace(eligible,score=limits.min_score-1e-9),
                        replace(eligible,z_rms=limits.max_z_rms+1e-9)):
            self.assertEqual(_guarded_prediction(replace(base,top_candidates=(invalid,)),proposal,bundle),ABSTAIN)
        self.assertEqual(_guarded_prediction(replace(base,top_candidates=()), proposal,bundle),ABSTAIN)
        with self.assertRaisesRegex(ValueError,"duplicate JSON"):
            json.loads('{"confirmed":false,"confirmed":true}',object_pairs_hook=_unique_object)

    def test_no_subject_session_digest_or_future_feedback_leakage(self):
        rows = cohort()
        variants = (
            [replace(rows[0], participant=rows[2].participant), *rows[1:]],
            [*rows[:1], replace(rows[1], participant=rows[0].participant, order=2), *rows[2:]],
            [*rows[:3], replace(rows[3], participant="unmatched")],
            [*rows[:3], replace(rows[3], order=1)],
            [*rows[:2], replace(rows[2], order=3), rows[3]],
            [*rows[:3], replace(rows[3], digest=rows[2].digest)],
            [*rows[:2], replace(rows[2], start=100, end=200), replace(rows[3], start=199, end=300)],
            [*rows[:3], replace(rows[3], windows=(Window("walking", fv(float("nan"),1)),))],
        )
        for i, data in enumerate(variants):
            with self.subTest(i=i), self.assertRaises(ValueError):
                evaluate_sessions(data, dimensions=2)

    def test_missing_evidence_refuses_comparison(self):
        rows = cohort()
        for idx, variant, reason in (
            (0, replace(rows[0], windows=rows[0].windows[:3]), "insufficient_training_classes"),
            (1, replace(rows[1], windows=rows[1].windows[:6]), "insufficient_explicit_calibration_unknowns"),
            (2, replace(rows[2], windows=(Window(UNKNOWN, fv(0,20)),)), "target_without_qualified_prior_feedback"),
            (3, replace(rows[3], windows=tuple(w for w in rows[3].windows if w.truth != UNKNOWN)), "insufficient_independent_holdout_coverage"),
        ):
            with self.subTest(reason=reason):
                data = rows.copy(); data[idx] = variant
                result = evaluate_sessions(data, dimensions=2)
                self.assertFalse(result["evaluation_ready"])
                self.assertEqual(result["blocker"], reason)
                self.assertNotIn("pooled", result)

    def test_fixed_grid_missing_and_mixed_do_not_reanchor(self):
        blocks = [frame(i) for i in range(30) if i != 5]
        windows, start, end, motion = _windows(blocks, [ann(0,15_000,"running"),ann(15_000,30_000,"walking")],30_000)
        self.assertEqual([w.truth for w in windows], ["running",None,"walking"])
        self.assertEqual([w.feature is not None for w in windows], [False,True,True])
        self.assertEqual(len(motion), 2)
        blank, *_ = _windows(blocks, [],30_000)
        self.assertEqual([w.feature for w in windows], [w.feature for w in blank])
        self.assertEqual(end-start, 30*32768)
        for invalid in ([frame(1), frame(0)], [frame(0),frame(0,1)], [frame(0),frame(30)]):
            with self.assertRaises(ValueError):
                _windows(invalid,[],30_000)

    def test_private_verified_capture_source_and_annotation_gates(self):
        with tempfile.TemporaryDirectory() as temp:
            d=Path(temp)
            a=write_capture(d,"session-a.jsonl",range(10),variant=20)
            b=write_capture(d,"session-b.jsonl",range(30,40),variant=21,role="holdout",order=2)
            good=manifest([a,b])
            rows=load_sessions(good,d)
            self.assertEqual([sum(w.feature is not None for w in s.windows) for s in rows], [1,1])
            self.assertEqual([sum(w.feature is None for w in s.windows) for s in rows], [2,2])
            for mutate in (
                lambda row: row.update(annotation_source="automatic_prediction"),
                lambda row: row.update(sensor_position="pocket"),
                lambda row: row["annotations"][0].update(confirmed=1),
                lambda row: row["annotations"].append(ann(0,5_000,"walking",confirmed=True)),
                lambda row: row.update(capture_sha256="0"*64),
                lambda row: row.update(capture=str(d/"session-a.jsonl")),
            ):
                bad=deepcopy(a); mutate(bad)
                with self.assertRaises(ValueError):
                    load_sessions(manifest([bad]),d)
            with self.assertRaisesRegex(ValueError,"reused path"):
                load_sessions(manifest([a,{**a,"order":2}]),d)
            repacked=write_capture(d,"repacked.jsonl",range(10),variant=20,role="holdout",order=2)
            with self.assertRaisesRegex(ValueError,"frame repeated"):
                load_sessions(manifest([a,repacked]),d)
            # Exact sensor arrays with changed headers are also ambiguous.
            # Re-encode the first recording's sensor arrays with new timestamps.
            source_blocks=[frame(i,20) for i in range(10)]
            shifted=[]
            for i,block in enumerate(source_blocks):
                changed=bytearray(block); struct.pack_into("<IIH",changed,3,i+200,1200+i,123)
                shifted.extend(records(bytes(changed)))
            data="".join(json.dumps(row)+"\n" for row in shifted).encode()
            (d/"shifted.jsonl").write_bytes(data)
            c={**b,"capture":"shifted.jsonl","capture_sha256":sha256(data).hexdigest()}
            with self.assertRaisesRegex(ValueError,"motion window repeated"):
                load_sessions(manifest([a,c]),d)
            for kwargs in ({"marker":True},{"route":"fd4b0004_evt"},
                           {"raw_mutator":lambda entries: entries[1].update(chunk="00"+entries[1]["chunk"][2:])}):
                bad=write_capture(d,"bad.jsonl",range(10),**kwargs)
                with self.assertRaises(ValueError):
                    load_sessions(manifest([bad]),d)


@unittest.skipUnless(importlib.util.find_spec("numpy") and importlib.util.find_spec("sklearn"),
                     "optional public RecGym dependencies unavailable")
class PublicPersonalizationAdapterTests(unittest.TestCase):
    def test_public_session_census_and_nonoverlap_truth_preserves_sources(self):
        import numpy as np
        from tools import research_activity_recgym as recgym
        from tools.benchmark_titan_personalization_recgym import prepare_sessions
        rng=np.random.default_rng(712)
        streams=[]
        for p in recgym.ROLE:
            for day in range(1,6):
                rows=rng.normal(0,1,size=(161,6)).astype(np.float32)
                labels=np.zeros(161,dtype=np.uint8)
                labels[80:120]=1; labels[120:160]=2
                streams.append(dict(person=p,day=day,split=recgym.ROLE[p],x=rows,labels=labels))
        prepared=prepare_sessions(streams)
        self.assertEqual(Counter(s.role for s in prepared),{"train":30,"calibration":10,"feedback":2,"holdout":8})
        self.assertTrue(all(len(s.windows)==2 and [w.truth for w in s.windows]==[UNKNOWN,None] for s in prepared))
        self.assertTrue(all(len(w.feature.features)==44 for s in prepared for w in s.windows))
        with self.assertRaises(ValueError):prepare_sessions(streams[:-1])
        streams[-1]["x"][:80]=streams[0]["x"][:80]
        with self.assertRaisesRegex(ValueError,"exact sensor window repeated"):
            prepare_sessions(streams)


if __name__ == "__main__":
    unittest.main()
