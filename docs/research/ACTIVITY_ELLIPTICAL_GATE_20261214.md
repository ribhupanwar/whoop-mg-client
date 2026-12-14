# Elliptical-only gate on fresh cardio recordings

The previous DSADS and REALDISP ideal-placement comparison increased
elliptical coverage but reduced some other target coverage. This experiment
tests whether a separate elliptical gate can improve recall while leaving
all baseline cycling and rowing decisions intact.

## Protocol fixed before scoring

- Reuse the 32-feature right-arm descriptor. Take DSADS segments 04, 09,
  14, 19, 24, 29, 34, 39, 44, 49, 54 and 59 for all 19 activities and
  all eight participants. These IDs differ from the three earlier
  pilots. Refit V2 on these same folds and compare predictions on the
  same test windows. Use the previous rotating five-train,
  two-calibration, one-test participant split.
- Use V2 normalization and calibrate its baseline exactly as before.
  Train a second ranker with stepper as an explicit negative exemplar
  class and pooled cycling. Only a uniquely top-ranked elliptical
  score from that ranker can pass the new gate. The gate uses the
  existing maximum-distance and minimum-margin limits with zero
  incorrect calibration accepts and at least three correctly ranked
  elliptical calibration windows eligible for its policy. Select
  k from 1, 3 and 5 by total correctly accepted calibration
  elliptical windows for that policy. Break ties toward smaller k.
- Compare two fixed policies. **Rescue** applies the gate only when
  baseline abstains. **Replacement** applies the gate when baseline
  abstains or predicts elliptical. Both policies preserve baseline
  cycling and rowing predictions on each window. Neither emits
  stepper. Either policy must increase correct elliptical accepts on
  each test dataset without adding wrong target labels or non-target
  false accepts, and must not increase DSADS stepper-to-elliptical.
  Report both policies regardless of outcome.
- Test transfer on all 17 REALDISP self-placement sessions, using
  the previous right-lower-arm and five-second window rules. These
  logs were not scored in the earlier ideal-placement experiment.
  Participants are independent of DSADS but were present in that
  previous REALDISP comparison. For transfer only, train on DSADS
  participants 1–6 and calibrate on 7–8. Never fit or select on
  REALDISP. These results are public-dataset research and the
  labelled MG evaluation remains open.
