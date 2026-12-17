# V165–V170 — stationary bias, variable-cycle geometry and resumed binary investigation

2026-12-15 IST. Research only. Code commit 667eb13454062b173496e8ee3e3efd3aaecdf478 adds tools/research_activity_stationary_trajectory_v170.cjs. All previous research retained.

## V165/V166 — causal stationary candidate and gyro bias

On 50/100 Hz streams, require a trailing contiguous 0.6-second window; acceleration mean near 1 g (0.025 g), per-sample norm within 0.035 g, vector deviation <=0.025 g, gyro mean norm <=3 deg/s and per-sample deviation <=0.6 deg/s with <=4 deg/s absolute norm. Estimate three-axis gyro offset only in candidate stillness, using a 0.01 per-window update; carry estimate forward, clear on a timestamp gap or source/session change. No future samples, no label inputs. Candidate stillness is not external ground truth and constant linear acceleration can masquerade as stillness; do not feed it into production as qualified orientation. V164 quaternion tracker preserved separately. No real temperature/bias calibration, drift/error bound or native MG validation. Thresholds are exploratory.

## V167/V168 — per-cycle orientation trajectory and DTW

Use contiguous oriented rows from a single epoch with unit quaternions. Construct 32 interpolated five-channel bins (vertical and horizontal acceleration, vertical and horizontal gyro divided by 180, unsigned relative quaternion angle divided by pi). Quaternion sign ambiguity handled. Relative wrist orientation is not a joint angle or displacement. Bounded DTW (default band 5, cost normalized by combined lengths), and rank per-label using nearest three distinct training participants; no model acceptance/calibration claim. Synthetic warped trajectory verifies banded matching can reduce mismatch; no physical variable-tempo repetition validation or shoulder/chest accuracy improvement claimed. Prior V158/V164 remain unchanged.

## V169 — continuous negative exposure metrics

Interval evaluator separates true workout time, known negative rest/other time, and unknown/uncovered time. Reports duration precision/recall, wholly negative predicted events per negative hour, mixed events separately and unscored predicted duration. Validates identity, time order and non-overlap; no credit for unscored regions. No new real recording or held-out evaluation. A synthetic metric fixture is not a real false-alarm rate.

## V170 — WHOOP binary access restored, exact scope of new evidence

Bridge v1.4.1 reports ready, Ghidra 12.2 ready, existing ARM64 job 95754227e5b446b58961e3202f3594c1 reused read-only without new extraction/full analysis. Tool reports 210741 indexed functions and SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Firmware project reports 1828 functions, base zero and SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Runtime mapping and manufacturer authenticity not verified.

Fresh Ghidra cross-reference queries:
- 0x1031ea3d8 has one direct unconditional call from 0x1031eac38 plus an imported data reference 0x10d2cfe6f. Decompilation completed (9562 characters); key index 10 invokes decodeIfPresent(Int64). Confirms prior V83 inbound codec independently; not producer inference. Warnings about removed unreachable blocks limit decompiler reliability.
- 0x1064872e8 has only one indexed imported DATA reference from 0x10d3024ed in this query. Mapped/initialized/executable but no indexed instruction or function; read-only lookup cannot reconstruct. This does not refute earlier raw instruction evidence or establish absence of indirect callers.
- 0x10729fce4 has one imported DATA reference from 0x10d313e11; not an executable producer edge.
- Fresh complete decompilation of ActivityDetectedModel body 0x107f4899c (3493 characters) includes keyed generic, String, Int, Bool and String decodes. This independently confirms detected-result decoding, not motion-to-ID computation.
- Fresh complete firmware decompilation 0x661dc (8633 characters, page SHA256 6d6ed97b27b493189bfe05dde6461273342a1ae6140b3a70ab3b1ae0555e611c) confirms 18 feature normalization, call to 0x667e0, raw 2/3 branch, 60-element history and four-bin smoothing. Prior V106–V110 evidence identifies fit detector; not a multi-sport model.
- Existing V62 resource audit log (3268 bytes; window SHA256 117cb85871e7423af5c05cf9cb4363183c16cdc42500aa44d7c7abdcc8f597b4) reports sports.json list of eight catalog objects and no classifier-named keys, workout-rawhr.csv 3035 finite numeric pairs with x/y header. Not inference provenance. No fresh resource bytes independently parsed.
- Further Ghidra reads at 0x107315328, 0x106489980, 0x10729ff48 returned tool execution errors; do not count them as analyzed. Retained alternate-inference report larger-window request failed; no complete new analysis of that log.
The original general sport-ID producer is not recovered. Prior V76–V90 result/route evidence still stands; prioritize distinct model-output producer and trace actual class output to an ID instead of expanding codecs. No vendor API call, BLE capture, proprietary weights or live band operation; bridge reports capture disabled. No claim of server-only inference.

## Validation and release

25 synthetic assertions executed on the exact serialized function definitions in isolated JavaScript, not full Node CLI or native CI. Reproduce: node tools/research_activity_stationary_trajectory_v170.cjs --selftest. No production BLE, Sleep, Recovery, Strain, HRV, calories or activity threshold modifications. No model activation, no merge, no proprietary binaries or user data committed. Real continuous negatives, physical MG ground truth, independent final cohort, calibration and original classifier still pending. Keep PR #640 draft.
