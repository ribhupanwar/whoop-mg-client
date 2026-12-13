# Proposed AGENTS.md policy alignment (review only)

This is a non-operative proposal for explicit owner and guard-policy review. It does not replace AGENTS.md, change protected instructions, authorize algorithm changes, or alter CI enforcement. The existing guard remains authoritative. Any future active policy change must go through the required owner review process.

## Proposed wording from PR #499

# STRAP engineering instructions

Read `docs/ALGORITHM_FREEZE.md` before changing the app. It defines the current policy, Controlled Algorithm Evolution (owner directive 2026-11-29), which replaced the earlier hard freeze and pinned-baseline wording. No algorithm is permanently frozen, but the safeguards below stay mandatory.

HRV, RHR, RR filtering, Recovery and historical step algorithms remain protected. Change them only through Controlled Algorithm Evolution: evidence first, before/after replay on retained captures, behavioral parity on protected regression tests, versioned inputs, preserved history and ordinary human review. Do not tune, port, replace, reroute or weaken protected logic/tests without explicit owner approval for a reproducible defect. Sleep detection, staging, lifecycle and persistence are eligible for evidence-based changes with ordinary review, retained-history replay and regression tests.

Automatic tracking must continue normally. Shared decoder, archive, cache and lifecycle changes must preserve protected results and receive regression review. Continue independent feature work; do not change working metrics to improve superficial parity. Never invent measurements; missing data stays missing. Do not commit private captures or personal golden results. Run all protocol and native iOS/IPA checks. Do not modify the freeze manifest or guard to make routine CI pass.

