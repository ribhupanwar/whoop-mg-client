# PR `#774`–`#809` Research-to-Production Consolidation, Dependency & Supersession Ledger (`2027-01-01`)

> **Baseline:** `origin/main` = `f97b0f35a72c1720abea662d8cc123358ad907f7` (PR `#795` merged). Protected algorithms (`docs/ALGORITHM_FREEZE.md`) untouched. Zero pending or failing PRs merged.
> **Windows verification note:** Python unit tests and `scripts/check_algorithm_freeze.py` ran locally. macOS `xcodebuild` / `XCTest` are unavailable on Windows; [FirmwareProvenanceLedger.swift](../../ios/Strap/Analysis/FirmwareProvenanceLedger.swift) and [FirmwareProvenanceLedgerTests.swift](../../ios/StrapTests/FirmwareProvenanceLedgerTests.swift) await macOS CI verification.

---

## P0 — Live CI Snapshot & File Overlap Matrix (`36` PRs: `#774`–`#809`)

- **CI summary:** **`28` `GREEN`** (`1` `MERGED`: `#795`) · **`3` `PENDING`** (`#793`, `#807`, `#809`) · **`5` `FAILING`** (`#775`, `#780`, `#786`, `#787`, `#790`).
- **Overlapping files among `35` `OPEN` PRs (`5` total):**
  1. `ios/Strap/Analysis/DataQuality.swift`: `#775`, `#776`, `#792`
  2. `ios/Strap/Protocol/V18Record.swift`: `#780`, `#784`
  3. `ios/StrapTests/V18WireSnapshotTests.swift`: `#775`, `#776`, `#780`, `#784`
  4. `tests/test_r18_diagnostic_quality.py`: `#774`, `#776`, `#777`, `#778`, `#780`, `#781`, `#782`, `#783`
  5. `whoop/accuracy/quality.py`: `#774`, `#776`, `#777`

| Failing PR | Failing Check | Verified Root Cause & Action |
| --- | --- | --- |
| `#775` | `fixture-capture (iPhone-17-Pro)` | `VisualCaptureTests.swift:505` (`testActivityPrestartAndSavedHistoryRemainReachable`) — **unrelated** to `#775` (`DataQuality.swift` only). Superseded in UI by **`#792` (`GREEN`)** |
| `#780` | `fixture-capture (iPhone-17-Pro)` | `VisualCaptureTests.swift:505` + `testSavedHistoryPeriodTypeEmptyAndResetUTC` timeout (`XCTWaiterResult 2`) — **unrelated** to `#780` (`V18Record.swift` only); rerun failed job only |
| `#786` | `protocol-tests (macos-latest, 3.13)` | `TestStaleAsyncCallbacks` (`AssertionError: 2 != 1`) — **exact pre-`#795` timing race already fixed on `origin/main`** (`f97b0f35`); rebase on `main` |
| `#787` | `fixture-capture (iPhone-17-Pro)` | `VisualCaptureTests.swift:505` (`testActivityPrestartAndSavedHistoryRemainReachable`) — **unrelated** to `#787`; `sq × b5` already in **`#792` (`GREEN`)** |
| `#790` | `fixture-capture (iPhone-Air)` | `testSavedHistoryPeriodTypeEmptyAndResetUTC` timeout (`Legacy saved sport`, `XCTWaiterResult 2`) — **unrelated** to `#790`; `inner[24].b7` already in **`#792` (`GREEN`)** |

---

## P1 — Measurement-Quality Consolidation (`#774`–`#778`, `#792`, `#793`)

All diagnostics remain **strictly non-gating** (zero protected scoring algorithms altered, zero duplicate Swift/Python modules):

- **Primary production UI target — `#792` (`GREEN`, `18/18` checks, `MERGEABLE`):** Consolidates `sq × b5` tiers, `b0`, `inner[24].b7`, `strapFitNonzero (1..3)`, and `HR == 0` dropout reasons inside existing `ios/Strap/Analysis/DataQuality.swift` — automatically rendered by both `DataQualityView.swift:114` and `MoreDetailViews.swift:97`.
- **Distinct additive modules (retain without duplicating):**
  - `#776` (`GREEN`, stacked): `whoop/accuracy/stress_provenance.py` + `pdaf_hr_sigma`.
  - `#777` (`GREEN`, stacked): `tools/research/v4_pdaf_independent_fixtures.json` + PDAF uncertainty tiers.
  - `#778` (`GREEN`, stacked): `whoop/records.py` (`strap_fit_state_raw`).
  - `#793` (`PENDING` at snapshot, `cardiacFlags == nil` guard fixed): `HRVQualityProvenance.swift` + `hrv_rr_quality_audit.py` — wire into `DataQuality.inspect` **after `#792` merges** to avoid merge conflicts on `DataQuality.swift`.
- **Superseded overlap:** `#774` and `#775` (basic `sq` threshold only) are superseded in production UI by `#792`.

---

## P2 — Production Integration Targets (`#779`, `#784`, `#792`, `#793`, `#807`)

| PR | Purpose | CI State | Overlaps | Notes |
| --- | --- | --- | --- | --- |
| **`#779`** | `NativeSensorSnapshot.swift` R18 cadence SPM conversion fix | **`GREEN` (`18/18`)** | None | Ready for owner merge. |
| **`#784`** | `V18Record.swift` + `whoop/accuracy/spectral_burst.py` burst decoder | **`GREEN` (`18/18`)** | `#780` (`V18Record.swift`, `V18WireSnapshotTests.swift`) | Stacked on `#783`; merge cleanly independent of `#780` failure or rebase to `main`. |
| **`#792`** | `DataQuality.swift` live reliability & dropout UI | **`GREEN` (`18/18`)** | `#775`/`#776` (`DataQuality.swift`) | Already wired into `DataQualityView` & `MoreDetailViews`. Ready for owner merge. |
| **`#793`** | `HRVQualityProvenance.swift` + `hrv_rr_quality_audit.py` | `PENDING` | None | Includes Stage 2 `cardiacFlags == nil` fix; wire into `DataQuality.inspect` post-`#792`. |
| **`#807`** | `AutoDetectionMode` (`off`/`on`/`restricted`) + P1 workout models | `PENDING` | None | Full Python+Swift parity + V39 P0 production benchmark audit; Swift awaiting macOS CI. |

---

## P3 — Documentation & Evidence PRs (`22` Docs/Fixtures PRs)

- **Ready now (`GREEN`, independent, `MERGEABLE`, zero conflicts):** `#788`, `#789`, `#791`, `#794`, `#796`, `#797`, `#798`, `#799`, `#800`, `#801`, `#802`, `#803`, `#804`, `#805`, `#806`, `#808`.
- **Stacked (`GREEN`, base `#774` chain):** `#781`, `#782`, `#783`, `#785` (preserve all verified evidence when consolidating).
- **Awaiting CI (`PENDING`):** `#809` (Stage 2 corrected `50.44.1.0` deep diff, PR `#786` GBDT removal proof, confirmed cohorts, `#774`–`#809` audit).
- **Supersession note:** `#799` supersedes `#797`'s `324` denominator (`345` canonical `SIGPROC`); `#803` supersedes `#797`/`#799`'s preliminary "Model B" hypothesis; `#809` Stage 2 corrects `#809` Stage 1's Model A `170`-feature novelty claim and `diag_nov28` provenance label.

---

## P4 — Additive Per-Session Firmware Provenance (`firmware_provenance_ledger/v2`, Fully Wired)

- **Gap confirmed on `origin/main`:** `QuickDiagnosticReport.swift:293` exported only a single live scalar `firmwareVersion`, `BandLink.swift:12799` (`observeFirmwareChange`) only logged a transient text notice, and SQLite `history_sample` stored only `(unix, payload)`.
- **Implemented (canonical `snake_case` v2 schema, Python + Swift parity, zero retroactive guessing):**
  - [whoop/firmware_provenance.py](../../whoop/firmware_provenance.py) + [ios/Strap/Analysis/FirmwareProvenanceLedger.swift](../../ios/Strap/Analysis/FirmwareProvenanceLedger.swift) + shared golden fixture [firmware_provenance_golden_fixture.json](../../tools/research/firmware_provenance_golden_fixture.json).
  - **Late-arrival compaction fix:** Only collapses exact duplicates; distinct timestamps are never dropped (`A@100, A@300, gap@200` preserves `A@300`).
  - **Fail-closed safety:** Same-timestamp version disagreement, `unknown_gap`, `conflict`, and expired sessions (`acquisition_unix > session_expires_unix`) all resolve to `None` / `nil`. Strictly separates `observed_unix` from `acquisition_unix` and isolates devices by opaque `device_scope`.
  - **Production call sites wired:** `BandLink.swift` (`CLIENT_HELLO 0x91`, device replacement scope rotation, `observeFirmwareChange` gap marker, `didDisconnectPeripheral` gap marker, DIS `firmwareRevision` read) persists durably via `FirmwareProvenanceStore` (`firmware-provenance-v2.json`) and exports compacted `Summary` inside `QuickDiagnosticReport.BandEvidence.firmwareProvenance`.
