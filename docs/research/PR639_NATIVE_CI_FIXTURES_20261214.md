# PR 639 native CI fixture reconciliation — 2026-12-14

Exact failed head: d95919a869010f0679b0bcd55137378963fcc08b
iOS workflow: https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49225841226
Job: 151437926615.

Simulator build, IPA archive/package, signing checks and watch job succeeded.
iPhone native suite executed 2144 tests with nine failed assertions across
four test methods, zero unexpected failures. Python tests and algorithm-freeze
succeeded; visual regression was still running at inspection.

Three old synthetic V26 summary constructors declared a structural waveform
and morphology code 1 but omitted the newly required explicit rail count,
flatline assessment and complete non-rail code assessment. They no longer
qualified under the intentionally conservative production gate. Populate all
three quality fields in these positive synthetic fixtures. The respiratory
motion fixture also needs explicit zero-rail assessment so its deliberately
high measured motion really reaches the rejection predicate. Assert that
qualification before testing the burst rejection. The negative/missing
evidence regressions in OpticalAcquisitionReadinessTests remain unchanged.

The native R22 drain test expected 24 deltas from the primary tag-3 view.
The combined decoder retains 23 writer-prefix deltas per window, preserves
the trailing words as raw metadata, and exposes the historical 24-delta
interpretation separately. Assert both layouts, the exact unwritten words
and the legacy rail word rather than changing decoder behavior.

Only test fixtures and this report are changed. No physiological algorithm,
production gate, packet decoder, BLE behavior or test selection is altered.
Actual full native suite rerun required on the new head. Source-level
reconciliation verified against failed assertions and current implementations;
no local iOS execution claimed.
