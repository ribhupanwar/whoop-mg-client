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

| Failing PR | Failing Check | Action |
| --- | --- | --- |
| `#775` | `fixture-capture (iPhone-17-Pro)` | Do **not** merge; Swift `DataQuality` overlap superseded by **`#792` (`GREEN`)** |
| `#780` | `fixture-capture (iPhone-17-Pro)` | Do **not** merge until CI passes; overlaps `#784` on `V18Record.swift` |
| `#786` | `protocol-tests (macos-latest, 3.13)` | Pre-`#795` `TestStaleAsyncCallbacks` race; rebase on `main` only if merging stacked chain |
| `#787` | `fixture-capture (iPhone-17-Pro)` | Do **not** merge; `sq × b5` already included cleanly in **`#792` (`GREEN`)** |
| `#790` | `fixture-capture (iPhone-Air)` | Do **not** merge; `inner[24].b7` counter already surfaced in **`#792` (`GREEN`)** |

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

## P4 — Additive Per-Session Firmware Provenance (`whoop/firmware_provenance.py` + Swift Parity)

- **Gap confirmed on `origin/main`:** `QuickDiagnosticReport.swift:293` exports only a **single live scalar `firmwareVersion`**, `BandLink.swift:8044` (`observeFirmwareChange`) only logs a transient text notice, and SQLite `history_sample` stores only `(unix, payload)`.
- **Implemented (additive, zero conflict with open PRs):**
  - [whoop/firmware_provenance.py](../../whoop/firmware_provenance.py) + [ios/Strap/Analysis/FirmwareProvenanceLedger.swift](../../ios/Strap/Analysis/FirmwareProvenanceLedger.swift)
  - Strictly records explicit `client_hello` / `boot_device_info` observations and `unknown_gap` boundaries.
  - **`resolve(unix)` returns `None` / `nil` for any timestamp prior to the first observation or inside an `unknown_gap` — zero retroactive guessing.**
- **Recommended 3-line follow-up wiring (after `#792` merges):** call `ledger.observe(...)` in `BandLink.swift:8044` (`observeFirmwareChange`) and include optional `firmwareProvenance: FirmwareProvenanceLedger?` in `QuickDiagnosticReport.BandEvidence`.
