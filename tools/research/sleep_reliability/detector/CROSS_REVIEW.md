# Review of the independently proposed time-restricted admission guard

Reviewed input: the classification workstream's `docs/handoff/CLASSIFICATION_RELIABILITY_EVIDENCE_HANDOFF.md`, `docs/research/SLEEP_FRAGMENT_ADMISSION.md`, and `tools/research/reliability_handoff/tests/SleepNocturnalFragmentAdmissionTests.swift`.

The test file SHA-256 is `c38855b8cb433f39291377e7795656b11e519124408663c33cd92c80f9f3f323`. It contains nine tests: one positive full-detector case and eight negative controls. Its test results belong to that workstream's differently patched source. They are not added to the 29-test integrated count in this package.

## Source-level comparison

The other candidate lowers the initial entry minimum to 45 minutes only when the full run starts at or after 20:00 or before 08:00. This package's candidate lowers that initial minimum for all full runs when the caller's minimum is at least one hour, then relies on the existing later hour-of-day rule.

For returned sleep periods, the extra initial admission is rejected before any period is appended:

1. A difference in entry admission can occur only when `minSleepS >= 3600`, the full run starts during `[08:00, 20:00)`, and `2700 <= fullDuration < minSleepS`. Outside this set, both initial guards agree.
2. `splitRunAtHRTransitions` receives `minSegmentS: minSleepS`. Its first guard at integrated `SleepDetect.swift:1301–1302` immediately returns `[run]` whenever the duration is below that minimum. For the entire difference set, the full run is therefore not split or moved to another start hour.
3. The existing `allowMergeFragment` expression at `SleepDetect.swift:134–136` is false for that unchanged daytime start. `segmentMinSleepS` remains the caller's `minSleepS`.
4. The duration check at lines 137–142 rejects the run. No period is appended, so it cannot affect merging or final duration.

This establishes equivalence of accepted-period eligibility for that guard difference under the current control flow. It does **not** establish byte-for-byte trace equivalence or identical processing cost. The broader entry emits a candidate/post-split rejection trace where the stricter early guard emits a pre-split rejection. No initial time-of-day change was integrated merely to make the implementations look identical.

## Negative-control review

| Other test input | Relevant unchanged protection | Evidence scope here |
|---|---|---|
| Isolated 50-minute fragment | Final `.filter { $0.durationS >= minSleepS }` | Direct native control passes in this package |
| 44-minute first fragment | Initial 45-minute minimum | Exact source condition; not a new native run of that test |
| Daytime 50-minute rest | Unchanged splitter early return and daytime post-split minimum | Source proof above; existing daytime tests also pass |
| Off-wrist interruption | Existing worn coverage and nocturnal merge veto | Existing native off-wrist merge regressions pass |
| Active-workout interruption | Existing activity/motion merge veto | Source reviewed; other worker's specific new fixture not rerun here |
| Entirely missing interruption | Existing observed-gap and merge coverage rules | Existing archive-discontinuity/native merge controls pass |
| 50%-covered interruption | Existing 60% merge coverage requirement | Exact source condition; other worker's specific boundary fixture not rerun here |
| Off-wrist first fragment | Worn proportion, valid HR and off-wrist candidate gates | Existing invalid-motion/quiet-evidence suite passes; specific other fixture not rerun here |

No concrete new accepted-night risk arose from the early-guard comparison. Repeating the overlapping suites was therefore not necessary to resolve a remaining blocker. The other team's negative controls remain useful coverage to retain in the combined review; none were weakened or represented as having run against this integrated detector. Both candidates still require private retained-band replay and exact-build device acceptance before inferring improved sleep accuracy.
