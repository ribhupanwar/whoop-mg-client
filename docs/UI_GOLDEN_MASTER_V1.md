# STRAP UI Golden Master V1 — owner-approved reference

Owner approved the UI of PR #527 on 2026-12-09. This is a **visual restoration reference**, not approval of the entire application or a certified pixel-regression baseline.

- Original approved PR source: `221d6880206f7dcad4518843f03ea10397556e7d`
- Source tree: `8064282aad291f2c556a9c443e195dde87006e03`
- Source branch: `archive/ui-golden-v1`
- Earlier research archive: `archive/ui-527-reference-20261209` (source d37751bb9de41be02771c86af2c46fffacd14e21)
- PR: https://github.com/ribhupanwar/whoop-mg-client/pull/527

## Preservation

The archive is an exact snapshot of the approved source (1,249 tracked files), with this document added. It retains all 55 committed UI research and validation files, design constants, independently drawn icons, gradients, typography mappings and asset preparation scripts, native capture tests and project configurations. It preserves both the latest Dashboard capture correction and the main sensor-lease integration present in the approved revision.

Private owner reference screenshots, original licensed font binaries and private data are not newly copied into Git. Keep Whoopui.zip and STRAP_actual_screenshots_53.zip in owner-controlled storage. Licensed font resources must use the existing owner-controlled build preparation; the archive is not a font distribution mechanism.

## Current validation

Exact-head algorithm guard (48246284542), protocol tests (48246284557), and iOS build (48246284523) passed. Visual regression (48246284551) is being retried on iPhone Air at archival time. The previous Air attempt passed the Dashboard test but encountered an app-termination failure and cancellation. iPhone 17 Pro and both Watch capture profiles passed. Owner approval does not convert incomplete CI into a PASS. Native captures without an approved baseline are capture coverage, not global pixel equivalence.

## Build and screenshot evidence

Exact-head iOS run: https://github.com/ribhupanwar/whoop-mg-client/actions/runs/48246284523
Visual run: https://github.com/ribhupanwar/whoop-mg-client/actions/runs/48246284551

| Artifact | GitHub artifact ID | Archive SHA-256 |
| --- | --- | --- |
| STRAP-iPhone-Only-ipa | 16257104923 | bf4f4b2c7d16d16f54c375593819aece64d8e2254887189e85f36dc6a4fa9309 |
| STRAP-Elite-Watch-ipa | 16258330714 | a14dd024eafcff7c4b0cad7b0c3fecda089b607f7ff2992605820de304925c0f |
| iPhone 17 Pro capture | 16258995195 | 127eca978fc3f36c87da3edbb29250e8d76d16d1cf3443d4d28f61b8c65e8e61 |
| iPhone Air previous attempt (partial) | 16259805063 | b1c3b673767d4fc3599895ba9170387891043f87df1e29a8dbf42c3f2652c66d |
| Watch compact | 16257457073 | c24a8dbc95e1f90925a394c30245bbc9ca05f8053a3277ac82133fc29ff59e7c |
| Watch large | 16257033523 | f06068ad600c41682413c141f3168a8dac960f9f0a669d33ea897750516e568d |

These are GitHub-reported ZIP archive digests, not independently verified inner IPA hashes. Actions artifacts expire; links alone are not permanent binary backups.

## Restore without damaging current STRAP

1. Branch from current main. Do not reset main, roll back the app, or replace the entire old source tree.
2. Compare the affected UI against the exact source commit and measurement documents. Port only presentation changes: layouts, colors, typography, icons, ring/chart geometry, animation and presentation assets.
3. Shared Swift views may contain newer state or data contracts. Preserve those contracts, sleep lifecycle, algorithm logic, BLE sensor leases, history persistence, manual corrections and causal engine changes.
4. Build and run the native iPhone Air, iPhone 17 Pro and Watch capture suites, protocol tests and algorithm guard. Verify screenshots with the owner-approved reference. Never weaken checks to pass.
5. Create a new versioned archive for a later approved UI; do not overwrite this reference.

Example read-only inspection after fetching the remote:

```sh
git fetch origin archive/ui-golden-v1
git show 221d6880206f7dcad4518843f03ea10397556e7d:ios/Strap/RootView.swift
git diff 221d6880206f7dcad4518843f03ea10397556e7d HEAD -- ios/Strap/RootView.swift
```

## Exact source index

The following blob IDs refer to the original approved source tree, not a regenerated or rewritten copy.

| Path | Git blob |
| --- | --- |
| `.github/workflows/visual-regression.yml` | `69659811c6b360b8f37102925da8185879e647fc` |
| `docs/STRAP_FINAL_UI_PARITY_REPORT.md` | `4aea18a525dbd36f374be61b853b33f7763862a9` |
| `docs/STRAP_UI_IMPLEMENTATION_PROGRESS.md` | `f0658664da9eb08963fd78d776ff72a0ea6bf32f` |
| `docs/STRAP_UI_MASTER_CHECKLIST.md` | `21f33ef2afb4a5c3fed08821684e7c78148fb60f` |
| `docs/STRAP_UI_REFERENCE_INVENTORY.md` | `07293500d90812fd5a21ac504aa86169e1444f64` |
| `docs/STRAP_VISUAL_REGRESSION_REPORT.md` | `974bab9ba86555be69960ab6d03c0b5a0a934a68` |
| `docs/STRAP_WHOOP_UI_MASTER_PARITY_MATRIX.md` | `2024f44385b2982d6cc67290d135b701fbcf851d` |
| `docs/WHOOP_UI_REFERENCE_INVENTORY.md` | `1722d9a9dfe382e59e196185f0234e7d2d492aa0` |
| `docs/research/STRAP_UI_PERFORMANCE_AUDIT.md` | `0ea504c1ba96149b3f845e229ed7de0f46dba96d` |
| `docs/research/phase17/PHASE17_TYPOGRAPHY_AUDIT.md` | `5f5c1b4caefde53bab050e69670d9cfc44351bcd` |
| `docs/research/ui_parity_v3/BATTERY_REFRESH_FOLLOWUP.md` | `68f50e9fb71a182c33e3cba769a9ff21d95bb1ae` |
| `docs/research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json` | `66447933d99af07d1fc1c6cfcc3484d459c74755` |
| `docs/research/ui_parity_v3/CONTINUATION_REFERENCE_AUDIT_20261208.md` | `a4ad3da4587fe52a2a9fc2a8637f4ea152acc4b7` |
| `docs/research/ui_parity_v3/DEVICE_WATCH_ACTIVITY_AUDIT.md` | `442ec74f7abfe69c6cfeff20fcf55909cbdcb25c` |
| `docs/research/ui_parity_v3/FOLLOWUP_LOCAL_VALIDATION_20261208.json` | `53000a59f229adc258e2b78a11d92fe8fb8f2fa5` |
| `docs/research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json` | `8758703c66dac409aae5065085fd08b9d5027086` |
| `docs/research/ui_parity_v3/HEALTH_LANDING_ORB_20261208.md` | `898940fb4269396f542573ba1a751f6d83e5e199` |
| `docs/research/ui_parity_v3/HEALTH_STRESS_HEALTHSPAN_REVIEW.md` | `5b710d4fe247a03be7614e2ccfa1edb8eb40369e` |
| `docs/research/ui_parity_v3/LOCAL_VALIDATION.json` | `8178c32a98635337fad82d999387497d8c580b46` |
| `docs/research/ui_parity_v3/OFFICIAL_AND_VISUAL_REFERENCE_AUDIT.md` | `31f0761f3722e42bf0c648cfbc1aad82fb6fa109` |
| `docs/research/ui_parity_v3/OWNER_NATIVE_REFERENCE_20261208.md` | `6608cfb371a91b9e02e237aed0ca2f6ef96eb27c` |
| `docs/research/ui_parity_v3/OWNER_REFERENCE_MEASUREMENT_NOTES.md` | `d37089626fc430cabc400fff48dc2c031c66a255` |
| `docs/research/ui_parity_v3/OWNER_SCREENSHOT_MEASUREMENTS.json` | `9f9ffaa56a07c183a7a866ade30ab6b4ec6d3471` |
| `docs/research/ui_parity_v3/PRIVATE_TYPOGRAPHY_20261208.md` | `5d25eaee1b50592d7072f5237a3ed51de3f832f2` |
| `docs/research/ui_parity_v3/REMAINING_SCREEN_SOURCE_REVIEW.md` | `16273b0ef5f7083b72e4873fd8a1df2010928cde` |
| `docs/research/ui_parity_v3/RING_GEOMETRY_REFERENCE_RECHECK_20261208.md` | `c025c28a30fc665c696bcd00a1535689c5a99a80` |
| `docs/research/ui_parity_v3/SCOPE_PRESERVATION.json` | `175add0ae2c1fe5579a8c05aa0ae976dfdb32989` |
| `docs/research/ui_parity_v3/SCREEN_INVENTORY_DRAFT.md` | `60be8f4b8c59812acb0799955a8ee37f2e916266` |
| `docs/research/ui_parity_v3/THIRD_PARTY_REFERENCE_AUDIT.md` | `d9cf5cfc6e469d47b59d807bc7f05b591d15f266` |
| `docs/research/ui_parity_v3/THIRD_PARTY_REFERENCE_LEDGER.json` | `db55a1c649f5b0511e1e318becce6aae0ce3acef` |
| `docs/research/ui_parity_v3/WORKING_PRESENTATION_SNAPSHOT.json` | `75728673865624b992820075de2aa63f31b0b391` |
| `docs/research/ui_parity_v3/activity_presentation_checks.json` | `2a13a5cbdb97d4a6c41c87baf9fb1e78d9fa3947` |
| `docs/research/ui_parity_v3/check_activity_presentation.py` | `825ec59b0c579b92d785f6e07e572b90787dc40b` |
| `docs/research/ui_parity_v3/check_device_presentation.py` | `2c6ad10f793d06a0be5a629ece78236adbe280b2` |
| `docs/research/ui_parity_v3/device_presentation_checks.json` | `237b9a58cabb1f5addc099a365120d1dfe440142` |
| `docs/visual-regression/README.md` | `00aefffed97a5fb224cc45d0511881e0dac6bf46` |
| `ios/Shared/StrapDesign.swift` | `fbd6d884e97b0e5b5237b50e46fe06f2cfae2cac` |
| `ios/Strap/Band/BandDeviceComponents.swift` | `f0d747e88a46a6af928a7b2aad36fe7f3e10502b` |
| `ios/Strap/Components.swift` | `99d9a26d8adfac052f9176ba947fc3b4930e5296` |
| `ios/Strap/DashboardRows.swift` | `95ef772d30bcc3a851182accb67645f6582493f1` |
| `ios/Strap/GPSRunView.swift` | `b3f6120fe120b481e5b06e4eba949cd735b450d2` |
| `ios/Strap/HealthView.swift` | `c30551bf2df14255ab31c8ffe904ea32b4c09554` |
| `ios/Strap/HomeRefreshGlyph.swift` | `bf56d92f6f57587a478e760f0d4bec108d4d2466` |
| `ios/Strap/HomeTrendCharts.swift` | `24dbfb4ee1b368c5632bd98371f551332802aecf` |
| `ios/Strap/HomeView.swift` | `162099df6b14ced9a00fb0d63387e40f650b2d15` |
| `ios/Strap/PrivateTypography.swift` | `f803552bf1c24ab1beb15313e20cf0227e1111a8` |
| `ios/Strap/PrivateTypographySettings.swift` | `92b88f73032dbade7ebcadec17dae7ba07f7bad6` |
| `ios/Strap/RootView.swift` | `b1d5d829e6f596714810e1553c8911dce54efbe6` |
| `ios/Strap/StrapIconRegistry.swift` | `71856fb0bfe46e54472d3c7a2952f8ec5d845eb9` |
| `ios/Strap/StrapTypography.swift` | `b980901e55e0d6ba4f19f0af5060c79e1403fea7` |
| `ios/Strap/StressView.swift` | `cae5cfee93d40b90c5513b532b0a135975ae0428` |
| `ios/Strap/Theme.swift` | `fab4f556e66fe7a0cd138bdde4c4ac9b749867cf` |
| `ios/StrapTests/TypographyTests.swift` | `f71d954997eb3fd0277be08798adea41a2669f3a` |
| `ios/StrapUITests/VisualCaptureTests.swift` | `aa900ed29f13eadaa80cb9b4a5c92940aee955d7` |
| `ios/project.private.yml` | `6de1f199ce1f5bb5bf8f6516c616e53b6f2f3ff8` |
| `ios/project.yml` | `8c2d94a0397cba33714c8f2a607563ca7404ff4b` |
| `scripts/prepare_private_typography.py` | `a0c6dcac63c7c82bc8ed41b90f3126e04f1c4e1d` |
| `tests/test_visual_regression.py` | `631cbca2a4e0af5d340432ba127b0a746c65a755` |
| `tests/test_whoop_ui_parity.py` | `0064601b396ed99aaf1b2474586bd75dcb8cac49` |
| `tools/visual_regression/README.md` | `a392a0a034f3af872f0b5bdcdbb5541bf70948e0` |
| `tools/visual_regression/check_ui_scope.py` | `ef3be458b4c2eb31eb0ced05df4654e81cf9878f` |
| `tools/visual_regression/compare.py` | `93ba68d8cc400d75e9a99cfb980cb61eb548ed9a` |
| `tools/visual_regression/fixtures.json` | `33b661d4e116eb4f672323381c31b8d0becf56aa` |
| `tools/visual_regression/measure_owner_reference.py` | `1f8f6d2a644a44c06ad425413a636e1bbceec1a5` |
| `tools/visual_regression/requirements.txt` | `dc725bf5ba57bff31d331d8c1c5e8c8e10169ddb` |
| `tools/visual_regression/run_ios_capture.sh` | `2acf0e209ff6129207617cbf32451f2f851426e0` |
| `tools/visual_regression/run_watch_capture.sh` | `1b849c1eb0354b44b78301bdc6d8f9e924a45df9` |
| `tools/visual_regression/test_compare.py` | `8e83fb3bc0dc63cffaae4ad95f33c1acf9209b01` |
| `tools/visual_regression/test_watch_capture.py` | `e98325d41bcb856c2cc7de5c769bec1592f9bbb7` |
| `tools/visual_regression/verify_watch_captures.py` | `cb7735d5d6bd0db1ff3b34f23e84a9f22607e35b` |
| `tools/visual_regression/watch_fixtures.json` | `3dc3375dd04107f7fcb472816eb085a89d62db6d` |
