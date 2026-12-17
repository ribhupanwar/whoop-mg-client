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


## CP88–90 — boundary ownership, terminal motion accounting and onset pause accounting (2026-12-17)

Continues CP84–87 on main Python blob c4907ebaee2eac5fbdadcf2119abca75a29581b7 and previously matched native blob da589bd63f3b12993b937a7e8ac854bfd22a4053. Checked the earlier CP25 one-to-one rep assignment and CP84–87 continuity/ambiguity research; this batch is about session boundaries and timing, not repetitions, model ranking or long-gap phantom continuity. Executed synthetic Python tests, no native runtime, no owner records modified, no vendor service access or new R19/R25 evidence.

Reproducer: `tools/research/strap_activity_boundary_cp88.py` commit 847e0501b2e83c193f61d5a31d4b40f5cd4e6d46 (CP84 reproducer is sibling dependency). Original algorithm executed unmodified in CP88/89; optional boundary comparison executes a single source-line replacement in an isolated module. CP90 uses a deliberate scorer seam.

### CP88 — one missing second breaks nonoverlap at an otherwise stable sport transition

Python _refine_boundaries looks up the exact timestamp last_emitted_end+1 in pos_map. If it is missing, the lower-bound index defaults to zero; backward refinement can cross a previously emitted end. Swift refineBoundaries has the analogous expression using posMap and nil coalescing. The bug is distinct from CP85 long gaps: even one absent sample at a boundary reopens already claimed time.

Executed a continuous synthetic 480-second worn sequence: fixed 180 seconds cycling-like motion (R21 RMS .10 g/20 deg/s, zero steps), then 300 seconds elliptical-like motion (.17 g/50 deg/s, step increments of two/second, common HR 110). All results from the actual existing Python window scorer and FSM, not injected labels. These are artificial evidence sequences, not independently verified physical sports. Removed only specific observed seconds around the existing emitted boundary.

| Removed synthetic seconds (offsets) | Existing overlap | Research-only lower-bound ablation overlap |
|---|---:|---:|
| None | 0 s | 0 s |
| 194 | 59 s | 0 s |
| 195 | 60 s | 0 s |
| 196 (negative control) | 0 s | 0 s |
| 195–199 | 60 s | 0 s |
| 195–209 | 30 s | 0 s |

With no omissions, intervals are [0,194] cycling and [195,479] elliptical. With offset 195 omitted, unchanged detector outputs [0,194] and [135,479]; isolated ordered lower-bound lookup yields [0,194] and [196,479]. The internally reported second-session latency changes from 120 to 59 seconds, an interval-ownership correction, not measured faster live notification. 4/6 original cases overlap; all six ablation cases are disjoint. The ablation intentionally materializes a timestamp list and does not handle every no-valid-remaining-sample edge; it is not a memory-safe production patch. A production fix should use an efficient binary search on the existing sorted timeline, reject empty/clipped ranges, and verify replay/Swift parity. No claim that persisted activity merge necessarily exposes the exact overlapping sessions to a user.

### CP89 — secondary motion can fall out of all emitted sessions at terminal acceptance

Existing FSM holds a differing label in pending_shift until confirmed. On confirmation, flush of the old activity and later independent minimum duration acceptance can leave motion unrepresented, and end-of-input flush does not add an unconfirmed pending shift. This is separate from CP86 unstable sport voting. Using the actual same synthetic first 180 seconds and varying the terminal elliptical-like motion span:

| Terminal motion duration | Seconds after final emitted end |
|---:|---:|
| 15 | 15 |
| 30 | 15 |
| 45 | 30 |
| 60 | 45 |
| 75 | 60 |
| 90 | 75 |
| 105 | 90 |
| 120 | 105 |
| 150 | 0 |

For the 120-second terminal bout, only [0,194] is emitted on a 300-second timeline; at 150 seconds an additional [195,329] session is emitted. This reflects actual local acceptance and refined interval duration, not a demonstration of a correctly labeled missed real workout. Short secondary named bouts may intentionally be rejected. However, generic activity support and named-sport eligibility must be separately accounted for; a rejected name should not silently become evidence of rest. Preserve an uncertain terminal interval in research outputs, measure coverage and abstention, and test complete sessions vs truncated captures. Do not reduce the minimum-duration gate merely to increase detection counts.

### CP90 — pre-confirmation inactivity is included in session but not pause accounting

Python admits one inactive window into onset_buf, resets onset_miss on activity, and copies onset_buf into active when onset confirmation succeeds. bridged_pause_seconds is incremented only on resumption after already-confirmed active state. Swift has the analogous onsetBuf and bridgedPauseSeconds path. Thus identical amounts of classified inactivity get different pause accounting solely by position relative to confirmation.

Executed ten isolated scorer seam cases, 300 contiguous worn seconds, all synthetic scores .95 and an otherwise cycling sequence. Each window begins 15 seconds after the previous one. The seam labels selected windows stationary_rest or unknown; it does not constitute measured physical resting time.

| Inactive window starts (indices) | Count of inactive windows | Reported paused seconds |
|---|---:|---:|
| 1 | 1 | 0 |
| 5 | 1 | 15 |
| 1,3 | 2 | 0 |
| 5,7 | 2 | 30 |
| 1,3,5,7 | 4 | 30 |

Results are identical for the two inactive label types; no emitted interval bounds change (0..299). Unknown is not demonstrated rest, and averaging overlapping windows is not exact second-level support. Recommend distinct observed rest, ambiguity and missingness accounting with explicit overlap-aware duration semantics; verify pre-confirm and post-confirm rules rather than indiscriminately counting all unqualified time as pause. No production acceptance change.

### Verification
6 original boundary conditions plus 6 isolated lower-bound ablations; 9 original terminal length cases; 10 pause seam cases; reproducer syntax compiled successfully. This is synthetic/local, not device accuracy or native validation. No physiological algorithms, BLE, history persistence or user-facing shadow gates touched. Original WHOOP goal remains unresolved, including qualified R19/R25 body evidence and actual private cloud feature selection; nothing in this batch demonstrates WHOOP uses these local rules.


## CP91–93 — bounded archived-data replay of missing-interval and boundary candidates (2026-12-17)

CP84 documented real timestamp discontinuities, CP85 reproduced gap crossing on synthetic input, CP88 isolated a synthetic boundary-overlap failure. This batch adds actual stored STRAP samples with label-blind gap selection and contiguous negative controls. It does not claim that any originally stored user-facing workout was erroneous or that a physical workout did or did not occur in a missing interval. The original WHOOP backend classifier/R19/R25 producer remains unresolved.

Sources: same pinned Python detector c4907ebaee2eac5fbdadcf2119abca75a29581b7, records 1174cdc70f6167d472295e5088cb43f2fb4101a4, firmware telemetry f51d941e0860970afdbbd851bbcdbd115df3e94d. Used existing own-code `hydrate_v18_payload` from revision_verification.py blob 748862c11db6737a72a0de271b412fec28245d72. In this partial checkout, extracted only that function and its four exact helpers by Python AST to avoid unavailable unrelated imports, not a new decoder or guessed sensor layout. Reproducer in full checkout: `tools/research/strap_gap_replay_cp91.py` commit d62d49211d47c3638912ea237487c04c77712589; Python syntax compilation passed.

### CP91 — actual archive replay reproduces crossing unobserved intervals

Reused the CP80/84 historical owner diagnostic ZIP locally, CRC-verified root history.sqlite, no journal sidecars. Queried immutable SQLite read-only and discarded temporary extracted database. Selected every one of the 45 adjacent timestamp deltas >90 seconds, at most 900 seconds of history on either side (including the adjacent boundary observations). 71,846/71,846 row occurrences hydrated; no auxiliary diagnostic bytes present among those occurrences. Max 1,800 rows in a gap replay case; overlapping neighborhoods may repeat observations, so counts are sample occurrences rather than unique measurements. V18-only replay, default detector resting HR, no R21/R22 summary hydration, no historical labels/actual start-stop truth. No owner readings, dates, equipment IDs, individual session details or raw data committed.

| Gap-centered replay measure | Original detector |
|---|---:|
| Cases | 45 |
| Cases with emitted sessions | 29 |
| Session occurrences | 42 |
| Cases where session spans the target missing interval | 18 |
| Cases with overlapping emitted session intervals | 0 |

A crossing means an emitted interval begins no later than the last observed timestamp on the left and ends no earlier than the first observed timestamp on the right. This is evidence that the current independent detector can cross an unobserved interval on actual archived sample input, not a physical false-positive rate. For the 18 crossing cases, the target missing duration sums to 198,655 seconds across distinct selected gaps. This is **not** an amount of known wrongly credited exercise or a real historical workout-duration total: the replay uses intentionally bounded neighborhoods and an independent detector with missing motion channels.

### CP92 — apply both previously isolated research candidates

First rerun each gap case with independent chunks separated where missing seconds (timestamp delta minus one) exceed existing default max-pause 90s. Second run isolated CP88 lower-bound ablation using bisect_right with key on sorted samples, avoiding a separate timestamp-list allocation. Finally combine the two. The lower-bound ablation is source-guarded and in-memory only, not a production solution for every clipped/empty range.

| Measure | Original | Gap splitting | Combined |
|---|---:|---:|---:|
| Target gap-crossing cases | 18 | 0 | 0 |
| Emitted session occurrences | 42 | 35 | 35 |
| Changed case output (intervals and sport labels) | — | 21 | 21 |
| Overlap cases | 0 | — | 0 |

The gap-only comparison had 23 nonempty cases (vs 29 baseline). The separate lower-bound-only ablation changed zero cases and found no overlaps in this sample; CP88's synthetic overlap was not reproduced here. Gap splitting intentionally resets the detector and its HR context at chunk boundaries; it may fragment a real workout or change acceptance for other reasons. No thresholds were calibrated on this archive and no claim about precision/recall is possible without independent physical annotations. Missingness remains unknown rather than rest.

### CP93 — contiguous archive controls, not an accuracy benchmark

Identified 821 nonoverlapping 1,800-second tiles in contiguous timestamp runs. Selected 45 evenly spaced tile ranks across the archive before classifying (no selection by labels or sport). All 45 controls retained 1,800 hydrated rows with strictly contiguous timestamps. Original and combined research candidate both returned eight session occurrences; zero differences in start/end/sport signature, zero overlap cases. This is a bounded equivalence check on this archive, not universal parity, cross-process determinism or physically correct sport classification. Controls may overlap selected gap neighborhoods; they are not an independent subject/test set.

This batch provides actual evidence that gap accounting is worth prioritizing ahead of model tuning. Before production promotion, need tests of complete native device windows, labeled physical workouts across BLE outages, separate observed motion/known rest/unknown time and bounded causal context preservation. Preserve raw evidence, do not invent data for R19/R25, and do not send data to vendor services. No native execution, production patch, protected physiology, BLE or historical persistence changes. PR #663 is the research vehicle; this work did not recover a vendor classifier or its signals beyond prior public/archived evidence.


## CP94–96 — state-only versus segment-qualified gap reset (2026-12-17)

Continues CP91–93 on the same pinned local STRAP source and historical owner archive. This batch isolates why chunk-level replay may change activity acceptance after acquisition gaps. Research-only in-process variants, no modification of production algorithms. Reproducer: `tools/research/strap_state_reset_cp94.py` commit eb1a3a8bf5e4504abde725bbe45c0d0df2ca3daa, importing CP84 and CP91 scripts in full checkout. Partial scratch locally aliases the same five pinned hydration functions as CP91. Compiled reproducer; tested exact default max_pause_s=90, with a 30-second window and 15-second stride. The cutoff is an existing default used illustratively, not tuned on owner data.

### CP94 — reset continuity at raw missing interval, not scoring-window absence

Compare chunk re-invocation with a state-only ablation in the original detector. Preserve the existing scoring grid, rolling HR baseline and all score calculations. At each raw sample discontinuity exceeding max_pause_s missing seconds (delta minus one), the FSM flushes its prior active state and clears onset state before processing eligible windows in the next segment. Both variants also have CP88's ordered boundary lower bound. Use indices/ordered rows without duplicating a full timestamp list, but still allocate gap anchors proportional to observed discontinuities. This is not production memory profiling. A cutoff smaller than the window width can create a window spanning a gap; not covered by this test and requires explicit design/test coverage for configurable values.

15 synthetic conditions from CP85: three observed block lengths x five gap lengths, four blocks each, worn motion/HR unchanged. For the six conditions with 300/3600 missing seconds, both variants remove all long-gap bridges (original six crossing sessions). For the nine shorter/no-gap conditions, the tested signatures remain unchanged. However, state-only reset at four 120-second blocks separated by 300 seconds produces **one** independent session instead of four when each block is independently processed. That is a counterexample to adopting FSM-only reset as a complete correction.

### CP95 — segment-qualified HR context, not stale earlier activity context

Instrumented synthetic fixture only: state-only reset's effective HR baseline at each of four block starts is [62,86,86,86], because earlier high-HR blocks remain in the existing trailing-baseline calculation, clamped at 86. Segment-context variant sets the rolling history's eligible lower bounds at each raw gap boundary and clears the latched baseline/last evidence state there; scoring grid otherwise unchanged. In the same fixture its synthetic baseline values are [62,62,62,62] and emitted count becomes four. This demonstrates sensitivity to baseline context admission, not physical validation of HR dynamics or a reason to tune configured resting HR. It does not fix the separately documented wear-eligibility flaws (CP77–79).

| Synthetic block length, gap | Original emitted count | State-only reset | Segment context |
|---|---:|---:|---:|
| 4 x 30 s, 300 s | 1 | 0 | 0 |
| 4 x 60 s, 300 s | 1 | 0 | 0 |
| 4 x 120 s, 300 s | 1 | 1 | 4 |
| 4 x 120 s, 3600 s | 1 | 4 | 4 |

All ablation sessions in the long-gap cases do not span their missing intervals. Both segment-aware candidates retain existing short-gap decisions; the latter are still a missingness issue, not proven good. Do not change physiology baseline calculation: this experiment changes only the independent continuous activity detector's contextual input eligibility at discontinuities.

### CP96 — actual bounded replay against previous candidate

Same 45 gap neighborhoods and 45 label-blind contiguous controls as CP91–93. Same archive CRC/immutable extraction, V18-only, 71,846 hydrated row occurrences and bounded 1,800 rows/case; no individual timestamps, sensor measurements or sessions shared. 

| Gap-centered replay metric | Original | Chunk split + lower bound | State-only reset + lower bound | Segment-context reset + lower bound |
|---|---:|---:|---:|---:|
| Target gap-crossing cases | 18 | 0 | 0 | 0 |
| Session occurrences | 42 | 35 | 35 | 35 |
| Nonempty cases | 29 | 23 | 23 | 23 |
| Overlap cases | 0 | 0 | 0 | 0 |
| Cases changed vs original signature | 0 | 21 | 20 | 21 |
| Cases differing from chunk split | — | 0 | 1 | 0 |

45 contiguous controls: all variants tested (original, state-only and segment-context) emit 8 session occurrences, zero changed start/end/sport signatures vs baseline. This is repeatable archive evidence and an ablation comparison, not independent labeled exercise accuracy. Chunk split resets its stride; segment-context preserves global scoring phase, which may differ on other inputs. No claim of universal equivalence. No native execution or proof of Jetsam improvement. Historical dataset lacks independently annotated true sport/intervals, and this replay omits R21/R22. 

### Implementation handoff gate

Separate implementation PR from current main: reproduce CP85/88/91/94–96, qualified segment context and safe lower-bound nonoverlap in Python and Swift; keep sport labels shadow-only. Check configurable gap thresholds including less than window width, boundary/empty intervals, stride phase, missing/unknown vs rest, overlap, legitimate resumed motion, provenance/step and HR context, and actual continuous labeled replay with unchanged false-positive budget. CP86/87 ambiguity/tie and CP89/90 terminal/pause need separate evidence-backed seams; do not conflate as a single threshold tune. Run native macOS CI/XCTests and algorithm freeze check. Exact WHOOP cloud sport-ID and R19/R25 body evidence remain unresolved; no service access or proprietary model recovery attempted.
