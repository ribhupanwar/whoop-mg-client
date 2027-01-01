# Native motion trajectory and short-rest comparison V307–V312

Research only. [V306 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/052de8e3b7bc0a97cdd3191f13bd08de807a322c). Actual native strength-labelled recordings are still required.

- V307: rigid-rotation-invariant acceleration/gyro projections relative to the observed mean acceleration; no claim of absolute wrist orientation, displacement or quaternion reconstruction.
- V308: 24 phase samples per complete observed cycle, five measured channels, bounded DTW band. No stretching across missing data or unrestricted alignment.
- V309: medoid trajectory consensus and cycle-shape outlier rejection; retain original sensor event indices. No missing-rep synthesis. Strict and relaxed remain separate candidate counters.
- V310: augment the existing native-only descriptor with a fixed-width trajectory block and presence flag. Missing cycle shape is not a fake observed motion.
- V311: split only at >=2 seconds of measured quiet and when both sides independently meet original segment requirements. Missing input remains a barrier.
- V312: paired replay of frozen V306 and alternative on the same native cohort with independent train/calibration/test. Reuses manifest verification and participant/negative-exposure floors. No model fitted on incomplete evidence. No public fitted weights or production activation.

Run privately after independent labels have been collected:

```sh
node tools/research_activity_native_strength_v306.cjs PRIVATE_MANIFEST.json --qualify-only
node tools/research_activity_native_trajectory_v312.cjs PRIVATE_MANIFEST.json
```

Synthetic tests check rigid coordinate rotation, variable cadence, original event indices, short-rest and missing-data boundaries, and both end-to-end replay paths. They do not establish native physical recognition accuracy. The fixed phase length, DTW constraints, similarity thresholds and quiet thresholds are exploratory choices, not validated release settings. The paired report is a comparison, not a test-selected promotion. Both arms return productionEligible=false. Existing V306 loader behavior preserved; two exports added for reuse.

At authoring 10 direct synthetic checks passed. Native-labelled physical cohort absent, so no actual native accuracy metric or trained production model.
