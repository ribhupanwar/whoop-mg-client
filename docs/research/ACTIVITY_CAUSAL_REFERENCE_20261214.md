# Causal automatic activity reference — 2026-12-14

Research only. The new Swift and Python reference consumes fixed-clock classified windows one at a time. It emits confirmed, paused, resumed and ended events, retaining an estimated start/end and the separate observation boundary. It is not a replacement for the production HR/motion workout detector.

## Policy and safeguards
- The exploratory previous benchmark policy is unchanged (500 samples per window at nominal 50 Hz, two accepted windows, at most one valid abstention between matching families).
- A candidate cannot emit pause or end before confirmation. Same-family accepted evidence can resume a confirmed episode. No trailing abstention is included in the estimated end.
- Known non-target or competing labels, invalid windows and missing data break the episode. Overlapping or duplicate windows are rejected without changing state.
- Stream closure is separately tagged; missing/invalid data and stream closure must not be treated as verified physiological workout ends or used to autosave. No live notification, database write or production sensor wiring is present.
- Observation time is the end of the supplied sensor window, not phone receipt or wall-clock notification time. The replay reports confirmation span from estimated start, end-decision delay from last accepted evidence, pause/resume counts and end reasons. Discontinuities, invalid data and EOF are excluded from the end-decision delay. These quantities are not annotated boundary errors or actual phone latency.

## Local validation
Swift 6.2.1 on Linux: isolated XCTest package, 4/4 tests passed. Python 3.13: 7/7 synthetic tests passed, including 46,875 combinations across three grouping policies compared with the previous batch grouping function (zero mismatches). Six source/test blob IDs matched the exact tested contents. The existing MHEALTH CLI now includes the online report and asserts batch/online parity; full real public dataset replay of this change and full iOS/native CI have not been executed locally. No trained models or raw data are included.

## Next validation
Run the existing MHEALTH continuous stream CLI on its original input data. Collect independent annotated MG R21 recordings with true activity and non-activity, confirmed sleep/nonwear, disconnects and pauses. Measure sensor acquisition, receipt and notification timing separately. Compare with the protected production detector and validate on-device before any shadow integration, threshold tuning or enabling persistence. No claim of improved field classification accuracy is made.
