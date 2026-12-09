# STRAP UI recovery archive — 2026-12-09

**Status: CANDIDATE, NOT APPROVED GOLDEN MASTER.**

Original immutable source commit: `d37751bb9de41be02771c86af2c46fffacd14e21` (PR #527).
Original source tree: `b1943712187e249b12061ca40a79544ad9edb0eb`.
Archive branch: `archive/ui-527-reference-20261209`.

This branch preserves the exact UI source, original geometry and color measurements, design constants, independently implemented icons, typography configuration, research reports, build configuration, and test tooling from the candidate. It is not a release branch.

## Verification at archival

- Algorithm regression guard: pass, run 48233963020.
- Protocol tests: pass, run 48233963037.
- iOS workflow: pass, run 48233963028.
- Visual capture workflow: run 48233963019; iPhone 17 Pro and both Watch sizes pass; iPhone Air fails because the RHR dashboard capture anchor is offscreen. This is not a certified pixel match.
- Owner visual approval, exact-head integrated native captures, private font availability in installed IPA, and final golden comparison remain required.

## Restoration procedure

1. Branch from **current** main, not from this archive. Never reset, force-push, or replace main with this historical full tree.
2. Consult the research index below and compare candidate UI files with current files. Transplant presentation-only hunks or design tokens into a new UI repair PR. Shared files such as RootView, BandDeviceComponents, HealthView, StressView and HomeView may also contain current data/lifecycle contracts; preserve their current nonpresentation behavior. Never blindly cherry-pick a historical full file over newer integration.
3. Preserve all current physiological formulas, user corrections, history SQLite schema/data, BLE, device state, source identity, performance and metric engine changes. Review the final diff with the algorithm guard and UI scope checker; require native and protocol CI.
4. Run native fixture capture on iPhone Air and iPhone 17 Pro and both Watch profiles. Verify reference geometry, fonts, colors and screenshots; review against owner-provided originals. Do not treat capture-only success as pixel parity.
5. Private owner references (Whoopui.zip and STRAP_actual_screenshots_53.zip) and licensed typography binaries must remain in owner-controlled storage. They are not copied or published by this archive. Retain them independently; the committed measurement and inventory documents are included here.
6. Only after integrated exact-head CI and owner visual approval, create a separate immutable approved `archive/ui-golden-v1` reference and record its source commit, source and build configuration hashes, reference screenshot hashes, approved fixture set and IPA hash. Do not promote this candidate automatically.

## Design checklist

Battery silhouette/percentage/charging and connection indicators; Proxima Nova and DIN Pro mapping; floating capsule geometry, material, gradient and selection; Coach signal and glow; refresh monogram and animation; header and score rings; Dashboard and sleep planner; Sleep/Recovery/Strain, Stress, Health Monitor, Healthspan orb, activity routes, Watch layouts.

## Committed research and tooling index

Every path below is present in the preserved source commit; Git blob IDs identify exact revisions.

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
| `ios/Strap/PrivateTypography.swift` | `f803552bf1c24ab1beb15313e20cf0227e1111a8` |
| `ios/Strap/PrivateTypographySettings.swift` | `92b88f73032dbade7ebcadec17dae7ba07f7bad6` |
| `ios/Strap/StrapTypography.swift` | `b980901e55e0d6ba4f19f0af5060c79e1403fea7` |
| `ios/StrapTests/TypographyTests.swift` | `f71d954997eb3fd0277be08798adea41a2669f3a` |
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
