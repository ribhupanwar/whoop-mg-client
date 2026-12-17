# Separate synthetic numerical edge: repeated log(45)

This observation is preserved separately from the recovery date-binding corrections. It is not a hardware finding, a PSG result, an estimate of user impact, or a proposed production change.

## Exact setup and observed output

The initial seven prior synthetic `DayMetrics` each had `lnRMSSD = log(45)`, `restingHR = 55`, and the current synthetic night used the same values plus `sleepPerformancePct = 90`. No breathing modifier changed the score. Native Swift 6.0.3 executed exact source slices at `5da692107f6b3ddb1dff8a67560916fab212b9cc`.

The captured baseline fields were:

```text
input log(45)                  3.8066624897703196
lnRMSSDMean                    3.8066624897703187
lnRMSSDSD                      9.593423386663633e-16
rhrMean                        55.0
rhrSD                          0.0
days                           7
HRV component                  71.6
RHR component                  50.0
sleep component                90.0
recovery score                 72.8
```

For mathematically identical inputs the standard deviation is zero, and the existing zero-SD branch would make both cardiac components neutral, yielding 62. The actual floating-point mean leaves tiny deviations; the current strictly-positive SD condition uses them in a ratio. This is a reproducible numerical edge in a deliberately constant synthetic baseline, not a demonstrated error on variable physiological data.

## Provenance and scope

Source locations: `AnalysisTypes.swift:10–12,28–32,261–270`; `Recovery.swift:51–58,60–74`. Raw assertions, source hashes and complete generated Swift remain in `revisions/01_external_proposal_12_cases/output/initial_constant_log45_fixture/`. They are not overwritten by the final input fixtures.

The final date-binding tests use `lnRMSSD = log(exp(4)) = 4` so their score-preservation contract is not confounded by this separate numerical effect. No epsilon, threshold, weight, or variance algorithm was introduced. Handling small-scale numerical variance would need a separately scoped contract and review before any protected math changes.
