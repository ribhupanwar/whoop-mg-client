# V5 remaining-model research batch

Independent additions on main, without modifying active PR #458 or production.
- Matched interval fusion for RR/optical/IMU rates with source quality, clock, coverage, duplicate/conflict, disagreement and expected-window consensus gates. It consumes evidence from already independently validated estimators; it does not implement raw IMU respiratory extraction. PPG and RR may share a sensor.
- HARNet 10-second, 30 Hz, three-axis input candidate from calibrated V21 100 Hz data. Explicit signed axis permutation, real context, FIR anti-alias filter and no gaps/off-wrist/rail samples. No model weights downloaded, trained or invoked. Confirm orientation and calibration against real recordings; upstream preprocessing compatibility is not established.
- Subject-disjoint evaluation of existing STRAP trainable sleep classifier, allowing overlapping clocks across participants. Not SLAMSS-IFS implementation or pretrained transfer. Need compatible paired PSG/EEG data, reference labels and external-model comparison.
- Fixed chronological cutoff paired numeric evaluation with identical common reference keys and explicit missingness for existing Recovery 7/28/all-day, strain, VO2max, stress and Healthspan candidates. No changes to their formulas, no fitting on the holdout, no claim that caller provenance is independently verified.

Sources:
https://oxwearables.github.io/ssl-wearables/
https://github.com/OxWearables/ssl-wearables
https://github.com/BIDSLabUMass/SLAMSS-IFS
https://pmc.ncbi.nlm.nih.gov/articles/PMC12931632/
https://github.com/peterhcharlton/RRest

Seven synthetic tests. No hardware, trained AI, paired accuracy result, native Swift integration, persistent optical archive, production score or clinical validation in this batch. No credentials, private training data or model files committed. All remaining production adoption requires exact-head CI, actual paired input, independent reference, before/after replay and review. Do not relax gates just to display a value.
