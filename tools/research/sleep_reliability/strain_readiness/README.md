# Current-day Strain consumer regression

The parent source is pinned to `c1cb5705ef41f977037aa6eb47303398c9928a93`.
The `proposal/` directory preserves the independent initial report, exact two-consumer patch,
original runner and raw output with their original SHA-256 manifest. This directory's runner
adds verification/execution of actual integrated candidate source; it does not edit the app.

```sh
python3 tools/research/sleep_reliability/strain_readiness/check_strain_readiness.py \
  --repo /absolute/path/to/whoop-mg-client \
  --candidate-ref WORKTREE \
  --swiftc /absolute/path/to/swiftc \
  --output /tmp/strap-strain-integrated.json
```

`--candidate-ref` also accepts an exact forty-character commit. The runner refuses an
integrated consumer change other than the two tested date guards and verifies that the
shared BandLink, Karvonen, Strain arithmetic, lookup and calorie sources match the parent.
The working-tree result is `integrated_native.json`, with exact candidate file hashes.

Four of fourteen parent expectations fail: yesterday's live value can replace today's
saved value or fill a day with no data, in both Home and AI Coach. The integrated source
passes all fourteen. There are seven controlled scenarios evaluated through two consumers,
not fourteen independent participants or device nights. Fresh-packet reset and same-day
maximum behavior are retained. The lookup, gap-cap and invalid-sample controls pass.

The clock adapter deliberately returns a controlled `today` key. It does not test midnight
notification delivery, time-zone formatting, SwiftUI, Combine, BLE or persisted device data.
The separate calorie duration probe is a documented source/coverage limitation; it does not
establish a real-world calorie error and changes no energy-estimation algorithm.
