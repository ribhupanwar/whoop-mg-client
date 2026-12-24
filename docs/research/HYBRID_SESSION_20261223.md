# Local HYROX and gym review

Run `python -m tools.research.hybrid_session PATH_TO_PRIVATE_JSON` from the repository. The command reads one file and writes a private report to stdout. Keep both outside the checkout. It does not write to the app or train TITAN.

```json
{
  "start": 1000, "end": 1540,
  "anchors": {"resting": 60, "maximum": 160},
  "phases": [
    {"start": 1000, "end": 1300, "label": "run", "meters": 1000},
    {"start": 1300, "end": 1340, "label": "transition"},
    {"start": 1340, "end": 1440, "label": "wall_ball", "reps": 15},
    {"start": 1440, "end": 1460, "label": "rest"},
    {"start": 1460, "end": 1540, "label": "wall_ball"}
  ],
  "hr": [{"unix": 1040, "bpm": 150, "qualified": true}],
  "windows": [
    {"start": 1000, "end": 1100, "active": true, "sport": "running", "confidence": 0.9}
  ]
}
```

The example is synthetic. Times are Unix seconds, inclusive start and exclusive end. Mark each interval or set separately in order. Allowed labels are `run`, `ski_erg`, `sled_push`, `sled_pull`, `burpee_broad_jump`, `rowing`, `farmers_carry`, `sandbag_lunge`, `wall_ball`, `gym_set`, `rest`, `transition` and `unknown`. Mark rest only when observed. Unmarked time stays unmarked. Distance gives elapsed running pace including pauses within the marker.

Use on-wrist quality-checked HR for one session and device clock. Supply no anchors if unavailable. Each observed second counts once. Conflicts are missing and counted separately. The zone array starts at below-Z1, then Z1 through Z5. Above-maximum samples are separate. The array is null without anchors. Always read HR seconds alongside it.

Optional TITAN windows are independent original votes. The existing state machine receives no station labels. Confirmation seconds are relative to the predicted start and include the confirming second. Compare reported spans with annotated boundaries to measure onset, end and duration error. A sport overlap measures broad agreement only. No prediction and an explicit unknown vote have different meanings.

An optional `motion` object per set accepts `hz` of 25, 50 or 100 and a complete `samples` grid of [Unix milliseconds, ax, ay, az] in m/s². The existing Stage E accelerometer path runs without an exercise hint on the marked set. Broken grids and nonperiodic results yield null. Signed rep error is shadow minus owner. A ten-cycle synthetic fixture returned nine. Do not replace recorded counts. Automatic set discovery and station decisions remain outside this tool.

For validation, label clock offsets, wearer, placement, rests, transitions and ordinary movement independently. Keep subjects and sessions disjoint. Record missed and extra intervals, overlap, latency, per-class precision and recall, macro F1 over supported classes, accepted coverage, explicit unknowns and false positives per negative hour. Compare rep error including missed sets. Use a paired physical battery run for energy. No current owner station labels or native energy results were used.
