# V61 — exact published activity selection statistic and executable contrast

Purpose: identify the original WHOOP sport-selection mechanism rather than another decoder/catalog scan or independent classifier. Sources:
- US10912495B2, method 500, step 516, https://patents.google.com/patent/US10912495B2/en .
- US10548513B2, method 500, https://patents.google.com/patent/US10548513B2/en .
- May 20, 2026 product explanation https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/ and release note https://www.whoop.com/us/en/thelocker/2026-whats-new/ .
- Pinned 5.83.0 evidence in ACTIVITY_WHOOP_5830_EXECUTABLE_V24_20261214.md, ACTIVITY_WHOOP_5830_FUSION_V28_20261214.md and WHOOP_WAD_PREDICTION_RESULTS_V49_20261214.md.

## Reproduced mathematical example (not current model inference)

The example in US10912495B2 describes three axis channels, sequential movement intervals, an illustrative convolution/activation/normalization/pooling stack with four blocks, per-interval class probabilities and session-wide posterior comparisons. Five-minute intervals are an example, not recovered duration constants. It suggests normal-distribution assumptions and prior parameters for comparing competing classes, with an abstention threshold. Exact priors, distribution fitting, comparison method, threshold and current deployed dimensions are not provided.

Independently recalculated the patent's four-row, four-column probability example in JS. All four rows sum to 1 within 1e-12. Population, not sample, standard deviation reproduces the published rounded values.

| Anonymous column | Mean | Population SD | Sample SD (comparison) |
|---|---:|---:|---:|
| 1 | 0.27500000 | 0.19525624 | 0.22546249 |
| 2 | 0.05625000 | 0.02724312 | 0.03145764 |
| 3 | 0.05625000 | 0.02724312 | 0.03145764 |
| 4 | 0.61250000 | 0.18833149 | 0.21746647 |

The four means and four population deviations rounded to three decimals match the published example (8 numeric comparisons); no classifier training or prediction was executed. Fourth column has highest mean 0.6125 but no sport identity, no actual posterior probability and no accepted-label decision can be recovered from this alone. Column order is anonymous; do not assign cycling/running/etc to these columns. A future probability producer would require a qualified column-to-sport mapping independently of the V59 documented 45-ID vocabulary. Do not substitute the maximum mean, softmax of means, ad hoc Gaussian independence assumption or arbitrary threshold as original WHOOP implementation.

## Distinguish actual IPA models

Fresh read of complete 48,057-byte retained ipa-motion-metadata-v27.log, program SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, 37 selected metadata candidates. Two exact placement-related owners in the MotionTracking provider:
- MotionTrackingStrapPlacement 0x10aa24138: location, side, orientation, limbSurface.
- DeviceWearConfiguration 0x10aa24900: bodyPosition, bodySide, limbSurface, claspOrientation.
They establish that the client motion-tracking subsystem represents detailed wear configuration; not the source of values, not a demonstrated general-classifier placement model, and not Gen5 0x54 mapping evidence.

V24 verified exercise-model input [1,100,9] and centroid-group maximum after embedding computation; rep-model input [1,300,11] plus class_idx. V28 identified a 50 Hz preprocessing grid (2 and 6 seconds conditionally if directly consumed). These are different contracts from the published general three-axis, multi-minute probability example; no proof that the old example is current deployed architecture. The two CoreML inference callers qualified by V49 remain exercise and repetition paths, not evidence of a recovered 45-output model. No observed model that emits general sport-ID probabilities.

May 2026 product update explicitly describes newer detection/classification improvements for resistance/functional workouts, sustained lower intensity and fewer generic labels. Therefore do not treat the 2017-priority patent's illustrative embodiment as exact 2026 implementation.

## Decision

New concrete result: population spread and mean of segment-wise class scores reproduce the published statistical example; the final posterior computation remains unspecified. No new original executable producer found. Avoid another speculative local scanner, repeated archive sweep or production threshold change. Exact model and runtime mapping require a new identifiable model asset, producer/value-flow evidence, or an authorized qualified source of actual original predictions and corresponding sensor inputs. Current tooling did not expose that evidence. No owner command, BLE connection, vendor call, proprietary model extraction, native test or production change performed. PR #640 remains research draft.
