# Owner native-size reference supplement — 2026-12-08

Parent implementation: `a75f42e5037ffd13ef5b9318304f0aff59f5a8b6`, PR #520. The owner supplied a ZIP containing 45 PNG entries (40 unique by byte hash), plus macOS resource forks. All unique images are 1320 x 2868 px. The first two images appear to be older STRAP screens; later captures show WHOOP branding. App version and native logical scale are not independently established. This report retains only non-personal geometry and screen roles; no screenshots, health readings, initials, identifiers, dates of activity or proprietary artwork are committed.

## Direct measurement (VERIFIED pixels, INFERRED logical points at 3x)

| Screen role | Observation | Conditional points |
| --- | --- | --- |
| Home, three rings | Each outer width 264 px, horizontal center spacing 410 px, cardinal stroke 18 px | 88 pt, 136.67 pt, 6 pt |
| Home margin | 48 px | 16 pt |
| Home ring-edge gap | 146 px | 48.67 pt |
| Sleep, Recovery, Strain score rings | Outer bounds x270–1049, left/right cardinal stroke 48 px in all three | 260 pt outer, 16 pt stroke |
| Collapsed Home | Profile/date/device row stays visible above three approximately 72 px mini rings | Mini diameter 24 pt; two rows |
| Home color sample | Sleep arc modal sRGB #7BA1BB; green arc sampled #19EB02 after ICC conversion | Retain official semantic palette; no exact color-match claim |

The uploaded set also covers Health Monitor, stress gauge/timeline/zones, Healthspan overview and contributing-metric charts, Sleep stage/need/efficiency/consistency/stress detail, and weekly Recovery/Strain and supporting metrics. It does not establish animation timings, pairing, charging, real-band state, activity recording, Watch pages or exact WHOOP 5.81.0 version identity.

## IMPLEMENTED source changes

- Home uses the measured 88/6 geometry at 408 pt content width; three flexible columns separated by 2 pt, reproducing the measured centers at that width. Smaller content widths scale down proportionally; larger widths cap at the reference size. These adaptation rules are independent design decisions, not verified vendor behavior.
- Sleep, Recovery and Strain detail score heroes share the measured 260/16 outer-ring role, scale down proportionally and inset the stroke inside the actual frame. Existing progress, qualified values, estimated/missing labels, recovery state and strain average marker logic are retained. Numeral sizing (28/68 pt at reference width) is a visual estimate using permitted system fonts.
- Collapsed Home retains the first row and uses a distinct second mini-ring row. Update the previous test that required the Profile control to disappear; new native assertions require the top controls to remain reachable above the mini rings.
- Add pure geometry unit checks and native square/bounds assertions on the three detail ring roles. These source additions are not executed Apple tests. Native render, layout at smaller screens, header scroll interactions and prior capture failures require exact-head CI.

No algorithms, BLE commands, record stores, guard manifests or vendor assets changed. The Home-only vertical band silhouette is independently drawn with the real connection tint and a charging bolt only when the existing observed state indicates charging. Adjacent measured/freshness-aware battery text and the full device-settings battery gauge remain unchanged. Native rendering and card/background/typography/chart-level comparisons remain pending. No unreviewed baseline approval or merge. Same-version original scale and matched fixture data remain necessary for SSIM/Delta E acceptance.

See [Health landing and organic orb follow-up](HEALTH_LANDING_ORB_20261208.md) for the next presentation batch and remaining verification limits.
