# Native sleep reliability regression evidence

These tools reproduce specific software failures and their corrections. All inputs in this directory are synthetic. No private capture, device identifier, pairing token, PSG label or calibrated oxygen value is included.

The app change is based on main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`, separate from staging PRs #515/#516. Start with `docs/handoff/SLEEP_RELIABILITY_FIXES_2026_12_07.md`.

| Bundle | Scope | Native test methods |
| --- | --- | ---: |
| `detector/` | Full sleep detector entry and existing nocturnal merge rules | 29 |
| `roundoff/` | Actual session properties and near-complete display policy | 7 |
| `vitals/` | Actual estimator, saved-night lookup, Codable and merge functions | 15 |
| `calibration/` | Composed Recovery date binding, physical-night aliases, retained history and readiness | 21 |

Each bundle supplies portable commands, exact source hashes, raw before/after logs and a SHA-256 manifest. A nonzero exit from an intentionally failing baseline is expected and is documented. An integrated candidate must pass.

The calibration bundle compares 17 applicable predecessor cases and 21 integrated cases. Its four optional-session readiness tests exercise an API absent in the predecessor; this is explicitly recorded. The eight source-wiring checks are additional source assertions, not eight more native test methods.

Prerequisites: Python 3.10+ and a working Swift compiler with Foundation/XCTest. Recorded runs use official Swift 6.0.3 on Linux. Pass the compiler path explicitly or put it on PATH; do not copy the toolchain or generated executables into this repository.

The focused harnesses avoid unavailable iOS frameworks by documenting source extraction and input-only adapters. They do not execute SwiftUI rendering, Combine delivery, BLE, SQLite transaction ordering or an installed iPhone app. Full Xcode/iPhone/watch CI and retained-device replay remain separate gates.

Full protocol suite:

```sh
python3 -m unittest discover -s tests -t .
```

Algorithm regression guard, after committing the candidate:

```sh
python3 scripts/check_algorithm_freeze.py --base 8d226f5c7a53ac6d262edb821a5755a4a39b8e09
```

The guard verifies policy/test presence, not physiological accuracy. No existing protected test or guard is edited by this work.
