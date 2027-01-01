# TITAN personalization: private, chronological, session-held-out shadow replay

**Research only.** This batch adds two offline commands and synthetic tests.
No iOS/Watch runtime classifier, gym logic, model bundle, activity recording,
physiology, BLE parser, history ACK/trim, storage or UI is changed. No cloud
upload, firmware action, automatic correction or model promotion. Reference
#753 `d68de8803ebaca1785550c88c4605a1b75c53b23`, tree
`27f1d0347b279876882adf5fec10384aba586f95`. Existing activity intelligence,
Gym/TITAN shadow pipelines and #726 physical/provenance gates remain intact.

## What was missing and why

The existing `TitanPersonalizationOverlay` has a bounded per-class prototype
buffer and explicit confirmation flag. It is not an evaluated chronological
personalization pipeline. In the original Python scorer, added prototypes
participate in both similarity and nearest-prototype OOD distance. Actual
synthetic source-selected fit/calibration/scoring produced a global rejection
(`low_similarity`, z RMS ~84.16) that became a `running` acceptance with z=0
when six identical confirmed examples were added. This proves the **risk** of
using the raw overlay as own-domain evidence, not a real MG failure or a
production bug. Reset restores baseline behavior. The raw overlay remains
available as a research comparison, never an admission decision.

The new offline comparison reports baseline, the existing unguarded overlay,
and a conservative guarded overlay. The guarded arm cannot turn an original
rejection into an acceptance, and a changed class must have pre-existing
unpersonalized similarity and OOD-radius support under its original limits.
Its personalized score/margin must also satisfy the original calibrations.
This intentionally does not discover arbitrary new labels or rescue rejected
classes, and can abstain more often. No new classifier, OOD threshold tuning,
or clinical/physical accuracy claim. Numerical results on held-out physical
signals are required before considering any production use.

## Private MG workflow

Use independently annotated, wrist-worn, separate STRAP live R21 capture files.
Use the existing chunk/frame JSONL format. Each logical recording must be
separate (no concatenation across recording markers). Define the capture SHA-256
from the original file bytes, before replay. Use non-identifying stable
participant pseudonyms and strictly increasing independent-session ordinals.
The `duration_ms` is the explicitly declared acquisition duration relative to
first valid live R21 header, including warmup; record its independent source and
clock alignment locally. The CLI can prove exact bytes and strict timestamp
geometry, not certify a person's identity, placement or honesty of annotations.

The local manifest schema is `strap-titan-personalization-v1`, `domain` is
`strap-r21-live-six-axis-100hz-mean10-titan43-v1`, `clock` is
`first_live_r21_header_relative_ms`. `sessions` is an array; a feedback entry
has this form (example only; the actual hash and intervals must be measured):

```json
{
  "participant": "person-03",
  "order": 1,
  "role": "feedback",
  "capture": "person03-session01.jsonl",
  "capture_sha256": "<exact 64 lowercase hex digits from this local file>",
  "sensor_position": "wrist",
  "duration_ms": 120000,
  "annotation_source": "owner_confirmed",
  "annotations": [
    {"start_ms": 10000, "end_ms": 40000, "label": "walking", "confirmed": true},
    {"start_ms": 60000, "end_ms": 90000, "label": "running", "confirmed": true}
  ]
}
```

The allowed labels are existing `TitanSportSublabel` names including explicit
`unknown`; unlabelled and mixed windows are not rest. Training, calibration,
and holdout use `annotation_source: independent_annotation` and never STRAP
predictions as truth. Only feedback has owner-confirmed intervals (confirmation
must be JSON boolean true, not an inferred label or integer). A true correction
can replace that interval in a newly saved local manifest and rerun from the
same capture; no model/feedback database is written by these tools.

Global train and calibration contain separate people. The target wearer(s)
are absent from both groups. Their earlier feedback sessions are distinct and
strictly precede every separately captured holdout session. No splitting a
single stream into training and test, no future feedback, cross-person prior,
or fitting from holdout labels. The parser additionally rejects reused file
paths/digests, repeated exact live R21 frames across recordings, exact
qualified 10-second motion arrays rewrapped under different timestamps, and
overlapping/reversed declared session extents. These controls detect exact
copy/leakage, not transformed duplicates or false pseudonyms. They intentionally
withhold ambiguous evidence rather than silently deduplicate it.

Run locally (do not put manifests or captures into Git):

```sh
python -m tools.benchmark_titan_personalization /private/manifest.json
```

Raw capture verification uses CRC-valid inbound AA01 plus exact matching logged
frames, existing qualified live R21 profile, synchronized full 100 Hz
six-axis data and lossless decoder. No fake gyro, missing data fill, historical
R21 or proprietary feature. Fixed 10-second non-overlap windows use 10-position
boxcar means at 10 Hz and the existing TITAN 43-D feature extractor. Labels
are joined after window construction. Missing/invalid sensor seconds are
abstentions on the same nominal grid, not dropped from annotated denominators.
Truncated partial-tail intervals and mixed/unlabelled windows are unscored;
no onset/offset precision claim. The declared recording duration is bounded to
2 hours and local input to 64 MiB/capture, 1 MiB manifest and 64 recordings.

Model fit uses the existing two-prototype/top-three recipe, a fixed cap of 24
training windows per class per session (evenly selected in time), and the
existing calibrated open-set limits on separate global calibration subjects.
Each target overlay retains at most six earlier confirmed examples per class;
one wearer never sees another wearer's feedback. Insufficient class calibration,
explicit unknowns, feedback, or qualified holdout coverage returns an explicit
blocker without comparison. Identical holdout windows are evaluated for all
arms and missing annotated evidence counts as abstention. Output includes
aggregate per-class confusion, true accepted precision including unknown false
accepts, known coverage, explicit unknown rejection, unscored accepts and
subject-macro precision with defined denominators. It omits all identifiers,
paths, dates, raw sensor values, digests, vectors, model weights and label
intervals. A result always has `promotion_eligible: false`.

## Separate public repeat-session research adapter

Bian, S. & Lukowicz, P. (2025), [RecGym](https://archive.ics.uci.edu/dataset/1128/recgym),
DOI [10.24432/C5PW4K](https://doi.org/10.24432/C5PW4K), CC BY 4.0, documents ten
participants with five separate days, wrist/pocket/calf sensors at 20 Hz,
eleven known exercise classes and explicit between-workout Null. This is a
better repeated-session research design than cutting one MHEALTH recording
per subject into artificially independent trials. It is a normalized corpus,
not native MG; upstream normalization fit scope is unverified, and its
published sample ordering is not physical acquisition timestamps.

The optional command uses the existing RecGym parser and normalized
44-feature hybrid descriptor, wrist only (no capacitance or other positions),
full 4-second disjoint windows, whole-interval truth and no inferred physical
posture (posture contribution explicitly disabled in this separate domain).
Global subjects 1–6 train and 7–8 calibrate as in prior repo work; separate
subjects 9–10 use day 1 independent annotations as simulated feedback and
days 2–5 as locked holdout. These labels are not the owner's corrections.
Exact 50-session census and cross-session repeated raw sensor windows are
required; Null is explicit unknown. No raw output or model publication.

```sh
python -m tools.benchmark_titan_personalization_recgym /public/RecGym.zip --sha256 <verified-public-archive-sha256>
```

**Real data status:** official UCI ZIP was downloaded in this batch and had
SHA-256 `9713a9cac8c48afd45ccf756366196f9459ba00e8f251721ff09a9d403bf41de`, matching the
known prior malformed source. Opening `RecGym.csv` failed ZIP validation.
The repo-pinned author-linked public alternative timed out; direct official
CSV returned HTTP 404 and UCI metadata provided no standardized CSV URL.
No corruption bypass, alternate labels or fabricated replacement. No public
personalization accuracy was measured. STRAP-PC tunnel was unavailable, so no
retained physical MG data was accessed. The new tests use synthetic raw AA01
frames and synthetic normalized public-like fixtures for contract validation
only. Existing verified MHEALTH figures remain historical, not personalized.

### Independent REALDISP provenance warning (not a confirmed parser defect)

[Banos, Toth & Amft, REALDISP](https://archive.ics.uci.edu/dataset/305/realdisp%2Bactivity%2Brecognition%2Bdataset),
DOI 10.24432/C5GP6D, CC BY 4.0, presently lists S1 as left calf (one-based
columns 3–15) and S8 as right lower arm (94–106). Current STRAP research
`tools/activity_realdisp_cardio_transfer.py::read_sample_rows` takes zero-based
`columns[2:8]`. However the prior report
`ACTIVITY_DSADS_CARDIO_CONFUSIONS_20261214.md` explicitly records that the
original downloaded dataset manual ordered right lower arm first (archive
SHA-256 `41a8f5ee472058f8a469de53e8307e21ae92eda7604a1b04b3fc085a59ba5530`).
The exact archive/manual was not accessible in this environment; current UCI
metadata is also malformed for S7 column coverage. Do **not** guess a new
sensor index based only on that webpage or retroactively label the old
results as calf. Treat prior REALDISP wrist-only claims as provenance pending
until the exact archive manual and actual raw column order are reconciled;
no mapping or numeric results changed in this batch.

## Tests and remaining release gates

```sh
python -m unittest tests.test_titan_personalization_replay -v
python -m unittest discover -s tests -p 'test_*.py'
node --test tests/*.test.cjs
python scripts/check_algorithm_freeze.py --base d68de8803ebaca1785550c88c4605a1b75c53b23
```

Synthetic controls exercise the existing raw overlay OOD risk, reset,
chronological/subject/source isolation, exact sensor-copy rejection including
repackaged timestamps, fixed-grid gaps and mixed labels, invalid capture and
annotation provenance, unknown denominators, two-target overlay separation,
actual CRC-qualified sensor-to-model evaluation, and normalized 50-session
intake. No accuracy promotion. Next evidence: separately collected local
owner-confirmed wrist sessions plus independently annotated later trials,
including classes, walking/daily negatives, and gym sets/rest boundaries;
measure physical held-out accuracy and per-class uncertainty, then consider
native integration only through the existing review and physical gate.
