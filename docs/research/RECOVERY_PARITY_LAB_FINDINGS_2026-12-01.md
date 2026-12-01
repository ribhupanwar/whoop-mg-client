# Recovery Parity Lab — Evidence-Backed Findings (2026-12-01)

Read-only audit of `ribhupanwar/whoop-mg-client` @ `origin/main` (`2289797e`).
No production HRV, RHR, RR filtering, Recovery, sleep or historical-step logic
was modified. No freeze-manifest or guard file was touched. No private captures
or personal golden results are included.

## What was built (all read-only / shadow)

| Artifact | Path | Purpose |
|---|---|---|
| Lab module | `whoop/accuracy/recovery_parity.py` | Decomposes Recovery, recomputes baseline under 7/28/all-day horizons, surfaces RR quality, scores patent-inspired overnight HRV windows. Imports production read-only. |
| Deterministic tests | `tests/test_recovery_parity_lab.py` | 17 tests: production parity, baseline-window sensitivity, RR quality, HRV windows, reference honesty. |
| Report generator | `tools/recovery_parity_report.py` | Deterministic per-night error report (Markdown + JSON). Never fabricates reference. |
| Example spec | `docs/research/recovery_parity_example_spec.json` | 1 genuine reference night + 2 labelled synthetic sensitivity nights. |
| Generated report | `docs/research/RECOVERY_PARITY_REPORT_2026-12-01.md` / `.json` | Output of the example spec. |

## Recovery score components (production, unchanged)

`whoop.health.recovery_score` (health.py:1245) is a weighted, renormalised
composite:

- `hrv_component = logistic((lnRMSSD - baseline.ln_rmssd_mean)/baseline.ln_rmssd_sd)`
- `rhr_component = logistic(-(RHR - baseline.rhr_mean)/baseline.rhr_sd)`
- `sleep_component = min(100, 100*sleep_hours/sleep_need_hours)` (or supplied `sleep_performance`)
- weights `{hrv:0.5, rhr:0.2, sleep:0.3}`, renormalised over available inputs
- optional respiratory-rate illness damping: `delta = RR - RR_baseline >= 1.2`
  dampens score by up to 25% (health.py:1284)
- **No score at all** until `baseline.days >= MIN_BASELINE_DAYS (7)` and both
  lnRMSSD and RHR exist (health.py:1262). This is correct and preserved.

## Finding 1 — Baseline horizon is unbounded (primary finding)

`Baseline.from_daily` (health.py:1189) computes mean/stdev over **every**
supplied day. `ROLLING_BASELINE_DAYS = 28` (health.py:100, commented "Canonical
WHOOP rolling baseline window (0x1099623a0)") is **defined but never applied**.
`report.baseline_from_file` (report.py:249) passes the full history.

Empirical proof (40-day rising series): `from_daily` mean uses all 40 days
(4.195); a 28-day cap gives 4.255; a 7-day cap gives 4.360. The lab's
`BASELINE_HORIZONS = ("all","28","7")` reproduces this per night, and
`investigate_baseline_window` quantifies the per-night drift: on the example
history the unbounded mean matches `Baseline.from_daily` exactly
(`unbounded_matches_from_daily=True`) and drifts up to 0.0086 lnRMSSD from the
7-day mean. **This is an evidence-backed, reproducible behaviour, not a tuning
request.** Any change to apply a rolling window would be a production Recovery
change and requires owner approval plus before/after replay (guardrails 1, 2, 5).

## Finding 2 — The ~20pp Recovery gap is NOT in the HRV/RHR components (key)

For the one genuine reference night (2026-11-24, WHOOP recovery 61%), the lab's
`attribute_recovery_error` recomputes reference HRV/RHR components through the
same production logistic:

| component | production | reference-derived | weighted contribution |
|---|---|---|---|
| HRV  | 82.0 | 82.2 | -0.162 |
| RHR  | 85.9 | 85.9 | +0.004 |
| sleep| 79.0 | (no genuine ref) | n/a |

Dominant driver = `hrv`, but its contribution is tiny (-0.16pp). **The HRV and
RHR components already agree with WHOOP's own reference HRV (29 ms) and RHR
(77 bpm).** The 20.9pp gap therefore cannot be explained by HRV or RHR input
error; it must arise from (a) the sleep component / its weight, (b) the baseline
mean the reference night is scored against, or (c) WHOOP's proprietary
combination that is not a weighted mean of these three logistics. This narrows
the "next objective" investigation to the sleep term and the baseline, not HRV.

## Finding 3 — Only one genuine reference night; accuracy not broadly establishable

Only one committed WHOOP reference recovery value exists in the repo
(`docs/research/SLEEP_PARITY_MATRIX_2026-11-24.csv`: recovery 61%, HRV 29 ms,
RHR 77 bpm). `research-inputs/` is gitignored and absent. The lab therefore
reports `accuracy_established` only over aligned nights and marks all synthetic
nights `reference_available=false`. **No parity claim is made beyond the single
night.** Confirming Finding 2 across more nights requires the data in "Remaining
data requirements" below.

## Finding 4 — RR quality is available but not gating (correct, preserved)

`metrics.hrv_extended_diagnostics` exposes raw/accepted-NN counts, rejection
reasons, RR coverage ratio and observation-only ACF1 without modifying
production HRV. The lab surfaces these per night so a low score can be
attributed to signal quality. Production HRV/RR filtering is unchanged.

## Finding 4 — Patent-inspired overnight HRV windows are shadow-only

The lab scores four windows via the existing `hrv_research.run_all_candidates`
(production longest-deep, pooled SWS, temporally distributed SWS, stage-
independent quiet pooled) and the late-night/SWS weighted estimator
(`research_overnight_weighting.estimate_weighted_night`). All are labelled
`validated=false`. Existing sensitivity tests already show the production
single-longest-run estimator is fragile to 1-second duration/stage changes
(`tests/test_hrv_research.py`); the pooled estimators are stable. This is
evidence for a future candidate, **not** a production change.

## Guardrail compliance

- No production formula changed; `whoop/health.py` and `whoop/metrics.py` are
  in `shared_review_paths` and were only imported read-only.
- No protected regression test modified; new test file is additive.
- No freeze manifest / guard edit.
- Deterministic: identical spec → identical report.
- Missing stays missing; no fabricated reference or measurements.

## Reproduction

```
python -m unittest tests.test_recovery_parity_lab -v
python tools/recovery_parity_report.py \
  --spec docs/research/recovery_parity_example_spec.json \
  --output-md docs/research/RECOVERY_PARITY_REPORT_2026-12-01.md \
  --output-json docs/research/recovery_parity_report_2026-12-01.json
```

## Next objective — why STRAP Recovery differs by ~19–21pp

Evidence so far (Finding 2) rules out HRV and RHR input error as the cause for
the one genuine night. The remaining hypotheses, in priority order, are:

1. **Sleep term.** Production scores sleep as `100*min(sleep_h/need,1)` (or a
   supplied sleep performance). WHOOP's recovery uses sleep need/consistency/
   debt differently. Test: recompute the reference night with the sleep
   component removed and with alternative sleep-need assumptions; see how much
   of the 20.9pp closes.
2. **Baseline mean.** The reference night is scored against a 14-day mean built
   from STRAP's own lnRMSSD/RHR history, not WHOOP's baseline. A different
   baseline mean shifts both components. Test: solve for the baseline mean that
   reproduces WHOOP 61% and compare it to the observed STRAP baseline.
3. **Combination rule.** WHOOP's recovery is proprietary and may not be a
   weighted mean of three logistics. Test: fit a monotone combination on the
   single night is underdetermined; requires more nights.

A separately reviewed, evidence-backed production improvement must wait for
more genuine reference nights (below) and owner approval; this lab makes no
production change.

## Remaining data requirements

To move from a single-night finding to a validated production proposal, the
following user-authorized, genuine WHOOP data is required (place in the
gitignored `research-inputs/` or pass via the report spec; never commit
private captures):

- WHOOP `physiological_cycles.csv` for >= 14 consecutive nights (per-cycle
  recovery %, HRV ms, RHR bpm, sleep/strain).
- WHOOP `sleeps.csv` for the same nights (sleep performance, need, stages).
- The matching STRAP V18 sensor exports (or `history.sqlite`) for the same
  nights so per-night lnRMSSD/RHR/sleep can be recomputed read-only.
- A documented WHOOP baseline window (the 28-day constant is a hypothesis from
  Ghidra `0x1099623a0`; confirm against reference behaviour).

Without these, Finding 2 remains a single-night observation and no accuracy
claim is made.

## Coordination / merge posture

Branch `research/recovery-parity-lab-20261201` off `origin/main` (`2289797e`).
Additive only. Do **not** merge without latest-head CI (protocol matrix + native
iOS/IPA + algorithm regression guard) and explicit owner approval. No duplicate
PR opened; existing recovery/baseline branches reviewed for overlap
(`fix/dated-recovery-baseline-and-diagnostics`,
`feat/recovery-engine-v2-respiration-debt-provenance-20261126`,
`test/recovery-respiration-parity-20261126`) — this lab is measurement-only and
does not alter their production targets.