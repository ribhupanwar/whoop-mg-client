# Native strength qualification and held-out replay V301–V306

Research-only, local inputs. [V300 verification](https://github.com/ribhupanwar/whoop-mg-client/pull/640#issuecomment-7735711347). V300's physical input audit was unlabeled; it does not establish recognition accuracy.

- V301: SHA-256-pinned private capture manifest; independently declared annotations, consent, participant-exclusive training/calibration/test. No raw files, participant IDs or absolute sensor timestamps in aggregate results.
- V302: reuse V300 CRC and exact frame-witness checks; strict 100 Hz R21 qualification; Q15 relative clock; missing, partial, saturated or configuration-discontinuous blocks break 50 Hz runs. Reused live frames rejected.
- V303: qualify real set intervals and observed rep completion markers; require three distinct training, three calibration and two test participants per target. Require 30 seconds and two participants of rest, walking and other per split. These are preliminary research floors, not release criteria.
- V304: fit native-only participant-balanced ranker. Existing feature extractor is reused but no RecoFit/uLift fitted weights transfer. Candidate segmentation chosen from training geometry with calibration veto; calibration unknown/unmatched negatives included.
- V305: train strict/relaxed observed-cycle count choice, require >=3 calibration people and zero wrong-name counts or count errors >1. Rep event completion scored one-to-one at a fixed ±500 ms tolerance, not anatomical ground truth inferred from counts.
- V306: freeze all decisions before test scoring; report set/name/count outcomes, unscored predictions and event timing separately. Missing labelled evidence returns a qualification report instead of fitting. No workout persisted or production eligible flag enabled.

## Private workflow

Keep the manifest and captures in a private directory outside the repo. Use one file per recording, with the existing inbound AA01 chunk + decoded-frame witness format. Independent observer/video annotations must be aligned to the first valid live R21 header, not to app estimates. Record actual rep completion markers; no fabricated events. The manifest uses half-open intervals in relative milliseconds. Rest, walking and other should be explicitly annotated. Unlabelled regions are unscored, not presumed rest.

Example schema (illustrative only; replace the hash with the actual local SHA-256 and collect real annotations; this single example is intentionally insufficient for model fitting):

```json
{
  "format": "strap-mg-labelled-strength-v1",
  "clock": "first_live_r21_header_relative_ms",
  "annotation_source": "independent",
  "rep_event_kind": "completion",
  "consent_confirmed": true,
  "targets": ["squat", "chest_press"],
  "captures": [{
    "participant": "participant-01",
    "split": "training",
    "capture": "session01.jsonl",
    "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "annotations": [
      {"start_ms": 0, "end_ms": 10000, "label": "rest"},
      {"start_ms": 10000, "end_ms": 20000, "label": "squat", "reps": 4, "rep_events_ms": [12000, 14000, 16000, 18000]}
    ]
  }]
}
```

```sh
node tools/research_activity_native_strength_v306.cjs PRIVATE_MANIFEST.json --qualify-only
node tools/research_activity_native_strength_v306.cjs PRIVATE_MANIFEST.json
node --test tests/activity_native_strength_v306.test.cjs
```

At authoring 12 direct synthetic JS checks passed. Automated fixture tests are synthetic, not native physical recognition validation. No independently labelled native strength cohort was available for actual replay. The user must provide consented captures and independent labels; no live BLE writes or capture command is part of this batch.

Follow-up hardening: retain the last valid header tick through invalid-header barriers; an older clock cannot reopen a run. Partially matched truth intervals remain visible in geometric/name diagnostics but cannot qualify a repetition count. Calibration rejects gates with incomplete matched count evidence. Negative-only predictions are distinguished from unmatched predictions spanning exercise boundaries. Two additional focused regression tests cover these cases.
