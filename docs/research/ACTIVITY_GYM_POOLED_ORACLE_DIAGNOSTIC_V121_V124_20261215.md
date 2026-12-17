# V121–V124 — pooled whole-set oracle naming diagnostic (exploratory)
2026-12-15 IST. Independent STRAP research; not original WHOOP classifier. Code commit 5871624f6f79e47ba6a568774b24ce603312175c, exact code blob a9426dce0bf3ec49acdbd073276230c395b63816. Exact pilot parser blob 826ebd1feac6861f5997b6e4cd52777d67cab79d. This diagnostic is separate from the concurrent V52 vector benchmark and the frozen V40 pipeline.

## Scope and method
Recomputed Git blob SHA-1 over the actual ASCII bytes of both source files and five whole-session recordings, with standard abc SHA-1 known-answer test. All seven matched. Executed exact fetched pooled module and exact parseSession function inside isolated JavaScript; not the full Node CLI. Five approved calibration subjects 11–15 only: 14,763,008 bytes, 462,041 samples, 1,846 windows, 75 annotated sets. No development or final subjects accessed. Every fold fits standardized class centroids on the other four participants (15-way forced naming), no held-out features used for fit. Oracle truth bounds locate sets, so this is not automatic detection, and no repetition claim. Two predeclared representations: rotation-invariant covariance/scale/lag features (32 dimensions), or these plus directional means/covariance/axis distributions (53 dimensions). No cycle alignment requirement; reject gapped or malformed windows and stationary descriptors. No label-dependent feature construction, threshold fit, or prior name replacement.

## Observed result
75/75 sets have valid pooled descriptors, versus earlier fixed/variable coverage for a *different* descriptor over the three target labels. For those three targets pooled availability is 15/15 vs previous hybrid 10/15. Availability is not correct naming.
| Label | Invariant correct / 5 | Directional correct / 5 |
|---|---:|---:|
| 0 Squat | 0 | 1 |
| 1 Push-up | 5 | 5 |
| 2 Lunge | 4 | 4 |
| 3 Jumping jack | 5 | 5 |
| 4 Bench press | 3 | 5 |
| 5 Good morning | 4 | 5 |
| 6 Deadlift | 3 | 5 |
| 7 Push press | 1 | 2 |
| 8 Back squat | 1 | 3 |
| 9 Arm curl | 1 | 5 |
| 10 Military press | 1 | 0 |
| 11 Bent-over row | 1 | 4 |
| 12 Burpee | 5 | 5 |
| 13 Leg-raised crunch | 3 | 3 |
| 14 Lateral raise | 2 | 4 |
| Total | 39/75 (52.0%) | 56/75 (74.67%) |

Per subject, invariant: 6,10,5,11,7 correct of 15; directional: 10,11,11,12,12. Directional target errors: squat to 7,8,14,8; push press to 4,10,0; military press to 2,4,4,7,8. The directional candidate still names only 3/15 target sets correctly; reject for promotion. Results are exploratory cross-validation on a small reused calibration cohort, not final generalization or MG accuracy. uLift source: https://github.com/JeiKeiLim/uLift-dataset ; Lim et al., IEEE Access 2024, DOI 10.1109/ACCESS.2024.3363437.

## Verification and next steps
Six module self-tests passed in isolated JS before and after fetching exact pushed blob: cyclic axis permutation invariance, direction sensitivity, sample-gap rejection, block-boundary rejection, centroid prediction, final cohort rejection. Full Node CLI and native CI not executed in this replay; current commit workflow list empty at check. No production code changes, no vendor binary/weights or raw recordings committed. Next use full pinned V40 development replay, compare temporal trajectory and gravity-aligned gyro fusion against pooled and cycle descriptors with predicted boundaries; keep final IDs 21–35 inaccessible until model lock. Keep #640 draft; original WHOOP prediction producer still unresolved.
