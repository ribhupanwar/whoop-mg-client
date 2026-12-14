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

## Placement results

All cohorts used the same selected k and calibration limits as the
previous self-placement replay. Ideal placement yielded 10,300 complete
windows from 17 participants. Induced displacement yielded 7,079
complete windows from 11 sessions across three participants. The twelfth
log, subject 15 mutual4, had only zero time stamps and yielded zero
complete windows. The counts below exclude 7,999 ideal and 5,297 induced
mixed or unlabelled windows after those windows entered inference.

| Placement and policy | Correct elliptical | Correct targets | Wrong accepted targets | Non-target false accepts | Elliptical runs detected |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ideal V2 refit | 52/151 | 116/403 | 1 | 17/1,898 | 6/12 |
| Ideal rescue | 71/151 | 135/403 | 1 | 18/1,898 | 8/12 |
| Ideal confirmed rescue | 66/151 | 130/403 | 1 | 17/1,898 | 6/12 |
| Induced V2 refit | 15/140 | 64/354 | 0 | 12/1,428 | 4/10 |
| Induced rescue | 23/140 | 72/354 | 0 | 12/1,428 | 5/10 |
| Induced confirmed rescue | 19/140 | 68/354 | 0 | 12/1,428 | 4/10 |

Confirmed rescue met the window-level criteria at both placements.
It preserved baseline cycling and rowing output and added no
cycling-to-elliptical errors. The single wrong accepted ideal target
was cycling labelled as rowing in all three policies. Confirmation
improved window coverage within detected elliptical runs while
leaving the number of detected runs at the V2 level. Compared with
single-window rescue, it removed one ideal non-target false accept
and detected two fewer ideal runs and one fewer induced run. Median
paired extra delay was zero among the six ideal and four induced
runs detected by both. These were previously inspected public-data
participants and the results are research evidence. Labelled MG
workout and transition validation remains open.

## Swift parity

Swift 6.1.2 compiled the standalone confirmer on Linux. Its output
matched Python on all 17,379 public replay windows across 29 input
streams, including the empty induced log. It also matched all 3,000
observations in the 1,000 exhaustive length-three synthetic sequences
and the empty synthetic stream. Those cases exercise unknown handling,
non-elliptical labels, timing discontinuities, and per-stream reset.
This verifies the confirmation stage offline. Native iOS and MG
classifier validation remain separate.

## Reproduce

Use the UCI ZIPs and their SHA-256 digests from the
[DSADS/REALDISP benchmark](ACTIVITY_DSADS_CARDIO_CONFUSIONS_20261214.md).
Each placement command emits a JSON report with session-level and
participant-level counts. The case files are optional offline parity
inputs containing only decisions and continuity flags from public data.

```sh
python -m tools.benchmark_activity_temporal_placement --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip --placement ideal --parity-cases /tmp/ideal-cases.json
python -m tools.benchmark_activity_temporal_placement --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip --placement mutual --parity-cases /tmp/mutual-cases.json
swiftc -O -warnings-as-errors -parse-as-library tools/activity_temporal_confirmation_parity.swift -o /tmp/temporal-confirmation-swift
python -m tools.activity_temporal_swift_parity --cases /tmp/ideal-cases.json --cases /tmp/mutual-cases.json -- /tmp/temporal-confirmation-swift
```
