# RecoFit fragment recovery and cycle validation

15 December 2026. Separate combined experiment; concurrent V343–V360 work remains preserved.

[Centre-label transfer CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49576436103) passed five tests and actual 5,385,414-sample replay. Pure→centre training windows 60,263→63,127. Centre-seeded calibration 21/152 correct, 31 unmatched/wrong, two unscored; V342 reference 19/152, 28 unmatched/wrong, one unscored. Development 12/130 correct, 48 unmatched/wrong (42 same-label fragments, six other-label overlap), compared with V342 12/130, 40. No qualified counts. Retain V342 reference; do not promote centre training.

## Combined experiment
- Reproduce V342 pure model and calibration, then compare baseline, V343–V348 temporal repair, bounded fragment merge, and their combination. Same measured sample bounds; same 51 people with 43 old people excluded.
- Only adjacent same-label seed intervals can merge. Every intervening measured decision cell must retain explicit posterior support for the label; background, unsupported rank, strong competitor, missing sensor data, another predicted set and excessive gap are barriers. No invented motion or confidence. Fixed 12-policy grid (1/2/4 cells, two probability and ratio floors, rival cap); choose on calibration with complete-set support, zero wrong scored candidate names and no added unscored outputs.
- Reuse V349–V360 autocorrelation candidates and count calibration on real inferred intervals, not test truth crops. Training axes/cycles use train truth only. Counts never replace previous emitted estimates; missing/incorrect routes or partially observed intervals cannot qualify, unscored outputs are tracked.
- Global calibration veto includes naming F1, incorrect/unknown output and combined count regression. Check exact V342 baseline census/results before interpreting candidate. Aggregate fragment and start/end diagnostics plus both count arms; no per-rep timing truth.
- The same V336 development group is reused. No native MG or new independent accuracy evidence, no production activation, no raw files or weights committed.

Data Source: Microsoft Exercise Recognition from Wearable Sensors dataset, CDLA-Permissive-2.0. Morris et al., CHI 2014, doi:10.1145/2556288.2557116. CI pending at authoring.
