# V14 frozen uLift generalization benchmark

Pinned public Git tree fd2ba9eedadae5566a1c657309fe4216dc022ee2: 158 whole-session CSVs, 35 participants, 441742679 bytes. Original V12/V13 ten participants remain exactly as before. External cohort is the first whole session of the next ten lexicographically sorted unseen participants; --all-unseen selects all 125 sessions of all 25 unseen participants. No raw samples or demographic data committed.

The original CNN, train-only normalization, calibration and V13 policy are replayed; the selected 0.94/0.94, 3/2 policy and original baseline threshold must reproduce exactly before external inference. External subjects never enter fitting or selection. Reports both fixed policies, exercise-class counts, abstention, event timing and rest errors; receipt time is not acquisition time. No production or physiological changes.

Run: `node tools/benchmark_activity_gym_fresh.cjs DATA_ROOT` (ten new participants), or add `--all-unseen`. Every source file's Git blob hash must match. Three synthetic checks executed against source in the connector JS runtime. Real-data results pending; full 158-session analysis is not yet executed. Keep draft.
