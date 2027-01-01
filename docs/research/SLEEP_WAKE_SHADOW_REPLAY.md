# Terminal wake and stage replay (research only)

This work is stacked on the common-window audit. It has no production call
sites. The detector, stage classifier, publication/cache, archive, and BLE
paths are unchanged.

## Wake arms

- **Strict**: requires a canonical, second-aligned terminal 2 → 3 transition,
  a qualified immediately preceding HR/motion baseline, dense follow-up,
  consecutive positive resumption evidence, and two consecutive minutes of
  independently corroborated later activity. The proposed end is the onset
  of that later activity, not the end of the confirmation buffer.
- **Quiet-up sensitivity**: identical except that consecutive quiet minutes
  with valid RR support can substitute for an explicit return to state 2.
  This counterfactual is not a sleep label. An early confirmed wake, unresolved
  tail, missing evidence, duplicate seconds, or lack of later wake preserves
  the baseline. There is no unconditional extension; onset is immutable.

The wake comparison restages only changed intervals, using the same legacy
Python stager for all wake arms. Separately, `--stage-sensitivity` compares
the existing quality-gated V4 preset with that legacy stager on fixed intervals.
The V4 preset changes several preprocessing and model choices together; it is
not evidence for any one feature and is not a Swift-native replay.

```text
python -B tools/replay_sleep_wake_shadow.py --sqlite <closed-export.sqlite> \
  --frozen-pairs <private-cohort.json> --pair-sha256 <digest> \
  --candidate-sha256 <digest>
```

The private cohort contains chronological `a,z` reference and `s,e` detector
half-open Unix boundaries, a `development` or `heldout` partition, and
`ref` minute totals: `tib,total_sleep,awake,light,deep,rem`. Freeze pairing,
coverage eligibility and candidate policy before scoring. The required digests
cover the local pairing file and the checked-out wake shadow source. Keep both
the cohort and report local. The program refuses an adjacent SQLite WAL,
duplicates or unstable input contracts, and reports missing/ambiguous evidence
without inventing it. It outputs neither night timestamps nor epoch labels.

## Parity limits

A saved Swift session is not the Python detector output. Native canonical
duplicate selection, still-transition/leading-wake onset gates, session
reconciliation and publication inputs differ. The current native CSV replay
also defaults header version/flags and does not reproduce app persistence.
The Python replay contract preserves exact Unix, Q15 and wire flags, and
nulls for unavailable inputs; its regression is not evidence of Swift parity.
Before a production parity claim, run Swift and Python on identical full input
snapshots and calendar semantics, compare the selected canonical rows and
detector traces, then separately replay app publication with persisted state.

WHOOP aggregate durations cannot establish epochs or clinical accuracy.
No R21/R22 motion, R26 stage labels or missing RR values are fabricated.
