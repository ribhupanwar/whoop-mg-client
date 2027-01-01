# Private native capture preparation and personalised research V313–V318

Research only. [V312 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/60ff257aa15ef135e6f08ddbe785cd6cc67010b5). The actual independently labelled native cohort is still missing.

- V313: local inventory of SHA-256-pinned CRC-qualified R21 captures; relative clock and qualified runs only. No guessed activity labels.
- V314: independently reviewed exercise interval and repetition completion annotations, exact capture hash verification, out-of-capture rejection, no overwrite. Missing packet intervals are not rest.
- V315: cross-person manifests remain compatible with V306/V312; a separate one-person pilot is explicitly labeled personal.
- V316: personal native-only baseline and trajectory signatures trained on prior recordings of one person. Session-balanced scaling and calibration gates, no public fitted weights.
- V317: chronological, recording-disjoint personal evaluation with nonoverlapping native clock intervals and no reused frames. Three training, three calibration, two test recordings per target are preliminary study floors, not independent participants.
- V318: aggregate set/name/count/event metrics, unknown predictions and missing-data coverage; no promotion. A single-person pilot cannot establish cross-person accuracy.

## Local workflow

Use an existing consented native AA01 JSONL capture and an independent observer/video record. Store all files privately outside the repository. From the repo:

```sh
node tools/research_activity_native_capture_v318.cjs inventory /private/session01.jsonl
node tools/research_activity_native_capture_v318.cjs prepare /private/reviewed.json /private/manifest.json
node tools/research_activity_native_capture_v318.cjs evaluate /private/manifest.json
```

Inventory outputs the actual relative acquisition bounds and SHA-256 hash, plus an empty annotations array. Do not turn the qualified runs or sensor events into ground truth. Independently observe the exercise, set start/end and rep completion markers; align these to the first valid live R21 header. Mark rest, walking and other explicitly. Keep unobserved intervals unlabeled.

The reviewed JSON is the V306 manifest with `study_mode: "cross-person"` or `study_mode: "personal"`. For personal mode all entries have the same real participant pseudonym; each has an increasing integer `session_order` and chronological training/calibration/test role. The raw capture clocks must not overlap. A one-recording pilot can be prepared and qualified without fitting a model. Example capture entry (hash and times illustrative, not ground truth):

```json
{
  "participant": "participant-01",
  "split": "training",
  "session_order": 1,
  "capture": "session01.jsonl",
  "sha256": "<actual 64-character lowercase SHA-256 from inventory>",
  "annotations": [
    {"start_ms": 1000, "end_ms": 13000, "label": "squat", "reps": 5,
     "rep_events_ms": [3000, 5000, 7000, 9000, 11000]}
  ]
}
```

Use all required V306 top-level fields including consent and independent annotation provenance. Preparation checks the reviewed capture hash rather than silently blessing changed bytes. It writes only a new local manifest in the same directory; raw files and private timestamps are not committed. Hashes, paths, participant names and absolute acquisition clocks are excluded from aggregate evaluation. Inventory is a private local preparation output, not a public report.

At authoring 8 direct synthetic checks passed. Real physical accuracy remains unverified. No capture commands or physiological changes.
