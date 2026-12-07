# Nocturnal fragment admission: confirmed detector control-flow fix

**Integration status:** this report describes the executed research candidate
in `tools/research/reliability_handoff/candidate.patch`. Production application
belongs to the independent `fix/sleep-recording-reliability` workstream, not
classification PR #516. The bundled tests are outside iOS test discovery;
`tools/research/reliability_handoff/run_candidate.py` reconstructs and tests the
candidate in a temporary source tree without modifying the checkout. Historical
before/after evidence below retains its original executed provenance.

## Result

A source-exact native Swift reproduction confirmed that the detector discarded a 50-minute nocturnal first fragment before its existing 45-minute fragment/merge policy could inspect it. The smallest fix changes only that early admission threshold, for the same nocturnal start-hour condition already used downstream. It does not lower the final minimum sleep duration.

**Evidence classification:** the contradictory guards are a **confirmed source fact**; the full-detector failing/passing case is a **reproducible synthetic failure**. The correction restores the detector's existing fragment policy. It is not PSG validation, a physiological threshold calibration, or evidence that this caused the owner's particular reported night.

The tested baseline `7fc6ddee` has byte-identical `SleepDetect.swift` content to audited reference `c9ebda6626ad8a70894ae9a84acac088692b3539`. Baseline file SHA-256 is `f8cdc5ddf30820e69946999d1380e12446b692aafc791bf79240edbc43629dae`.

## Source cause

At the original reference:

- `ios/Strap/Analysis/SleepDetect.swift:105–115` computes `fullDuration`, then immediately requires `fullDuration >= minSleepS`; default `minSleepS` is 3,600 seconds.
- `SleepDetect.swift:129–138` subsequently permits a nocturnal segment to be at least `45 * 60` seconds when `minSleepS >= 3600` and its start hour is at least 20 or below 8.
- `SleepDetect.swift:446–450` explicitly permits those 45-minute fragments to enter nocturnal merging.
- `SleepDetect.swift:686–688` applies the full `minSleepS` filter after merging.

A separately movement-delimited 3,000-second run could never reach the later 2,700-second policy. Direct helper tests with a manually constructed short `SleepPeriod` did not exercise this earlier rejection.

## Reproducible full-detector input

All records are generated, one per second. Calendar is explicitly `Asia/Kolkata`; dates below are in that calendar. No physical recording or inferred RR timing is involved.

| Interval | HR BPM | Dynamic acceleration g | Coarse state |
|---|---:|---:|---:|
| December 5 22:30–23:00 | 90 | 0.20 | 0 |
| December 5 23:00–23:50 | 55 | 0.007 | 2 |
| December 5 23:50–December 6 00:00 | 80 | 0.10 | 3 |
| December 6 00:00–04:00 | 55 | 0.007 | 2 |
| December 6 04:00–04:30 | 90 | 0.20 | 0 |

Gravity is finite `(0,0,1)`. The ten-minute interruption exceeds the existing five-minute gap-closing threshold, has full on-wrist coverage, and remains below the sustained-workout motion veto. HR and state values make the fixture interpretable; they are not ground-truth sleep labels.

### Before

The actual detector trace contains `preSplitMinSleep`, verdict `dropped`, duration `3000`, minimum `3600`, first start `1796491800`. Full detection returns one window **00:00–04:00**, duration 14,400 seconds. Passing the exact two independently qualified fragments to the unchanged merge helper returns **23:00–04:00**, duration 18,000 seconds. The isolated first 50-minute fragment returns no night.

### After

The early threshold becomes:

```swift
let candidateMinSleepS = minSleepS >= 3600 && (fullStartHour >= 20 || fullStartHour < 8)
    ? 45 * 60 : minSleepS
guard fullDuration >= candidateMinSleepS else { ... }
```

The existing HR, observed-second, wear, daytime, onset, merge, workout, maximum-span and final minimum-duration checks still run. The full fixture now returns **23:00–04:00**, with an awakening event and the same 04:00 end. This is a five-hour in-bed detector window, including the observed ten-minute interruption; it is not a claim of five hours asleep.

The production diff is confined to candidate admission and its diagnostic minimum. No protected HRV or RR arithmetic changed. Final unmerged fragments still must meet the default 60-minute minimum.

## Native regression evidence

Bundled file: `tools/research/reliability_handoff/tests/SleepNocturnalFragmentAdmissionTests.swift`.
It was originally executed from `ios/StrapTests` before integration ownership
was assigned to the separate reliability workstream; its contents and hash are
unchanged.

The **same nine native XCTest bodies** ran against baseline and corrected source with Swift 6.2.1 on Linux. Baseline: **one test failed with four assertions; eight tests passed**. Corrected source: **nine tests passed, zero failures**. This is native execution of actual production `SleepDetect.swift`, not a Python replica.

The positive case asserts the whole detector result, original start, unchanged end, exact duration, awakening event and absence of the premature rejection. Negative controls assert:

1. An isolated 50-minute nocturnal fragment still produces no accepted night.
2. A 44-minute fragment remains below the existing fragment minimum.
3. A 50-minute daytime rest does not gain nocturnal admission.
4. An off-wrist interruption does not join the fragments.
5. A sustained active-workout interruption does not join the fragments.
6. An entirely missing interruption does not join the fragments.
7. An interruption with only 50% worn-second coverage fails the existing 60% merge gate.
8. An off-wrist first fragment cannot establish the earlier onset.

The probe copies the full detector/HRV/decoder source and extracts exact Foundation support declarations and the actual `HistoricalCaptureRecovery.merged` implementation. It does not substitute a merge stub or duplicate the detector arithmetic. It does not exercise iOS UI, BLE, database persistence, background scheduling or a physical device.

## Reproduction

With Swift available on PATH, or by setting `SWIFTC` to its absolute path:

```bash
TZ=Asia/Kolkata python tools/research/sleep_reliability_probe.py \
  --source-ref c9ebda6626ad8a70894ae9a84acac088692b3539 \
  --test-file tools/research/reliability_handoff/tests/SleepNocturnalFragmentAdmissionTests.swift \
  --output /tmp/fragment-before-source-manifest.json

python tools/research/reliability_handoff/run_candidate.py \
  --output /tmp/strap-reliability-candidate-results
```

The isolated candidate runner combines the nine new detector cases with the
unchanged fourteen bathroom-merge tests, five invalid-motion tests and five
respiration-reason tests: 33 native XCTest cases in total. It pins `TZ=UTC` for
the unchanged historical fixture described below and records all individual
test/source hashes. The original 28-test detector-only evidence remains in the
historical logs; the combined candidate run is separately recorded in
`tools/research/reliability_handoff/results`.

The baseline reproduction command uses the publicly reachable audited commit `c9ebda6626ad8a70894ae9a84acac088692b3539`. Actual original run manifests retain `7fc6ddee` as executed; its detector blob is identical, as verified by `git diff c9ebda6626ad8a70894ae9a84acac088692b3539 7fc6ddee -- ios/Strap/Analysis/SleepDetect.swift` producing no diff. The baseline command is expected to exit nonzero for the positive regression. The candidate runner archives reachable checkpoint `87dae547c78f28668c7702e56892540724a6d6bd` and checks the identical baseline detector hash before applying the exact patch. Both commands record source/test hashes. `tools/research/sleep_reliability_before.json` preserves the original executed full-detector/helper comparison and trace.

## Existing regression fixture timezone

The combined run includes the new nine detector tests, the unchanged fourteen `SleepBathroomBreakMergingTests`, and the unchanged five `SleepDetectInvalidMotionTests`. Under ambient `Asia/Kolkata`, the new nine and invalid-motion five tests pass. One older bathroom helper test, `testWasoBackwardMergeUpTo120Min`, fails two assertions because its hardcoded timestamps describe 23:00–03:00 UTC but it calls `Calendar.current`. In Kolkata, that first window ends at 08:30, outside the unchanged before-06:00 extended-WASO policy. This test calls the unchanged merge helper directly, not the modified candidate-admission path.

The same existing test executed against baseline `7fc6ddee` with `TZ=UTC` passes. The complete corrected-source UTC run executes **28 native tests, all passing with zero failures** (14 existing bathroom + 5 existing invalid-motion + 9 new admission tests). Existing tests and production merge guards were preserved; the combined reproduction command explicitly uses UTC, matching that fixture's declared clock. The new regression uses an explicit Kolkata calendar and passes independently of the process timezone. This is a fixture portability limitation, not evidence that an incorrect real-world timezone should be forced to UTC.

Completed raw logs and exact source/test manifests are preserved in `tools/research/sleep_classification_native/results/fragment_*`. The `fragment_existing_ist_*` files retain the observed failure; `fragment_existing_baseline_utc_*` retain the baseline UTC check; `fragment_existing_utc_*` retain the 28-test passing run. Before/after detector regression manifests carry the same test SHA-256, `c38855b8cb433f39291377e7795656b11e519124408663c33cd92c80f9f3f323`.

## Deployment and evidence limits

Changing a detector can change an inferred window, and hence downstream staging and scores for affected inputs. Session/cache recipe invalidation must be handled through the repository's existing upgrade machinery; `SleepDetect.onsetRecipe` itself is only a trace marker. Existing sessions and owner corrections must remain protected. No retained private nights were available for replay, so native fixtures and CI do not establish the affected-night prevalence or real-world accuracy.

The fix does not remove the post-wake observation requirements or promise immediate score publication. A late onset, a delayed publication and an unavailable score require separate evidence. This result resolves one demonstrated control-flow inconsistency only.
