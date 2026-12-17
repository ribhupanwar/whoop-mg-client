# MHEALTH continuous-stream motion episode benchmark — 2026-12-14

This is research, not production workout detection or WHOOP MG field accuracy. Dataset attribution and nine mirror blob IDs: MHEALTH_ACTIVITY_CALIBRATION_20261214.md. Banos et al., MHEALTH, https://doi.org/10.24432/C5TW22, CC BY 4.0. All nine source blob identities matched again. No raw rows or trained model committed.

## Fixed protocol

Reuse prior k=1 class-conditional neighbor model and calibration with the original subject splits (training 2–5: 261 known windows; calibration 6–7: 124). Training and calibration remain raw-label aligned. On test subjects 8–10, use fixed nonoverlapping 500-row nominal 50 Hz windows from row zero, including unannotated label-zero intervals and transitions; labels only enter the scorer. Last partial windows are not inferred, but their reference rows remain in the denominator. No tuning against these results. The already-reused test subjects are exploratory, not an independent confirmation. Motion-only target families: walking, stairs, cycling, running. These scripted short intervals are not equivalent to the production 5–10-minute HR/motion workout gate.

Compare contiguous same-family accepted windows (minimum one, no bridging) with a provisional policy requiring two accepted windows and allowing one bounded abstention between same-family decisions. Rest/other accepted labels, invalid sensor windows and missing windows break an episode. Do not append trailing abstentions. Grouped reference events are contiguous mapped raw labels; running merges adjacent raw 10/11. Match same family, IoU >= 0.5, greedy descending IoU with deterministic index tie-break, one-to-one. Boundary errors are retrospectively estimated and do not measure online confirmation/notification latency.

## Independent JavaScript replay on real public data

362,496 rows; 724 complete test windows; zero invalid sensor windows. Unannotated 261,120 rows (5,222.4 seconds). There are 16 annotated target episodes. No verified truth for null intervals, so unmatched episodes and unannotated exposure must NOT be called confirmed false positives.

| Metric | Contiguous baseline | Temporal policy |
|---|---:|---:|
| Predicted episodes | 120 | 40 |
| Matched annotated episodes | 12/16 | 12/16 |
| Annotation match yield | 10% | 30% |
| Correct target overlap (s) | 766.4 | 796.8 |
| Wrong target overlap (s) | 1.92 | 0 |
| Other annotated label overlap (s) | 0 | 0 |
| Unannotated prediction exposure (s) | 1691.68 | 1263.2 |
| Mean absolute onset error, matched only (s) | 5.79 | 6.32 |
| Mean absolute offset error, matched only (s) | 7.79 | 9.09 |
| Mean signed onset error (s) | -4.37 | -4.91 |
| Mean signed offset error (s) | 5.97 | 8.77 |

Per subject (truth / baseline predicted / baseline matched / temporal predicted / temporal matched): 8 = 6/46/5/15/5; 9 = 5/48/3/13/4; 10 = 5/26/4/12/3.

Per family (truth / baseline matched / temporal matched): walking 3/2/2; stairs 4/4/3; cycling 3/1/2; running 6/5/5. The temporal policy reduces episode count and null exposure (25.33%) while retaining aggregate annotation recall, but loses a stair match, gains a cycling match and worsens matched boundary errors. It is not a deployment decision. The 28 unmatched temporal predictions require fully labelled negative/free-living validation.

## Reproduction and validation

New Python CLI: python -m tools.benchmark_activity_mhealth_stream /path/to/MHEALTHDATASET. Local five synthetic Python tests passed on the exact new source files (Git blob d91aea15ca8453a1bd5e9adc0edb3bb23ec8f63f and e2eb920689574a0924c4582b62ac71e017c783d4). The complete public replay was independent JavaScript because container network resolution was unavailable; full Python public-data execution and native CI are not claimed. No changes to the Swift production detector, thresholds, physiological algorithms, manual activities, BLE, firmware or raw data.

Next: collect fully annotated MG streams, evaluate causal confirmation latency and start/end precision/recall on independent subjects/days including non-exercise motion, nonwear, sleep, pauses, cycling and strength. Compare against the existing HR/motion production detector before any shadow integration or enablement.
