# Frozen elliptical confirmation across REALDISP placements

The two-window rule passed the previous public-data window criteria
on fresh DSADS and on REALDISP self-placement. This follow-up checks
the fixed rule across the other placements and verifies the confirmation
state machine independently in Swift.

## Protocol fixed before scoring

- Use the exact DSADS segments from the [previous confirmation study](ACTIVITY_TEMPORAL_ELLIPTICAL_CONFIRMATION_20261214.md).
  Fit the baseline and single-window rescue on DSADS participants
  1–6 and calibrate on 7–8 as before. Keep the two-window rule,
  descriptor, and all fitting choices fixed. The original
  self-placement measurements remain a reference.
- Retrospectively replay all 17 REALDISP ideal-placement logs and
  all 12 induced-displacement logs from participants 2, 5 and 15
  as separate placement cohorts. These sessions were used in previous
  classifier experiments, but not with the annotation-independent
  window construction and two-window rule. All REALDISP participants
  are independent of the DSADS fit. Compare on identical windows within
  each placement and retain session coverage without pooling people
  across placements as independent observations.
- Maintain five-second, right-lower-arm, annotation-independent
  windows. Process mixed and unlabelled windows through inference
  and use homogeneous nonzero activity labels for scoring. Report
  added elliptical accepts, wrong accepted target labels,
  cycling-to-elliptical, non-target false accepts and run coverage.
- Check exact output parity between Python and a standalone Swift
  implementation on the state-machine inputs produced by the replay.
  Also check all length-three sequences of valid decision pairs and
  continuity flags. The Swift harness receives only the baseline and
  rescue labels and the continuity flag. It does not exercise feature
  extraction, sensor parsing, ranking, calibration, iOS or MG hardware.
