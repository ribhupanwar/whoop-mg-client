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

A source-quality check before classification found that the self-placement
timestamps for subjects 6 and 13 repeat for the entire log. The fixed parser
retains zero windows from any such log and reports the participant with
zero coverage. All logs still must exist and parse, and all eligible
windows are scored. No sampling timestamps are imputed.

## Results

DSADS contributed 1,824 windows from eight subjects, including 384
target windows. REALDISP self-placement contributed 2,417 windows from
15 subjects, including 353 target windows from 13 of those subjects.
Subjects 6 and 13 contributed zero windows under the fixed timing rule.
The cycling and rowing outputs matched baseline for every window under
both policies.

| Dataset and policy | Correct elliptical | Correct targets | Wrong accepted target labels | Non-target false accepts | Stepper → elliptical |
| --- | ---: | ---: | ---: | ---: | ---: |
| DSADS V2 refit | 63/96 | 189/384 | 1 | 14/1,440 | 2/96 |
| DSADS rescue | 73/96 | 199/384 | 1 | 16/1,440 | 2/96 |
| DSADS replacement | 70/96 | 196/384 | 1 | 14/1,440 | 1/96 |
| REALDISP self V2 refit | 27/117 | 97/353 | 5 | 28/2,064 | — |
| REALDISP self rescue | 36/117 | 106/353 | 7 | 28/2,064 | — |
| REALDISP self replacement | 35/117 | 105/353 | 7 | 28/2,064 | — |

Replacement met the prespecified criteria on DSADS. Both policies
failed on REALDISP because two additional cycling windows were labelled
elliptical (5/157 to 7/157). The DSADS cycling-to-rowing error persisted
at 1/192, while REALDISP had zero cycling-to-rowing labels throughout.
Neither policy qualifies for advancement on both datasets. The policies
remain offline research pending better rejection of cycling at the
elliptical gate and labelled MG validation.

## Reproduce

Use the official UCI archives and the archive SHA-256 digests specified in
[the prior cardio benchmark](ACTIVITY_DSADS_CARDIO_CONFUSIONS_20261214.md).
The report includes pooled and per-subject confusion, calibration limits,
and pass/fail results for the fixed criteria.

```sh
python -m tools.activity_elliptical_gate --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip
python -m unittest tests.test_activity_elliptical_gate tests.test_activity_dsads_cardio_confusions
```
