# Vitals evidence revision boundaries

## Revision 1 — original 14-case audit

The complete original bundle, including its runner, fixtures, patches, raw logs,
reports and manifest, is preserved at
`revisions/01_before_window_eligibility_fix/`. It is an immutable copy of the
24-file bundle that passed the first integrated 14-case run. Its own manifest
still verifies the original 23 payload files.

The historical top-level `evidence/before_main`, `evidence/isolated_patches`,
`evidence/integrated_worktree`, `evidence/source_probe`, and
`evidence/patch_generation.json` are also preserved byte-for-byte. Their paths
and test counts must not be relabeled as revision-2 evidence.

Revision-1 `Respiration.swift` SHA-256:

`10784ce5789eab64fceca94a10c117547fc0bc67016599176885f7d5c3057f07`

This first correction correctly replaced the false “900 s, short of 150 s”
explanation for a long flat signal. It still inferred eligible analysis windows
from adequate wall-clock length alone, which was incomplete.

## Revision 2 — analysis-window eligibility distinction

The independent classification handoff supplied this counterexample:

| Fixture property | Value |
|---|---:|
| Consecutive observed, worn, still seconds | 150 |
| RR payload per second | One 800 ms interval |
| Total retained beats | 150 |
| Wall-clock span | 150 seconds |
| Summed RR duration | 120 seconds |
| Existing required minimum coverage | 80% |
| Existing required cumulative duration | 150 seconds |
| Attempted spectral windows | 0 |

Coverage passes; cumulative duration does not. With no attempted window, the
previous integrated explanation about absent modulation in eligible windows was
incorrect. Both versions correctly withhold a rate.

Only the unavailable-reason selection changed in
`ios/Strap/Analysis/Respiration.swift:99–107`. Existing overcounted/undercovered
reason precedence remains first. Otherwise, `attemptedWindows > 0` selects the
no-qualifying-modulation explanation; zero attempts select an actually short
wall-clock explanation or the new no-eligible-segment explanation. No numeric
threshold, RR selection, spectral processing, consensus, accepted rate, beat
count or accepted-window calculation was changed.

Revision-2 `Respiration.swift` SHA-256:

`ebf352910ab5ec67698be7e9c8988e6e57f4434fafe457fb3be235ec45b0e36b`

One test was added to `RespirationAvailabilityRegressionTests.swift:65–79`:
`testAdequateWallClockSpanWithoutAnEligibleWindowIsNotCalledAbsentModulation`.
Its retained-beat, withheld-rate and zero-accepted-window assertions pass both
before and after the change. Its exact reason assertion fails before and passes
after. The original 14 cases remain unchanged.

| Native run | Outcome |
|---|---|
| Current 15 tests against unmodified main | 11 failed cases, 22 failed assertions |
| Current 15 tests against previous integrated source | Exactly the new reason assertion fails |
| Current 15 tests against corrected integrated source | All 15 pass |

The full logs and manifests are respectively in
`evidence/revision2_baseline_main/`, `evidence/revision2_before_reason_fix/`, and
`evidence/revision2_integrated_worktree/`. All runs compiled successfully.

The current patch generator replaces patch 03 with its corrected version against
the same pinned main commit. Patches 01 and 02 are unchanged. It does **not** add a
fourth cumulative patch. Current `patch_manifest.json` and
`patch_application_manifest.json` describe revision 2; the originals are in the
revision-1 archive. Reapplying the current three patches to the base reconstructed
the integrated bytes of all seven affected source files exactly.

## Replaying either revision

Use the prerequisites and path variables from `README.md`. Current `--tests`
selects 15 fixtures. To replay the historical 14-case baseline, use the archived
runner and its archived fixtures:

```bash
VITALS_OLD_BUNDLE="$VITALS_BUNDLE/revisions/01_before_window_eligibility_fix"
python3 "$VITALS_OLD_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" \
  --swiftc "$VITALS_SWIFTC" --tests \
  --output-dir "$VITALS_OUTPUT/historical-14-baseline"
```

To reproduce the newly exposed failure against the revision-1 patch, apply only
the archived patches to a new source copy, then run the current 15 fixtures:

```bash
VITALS_OLD_COPY=$(mktemp -d)
git -C "$STRAP_REPO" archive "$VITALS_BASE" | tar -x -C "$VITALS_OLD_COPY"
for VITALS_PATCH in "$VITALS_OLD_BUNDLE"/patches/*.patch; do
  git -C "$VITALS_OLD_COPY" apply --check "$VITALS_PATCH"
  git -C "$VITALS_OLD_COPY" apply "$VITALS_PATCH"
done
python3 "$VITALS_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" --source-dir "$VITALS_OLD_COPY" \
  --swiftc "$VITALS_SWIFTC" --tests \
  --output-dir "$VITALS_OUTPUT/revision1-source-with-15-tests"
```

That reconstruction contains the earlier vitals patch, not the separate detector
and session changes in the full integrated worktree. The native runner uses only
session input-member declarations; each execution records all exact source
hashes so these source variants remain explicit. The recorded direct-before run
used the actual integrated working source.

No full iOS, hardware, clinical, respiratory-accuracy or PSG validation is added
by this revision. It improves the truthfulness of a rejection explanation.
