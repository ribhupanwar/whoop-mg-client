# What the Rocky2 score controls in a Maverick R18 record

15 December 2026 · PR #641 · Offline firmware and wire analysis

## Finding

The Maverick 50.41.1.0 reference contains a small neural network in a software pedometer path. Its **one scalar output helps select which of two step increments to accumulate**. A separate configuration flag selects whether R18 carries that software total as its primary count. The gait byte and cadence period still come from the motion sensor in both layouts.

These are three separate decisions. The model's training label is unknown. This trace does not establish which component chooses the sport for an entire workout. The [motion sensor's gait codes](WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md) and the [initial sport ID in a detected submission](WHOOP_IOS_DETECTED_AND_USER_ACTIVITY_SUBMISSIONS_20261215.md) belong to different data structures.

## How to read the packet

All locations are zero-based. R18 here is a 112-byte inner record beginning with 0x2F, 0x12. The writer addresses the outer frame, so subtract eight from its stores. The table describes the two branches of that specific writer.

| Inner bytes | Marker 0x00 | Marker 0x10 |
| --- | --- | --- |
| 49–50 | Hardware total | Software total |
| 51–52 | Sensor period, zero-extended | Same |
| 53–54 | Cleared | Hardware total, possibly zero |
| 55 | Sensor gait code 0, 1 or 2, with 255 on the invalid path | Same |
| 56 | 0 | 16 |

A zero alternate total does not identify the source. Look at byte 56 first. Do not add the counters, subtract different sources across a transition, or turn a configuration marker into a sport label. A different marker or a nonzero alternate with 0x00 remains unresolved. This agrees with the source separation already used for diagnostics in [V18Record.swift](../../ios/Strap/Protocol/V18Record.swift).

## Trace through the reference

Locations below are file offsets in the expanded image. The [offline verifier](../../tools/research/verify_maverick_step_selector.py) uses the existing size, SHA-256, CRC and decompression checks. It resolves selected direct calls, branch tails, literal addresses, registers and store widths. The instruction checks support the manual reading below. They do not execute the code or establish that any branch ran on a particular band.

### 1. Configuration

- At 0x6879e the signal processing setup passes index 22 to 0x68580. The helper looks it up at 0x7aab0. The 40-byte table starts at 0x167100. Entry 22 at 0x167470 reads `enable_rocky2`.
- The extracted configuration value at 0x685fe selects separate cases for 1, 2 and 0. Case 0 uses the byte jump table at 0x68618. Index 22 lands at 0x68674, returning false. This fallback does not reveal the stored setting on a device.
- At 0x687a4 the getter result goes to slot 15 of the structure passed at 0x584fc and 0x5b2d2. That byte and the load at 0x58a9a resolve to the same address. The latter is copied into processed offset 1108. The transition from disabled to enabled invokes initialization at 0x73024.
- The iOS 5.83.0 main executable also contains `rocky-steps-data-export` at 0x9e7d8d0, HealthKit sync diagnostics at 0x9e0e0b0 and 0x9e0e5c0, and separate HR and data collection names. These strings provide context only. A shared name does not prove the application sets firmware flag 22 or consumes this score.

### 2. Inputs and scalar output

- At 0x591e6–0x592a0 three signed halfword streams are converted to floats, scaled by 1/4096 and written in three 400-byte lanes. The loop fills 100 slots per lane. Its source index can stop advancing before the end. This does not guarantee 100 distinct fresh samples. At 0x73050–0x73062 the wrapper uses the corresponding offsets 3608, 4008 and 4408 from the signal buffer.
- At 0x73628–0x73650 three groups of 15 values fill 45 floats. Three squared-sum accumulators occupy offsets 180, 184 and 188. The last three words at 192, 196 and 200 come from another table. This accounts for the 204-byte input. The precise meaning of all 51 features needs separate evidence.
- At 0x73950–0x73990 the linked layer dimensions are **51 → 32 → 32 → 1**. The loop at 0x738d0 uses a dot product at 0x67ea8 and bias addition. The intermediate path at 0x738b2 clamps negative values to zero. The terminal path loads a single float and branches to 0x7384a. The verifier reads geometry without exporting any learned parameters.
- At 0x736e8 a mode bit selects between a cached score and an update. On the update path an energy check can substitute zero before smoothing instead of evaluating the network at 0x737e2. Smoothing gives the prior score a weight of approximately 0.70. A record alone cannot demonstrate fresh inference.

### 3. Counter selection

Both calls to 0x7347c use the same three lanes with separate state at offsets 24 and 644. Initialization supplies parameters 2 and 12. The helper counts events from 0x73204. A qualifying latch transition from clear to set also adds the stored parameter minus one at 0x7349c–0x734c0. This can batch increments. A large one-second increase cannot by itself identify which branch ran or how many physical footfalls happened in that second.

At 0x736ee–0x7370e the code reads the shared total, compares the threshold against the score and adds one of the two increments. For finite scores strictly above the stored float near 0.24 it uses the first result. Equality and lower scores use the second. It truncates to 16 bits, writes state offset 1268 and returns that total. The wrapper stores the halfword at 0x73066. Early exits can skip this store, and the caller at 0x58aba still reads the scratch location. The processed total at offset 1110 can therefore lack evidence of a fresh update.

A halfword-aligned BL and B.W scan found one candidate call each into 0x73030, 0x73608, 0x738d0 and 0x73950, and two into 0x7347c. The scan covers neither indirect dispatch nor other models.

### 4. Message and writer

The call at 0x476fa passes the processed buffer to 0x58dd8. Its pointer is forwarded at 0x59fde into 0x58690. The sender at 0x4790c–0x4791a places that buffer pointer at message offset 4 for type 7. The receiver compares against 7 at 0x4bbc0, reads message offset 4 and stores the pointer at context offset 260 at 0x4c418–0x4c41a. The R18 path loads that slot at 0x4c578. Stack arguments pass through 0x4fc48 to the writer at 0x4f294. This establishes compatible sender and receiver layouts, without observing live queue delivery.

The writer checks processed offset 1108 and conditionally reads 1110 at 0x4f33e–0x4f350. Its other branch at 0x4f48a clears the alternate and rejoins at the common period load. Both routes use the sensor source for the gait field at 0x4f36e. Neither writes the model score to that field.

## Replay and boundaries

The [wire replay](../../tools/research/replay_v18_step_sources.py) uses the existing Gen5 CRC reassembler. Only verified chunk-derived frames reach its observer. It compares 112-byte V18 records only. Explicit frame mirrors are ignored. The replay rejects incomplete members and reports occurrences per capture cohort. A member-level firmware label describes its capture context and cannot date every stored record. Repeated records can recur across transfers.

Only consecutive seconds with consecutive record indexes, a common source and a common route within one member are paired. Negative changes, including possible wraps, are excluded. Equal changes include pairs where neither total moved. The greater-than-six check simply compares an observed one-second change with the bound in [StepCounter.swift](../../ios/Strap/Analysis/StepCounter.swift). No discarded-step estimate is implied. A private replay found both layouts and unequal changes within software-primary runs. There are no independent workout labels in that comparison.

For a stricter check, the separate `by_closed_transfer_firmware` table accepts only rows between a decoded 40-byte HISTORY_START (0x31/1) and a 24-byte end (0x31/2) on the same route in one member. Any other 0x31 frame ends the pending span. An interrupted span cannot contribute to this table. The replay resets the comparison at each start, so pair counts can be lower than in the member view. This is structural bracketing, without validation of the end token or attribution to a particular wearer. The two tables overlap. Never add their results.

The decoded three-night export lacks the two auxiliary fields needed here. Use a raw diagnostics ZIP for this check. Keep owner inputs and private results outside the repository.

```sh
python -m tools.research.verify_maverick_step_selector "$REFERENCE_ZBIN"
python -m tools.research.verify_maverick_step_selector "$EXPANDED_IMAGE"
python -m tools.research.replay_v18_step_sources "$PRIVATE_RAW_ZIP"
python -m unittest discover -s tests -p 'test_maverick_step_selector.py'
python -m unittest discover -s tests -p 'test_v18_relationship_audit.py'
```

The installed 50.44.1.0 code has not been shown equivalent to the reference. A source-qualified session with known sports and matched automatic results would test the relationship to workout naming. This work changes no production reader, estimator, device configuration or historical total.
