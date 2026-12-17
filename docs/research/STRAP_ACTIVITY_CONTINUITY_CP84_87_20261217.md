# STRAP independent activity continuity and ambiguity audit — CP84–87
2026-12-17. Continuation of CP80–83 in PR #658, whose research branch is currently reported non-mergeable. Separate research-only branch based on main so the new findings do not depend on that existing PR's integration. Previous checkpoint headings and targeted gap, transition and tie references reviewed; CP68 concerns sparse step-rate input, CP69–70 motion provenance, CP74–79 qualified sensor fusion. These new tests concern the later activity state machine and final sport decision.

Source scope: Python `whoop/continuous_activity_intelligence.py` blob c4907ebaee2eac5fbdadcf2119abca75a29581b7; native `ios/Strap/Analysis/ContinuousActivityIntelligence.swift` blob da589bd63f3b12993b937a7e8ac854bfd22a4053. Python executed locally; Swift inspected statically only. Reproducer `tools/research/strap_activity_continuity_cp84.py`, commit 1ef4b81243687366661f807ccc2032844d90f509. This does not exercise proprietary software, access private services, recover original sport ID or change production logic.

## CP84 — archive timestamp discontinuities are an observed acquisition concern

Reused the same previously CRC-verified historical diagnostic SQLite archive as CP80. Extracted only the root database with CRC verification, opened immutable/read-only, queried aggregate differences of consecutive history_sample.unix values ordered by Unix second, and removed temporary extracted DB. No raw wearer values or timestamps shared.

| Consecutive timestamp delta | Count |
|---|---:|
| All pairs | 1,577,645 |
| >1 s | 142 |
| >30 s | 58 |
| >90 s | 45 |
| >300 s | 41 |
| >3600 s | 29 |

Maximum timestamp delta 72,500 seconds. Delta is not missing-seconds count (missing seconds between consecutive samples are delta minus one). This establishes that timestamp discontinuities aren't merely hypothetical in this snapshot. It does NOT establish what the wearer was doing in any gap, whether gaps overlap a workout, or an actual false positive. R19/R25 still have no qualified retained examples here (CP80); absence cannot be replaced with a synthetic sensor value or interpreted as rest. No fresh R19/R25 body or classifier input qualification.

## CP85 — missing intervals can become uninterrupted workouts

Python builds windows only when enough observed rows exist (approximately lines 318–348). No inactive window is generated for a long entirely missing interval. Later confirmation uses elapsed span, not actual observed active duration, and the pause counter only accounts for evaluated rest/unknown windows. Swift lines 306–329 and 413–465 have analogous logic; no native execution claimed.

Executed the original Python detector without scorer replacement for 15 synthetic conditions: four fully worn blocks of 30/60/120 seconds, each separated by 0/30/90/300/3600 missing seconds. Motion, HR, and per-observed-second R21 are otherwise identical. All 15 conditions emit one indoor_cycling shadow session, confidence 0.99, paused_seconds=0. Selected results:

| Observed motion | Missing seconds per gap | Emitted span | Split-at-long-gap ablation |
|---:|---:|---:|---|
| 120 s (4 x 30 s) | 0 | 120 s | 1 x 120 s |
| 120 s | 300 | 1020 s | none |
| 120 s | 3600 | 10920 s | none |
| 480 s (4 x 120 s) | 0 | 480 s | 1 x 480 s |
| 480 s | 300 | 1380 s | 4 x 120 s |
| 480 s | 3600 | 11280 s | 4 x 120 s |

The 90-second illustrative split ablation uses the existing default max_pause_s as a research-only cutoff; no new production threshold selected. Shorter gaps remain a separate unknown-support concern. Segmentation loses across-gap history context, so it is not a complete fix. Require bounded missingness, observed eligible support and actual time accounting in onset, pause/end and continuity before any promotion. Do not fabricate sensor readings during gaps or assume individual blocks represent real cycling.

## CP86 — stability of activity is distinct from stability of sport transition

Current Python pending_shift appends every label differing from the original dominant label and confirms after sufficient elapsed span, without requiring a single candidate label to remain stable. Swift pendingShift branch has the same structure. Tested isolated scorer seam (synthetic scored windows, not actual feature classification) over 480 contiguous worn seconds with 31 scored windows. Labels A=indoor cycling for the first 12 windows; then either stable B=elliptical or alternating B/C=elliptical/rowing. Both produce exactly the same two session outputs: A offsets 0..194, B offsets 195..479, both confidence 0.95. The alternating case did not establish persistent B-specific evidence; treating it as a settled transition is not warranted. Label confidence is not calibrated probability.

Candidate invariant: maintain per-candidate evidence, clear/reconcile inconsistent candidate shifts, and distinguish generic continuing activity from a confirmed named sport. Test real brief transitions, same-sport pause/resume, alternating ambiguities and fully stable transitions. No implementation changed.

## CP87 — equally supported sports produce process-dependent final naming

Python flush uses `max(set(kinds), key=kinds.count)`, which lacks an explicit tie policy. Swift uses a Dictionary grouping max by count without a secondary evidence key; its exact runtime behavior is not measured here. Executed an isolated scorer seam with 465 contiguous worn seconds, 30 scored windows (15 indoor cycling, 15 elliptical), both confidence 0.95; arranged final label to drain the pending buffer without a sustained transition. Same input and same source, only PYTHONHASHSEED varied 1..8. Seven runs returned indoor_cycling, seed 2 returned elliptical. All returned identical bounds 0..464 and confidence 0.95. No claim of a device-observed label change; both sport sublabels remain shadow-only. A final label should require a stable rejection/margin policy with deterministic tie handling and preserved uncertainty, rather than using set/dictionary iteration order. Test cross-process, cross-language parity and replay determinism.

## Verification and boundaries
Ran all 15 gap pairs (original + segmentation ablation), 2 transition seam cases, 8 separate hash-seed processes, and Python syntax compilation of the reproducer. Not a native build or real accuracy benchmark. No source algorithms, historical rows, BLE, Sleep, Recovery, Strain, HRV, Respiratory Rate, Temperature, Calories or production promotion gates changed. Existing user-facing generic activity gate still applies. CP80–83 remain in earlier PR #658. This is local STRAP timing/acceptance evidence only; exact WHOOP cloud model, sport producer and fresh R19/R25 acquisition remain unverified.
