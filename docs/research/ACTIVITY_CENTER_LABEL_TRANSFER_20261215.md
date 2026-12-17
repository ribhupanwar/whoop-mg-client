# Natural continuous workouts — center-label supervision transfer

15 Dec 2026. This named experiment is distinct from concurrently added V343–V345 temporal repair. Preserves all prior research.

Verified [V342](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49557230623): calibration 12→19/152 correct, wrong/unmatched 45→28; reused development 11→12/130, wrong/unmatched 37→40, F1 .1236→.1319, zero qualified counts. Do not promote. New MM-Fit research reports stronger recovery from center-based labels but is a different dataset and not a native MG result. Its reserved participants stay sealed.

- Keep original V336 51-person split (30/11/10), 29 exact labels, 96 combined features, RF configuration, source digest, and 43 prior identities excluded. Reproduce the pure training-window census before fitting.
- Supervise four-second sensor windows with the measured central one-second decision cell, only when entirely inside one original annotation. This exposes transitions to training without guessing unlabelled intervals or changing calibration ground truth.
- Fit only training people, class/participant weighting. Reuse V336 confidence calibration and V342 seeded decoder as a separate candidate. Compare on fixed same 152 calibration sets, same 130 reused development sets. Freeze model/gates before development. Require strict calibration gain and no increased false/unscored outputs or count regression against V342 aggregate reference. Reference numbers are from the prior verified runs, not freshly rerun models.
- Distinguish unmatched same-label fragments from actual competing exercise overlap, while retaining the original unmatched penalties and count abstention. No correction based on test labels.
- Research only: no production integration, model export, native validation, or fresh independent test claim. No raw samples uploaded. CI pending.

Data Source: Microsoft Exercise Recognition from Wearable Sensors dataset (https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors), CDLA-Permissive-2.0; Morris et al., CHI 2014.
