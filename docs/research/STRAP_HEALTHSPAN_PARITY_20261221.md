# STRAP Healthspan: public feature parity, not score cloning

Base inspected: `6711c6b261c168584617d5fb36b0505adaf941f1`.

Sources: [WHOOP support Healthspan guide](https://support.whoop.com/s/article/Healthspan-WHOOP-Age-Pace-of-Aging-Guide?language=en_US),
[WHOOP’s nine contributors and public methodology](https://www.whoop.com/us/en/thelocker/how-healthspan-on-whoop-helps-you-optimize-longevity/),
[WHOOP Weekly Plan](https://support.whoop.com/s/article/Weekly-Plan?language=en_US).

| WHOOP feature | STRAP current base | This patch / remaining |
| --- | --- | --- |
| Nine Sleep, Activity and Fitness contributors | All nine represented, plus an extra local Sleep Performance row. Weekly view keeps missing readings separate. | Add an expandable recent 30-day vs. six-calendar-month view; nine rows, observed counts, per-observed-day activity time, and sourced lean mass shown only as one dated measurement. |
| Long-term Age | Local independent Fitness Age uses recent exercise and overnight RHR, not the nine-input WHOOP composite. | Leave entirely unchanged. Product parity would require independent validation and calibration; don't imply equivalence. |
| Weekly Pace of Aging | Explicitly unavailable; no unsupported forecast. | Leave unavailable. An overlapping descriptive comparison is not an aging-rate model. |
| Age impact and target bands | Local Fitness Age exposes its two model impacts; weekly metric charts use recorded ranges. | Still missing nine-input calibrated impact, age-dependent target bands and verified overlap correction. Public reference anchors are not the full fitted model. |
| Setup, minimum coverage, calibration and weekly cadence | Existing local profile, 7-day readiness and date navigation. | Longitudinal history explicitly reports its observed denominators. WHOOP eligibility, calibration and weekly publication cadence are separate from the local observation projection and not implemented. |
| Coach, Weekly Plan, trends | Existing fitness-age trend and local suggestions. | Comparative contributor history is added; personalized goal workflow, reminders, date-scoped context and more complete baseline explanations are separate work. No cloud Coach or account data added. |
| Data sources | Recorded nights, archive/live HR zone evidence, dated strength logs, steps, local VO₂ estimates, overnight RHR, and latest sourced Apple Health lean mass. | Same inputs and safeguards. The newest selected reading is not a historic lean-mass series. No computed age contribution from missed days. |

## Notes for review

- The comparison uses half-open local-date ranges; the selected day is
  included, and the recent 30 days are also part of the six-month reference.
  The observed day count can be much smaller than the nominal window.
- Sleep consistency uses the same existing STRAP rule and the same calendar
  as range construction. There are no changes to sleep, recovery, HRV or ages.
- Activity values are observed minutes per available day, not multiplied
  into a weekly estimate for days without records.
- The existing weekly card stays in place. The long history only evaluates
  when expanded and skips a recovery calculation that neither Healthspan card
  displays. All other timeline callers retain their existing default.
- Native iOS/SwiftUI and visual validation, real-device performance, and an
  apples-to-apples retained export comparison are prerequisites for release.
