# Two-stage whole-set quality and name recognition

[Verified original whole-set replay](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49579392263) passed six tests and real source replay. Same 130 development sets: V342 12 correct, whole-set exploratory 61 correct, 47 wrong/unmatched (six background false names), joint F1 .5126, zero qualified counts. Calibration 71/152 correct, 71 wrong/unmatched, 12 background false names and one other-exercise false name. Strict class arm 7/130 correct, six wrong/unmatched. Geometry-only matchability 121/130, not recognition or one-to-one recall. No candidate promoted.

New experiment:
- Reproduce exact 21,662 fitted proposals, 29 source labels, train-only duration bank 28/38/48/64/80 seconds. Two forests: valid set vs background/unsupported/fragment, and conditional exercise name on positive training proposals only.
- Distinct quality, conditional name, margin and background probabilities; fixed 36-policy calibration grid. Rank by joint quality/name score; nonoverlap suppression. Report exploratory best and guarded candidate only if it improves V342 without increasing false/unmatched/background/unknown outputs.
- Separate per-class calibrated policies with >=3 complete correct sets across >=2 calibration people and no wrong/unscored predictions. Recheck the combined decoder after overlap suppression, dropping classes that lose support. All choices frozen before repeated development evaluation.
- Reuse V360 and legacy count qualification, count failures retained. No production weights, native accuracy or new independent-test claim. MM-Fit reserved cohort untouched.

Source: Microsoft RecoFit, CDLA-Permissive-2.0; Morris et al. CHI 2014 DOI 10.1145/2556288.2557116. CI pending at authoring.
