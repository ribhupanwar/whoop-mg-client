# STRAP Algorithm Evolution and Regression Guard

Owner directive: 2026-11-29. STRAP transitions from Hard Algorithm Freeze to Controlled Algorithm Evolution. No algorithm is permanently frozen. Every algorithm remains open to measurable, evidence-based improvement.

## Scope

All metrics are eligible for evidence-based improvement:

- Sleep detection, staging, lifecycle, persistence, performance
- Stress Monitor (Stress Engine V2)
- HRV and RHR
- Recovery
- Respiratory rate
- SpO₂ and skin temperature
- Strain and calories
- Steps and activity detection
- VO₂max and Healthspan
- Sleep need and consistency
- Physiological-cycle management

## Guardrails (mandatory for every change)

1. **Evidence first.** Every change must be backed by retained sensor captures, Atria reference comparisons, WHOOP patent evidence, peer-reviewed science, or Ghidra/OpenStrap/NOOP research. No change "to improve superficial parity" without data.
2. **Before/after validation.** Run all six protocol matrix jobs, native iOS build-test-ipa, applicable watchOS checks, and algorithm-freeze CI. Report real replay metrics against retained captures and earlier correct nights.
3. **No fabricated measurements.** Never invent ADC-to-SpO₂ coefficients, RR intervals, motion, or unvalidated calibration coefficients. Missing data shows as missing, never zero.
4. **Preserve history.** Historical records, manual corrections, and previously validated results must survive algorithm upgrades. Versioned inputs and durable checkpoints are required.
5. **No silent replacement.** Never silently replace a protected algorithm or modify a freeze/guard manifest to bypass CI. Changes go through ordinary review with before/after evidence.
6. **Algorithm versioning.** Every scoring algorithm carries a versioned input fingerprint. Changed inputs invalidate affected checkpoints; unchanged completed work is reused.
7. **Rollback support.** Each published score carries data provenance (source, timestamp, confidence, quality gates) so a regression can be rolled back without losing the underlying raw archive.
8. **Shared-path review.** Shared decoder, archive, cache, BLE, and persistence changes require explicit regression review when they can affect protected metrics.
9. **CI stays enabled.** Do not disable CI, delete tests, bypass required checks, or weaken branch protection to merge changes.

## What is no longer pinned

- Source-code hash restrictions in `docs/algorithm-freeze.json` are removed.
- No algorithm has a permanent commit hash pin.
- Sleep, stress, HRV, RHR, Recovery, respiration, SpO₂, temperature, strain, calories, steps, VO₂max, Healthspan, and all derived scores are open to improvement under this guard.

## CI: Algorithm Regression Guard

Replace the algorithm-freeze workflow with an Algorithm Regression Guard that:

- Checks behavioral parity (not source hashes) on protected regression tests.
- Requires before/after comparison using real retained sensor captures.
- Reports exact PR numbers and CI status in the merge gate.
- Requires non-draft, conflict-free, exact-head green PRs under owner authorization.

## Enforcement

Review-sensitive changes and newly introduced paths require human review. Require the Algorithm Regression Guard check in GitHub branch protection/rulesets. Restrict bypasses and require owner review for approved exceptions. Administrators can still override or edit CI. The policy starts when this PR merges.
