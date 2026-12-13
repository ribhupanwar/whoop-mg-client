# STRAP — Complete Byte Coverage and Utilisation

Branch: `audit/complete-byte-utilization-20261210` (rebased onto `origin/main` `849e93be`).
Scope: every CRC-validated Gen5 frame retained on this machine, plus the production
`history.sqlite` archive. Counts and flags only — no payload bytes, no physiological
values and no device identifiers are reproduced here.

## 1. Data set

| Source | Content |
|---|---|
| Root-level `*.jsonl` (44 files) | hand-built BLE captures, Dec 2–Dec 5 |
| `STRAP-diagnostics-594E53E4…zip` → `captures/aptures` (1,727 files, 1.4 GB) | the app's own capture directory, Nov 16 – Dec 9 |
| `research-inputs/` (1,243 files) | Nov 24 and Nov 28 diagnostic exports |
| `history.sqlite` from the same archive (1.05 GB) | production archive, build `221d688`, fw `50.43.1.0` |

The archive was extracted to a private directory outside Git tracking. Nothing from it is
committed.

## 2. Phase 1 — packet census

Reassembly is length-driven from the declared frame length, never a scan for `0xAA`.
Both checksums are enforced: CRC-16/MODBUS over header bytes 0..6 and CRC-32 over the
padded inner payload.

```
CRC-verified unique frames : 3,399,314
Mirror records suppressed  : 3,399,272   (bridge `frame` rows duplicating a `chunk`)
Header CRC failures        : 0
Payload CRC failures       : 0
Reassembler dropped bytes  : 0
```

Every physically received frame in the retained corpus passes both checksums. There is no
CRC-level data loss to chase; all remaining loss is downstream of decoding.

### Per revision

| Revision | Frames received | Distinct payloads | Duplicates | Conflicting |
|---|---:|---:|---:|---:|
| 18 (V18 1 Hz summary) | 2,787,808 | 1,459,647 | 1,256,083 | 0 |
| 26 (V26 optical waveform) | 92,619 | 47,787 | 42,145 | 0 |
| 21 (V21 100 Hz IMU) | 23,208 | 22,555 | 272 | 0 (see §3) |
| 20 (V20 five-block optical) | 21,381 | 20,728 | 272 | 0 |
| 17 (R17 filtered ECG) | 80 | 80 | 0 | 0 |

### Revisions requested by the brief that do not exist in the corpus

`9, 10, 11, 12, 16, 19, 22, 24, 25, 28` — **zero CRC-valid frames**. Consequences:

* Revision 9 is only a nested sub-layout of R22 (`Gen5V22Record.queuedOptical`), never a
  top-level record. Revision 24 is a vendor naming alias of 18. Neither can be validated
  from retained data.
* Revision 16 (raw ECG) and 22 (tagged optical) have decoders backed by reference
  evidence only (`whoop/revision_registry.py`, `evidence="reference_derived"`). Their
  lengths (1,572 and 176) never appear on the wire here.
* Revisions 10, 11, 12, 19, 25 have no layout, no decoder and no frame. They stay
  classified `unsupported`; guessing offsets would be fabrication.

Because revision numbers are not shared across packet types, `inner[1]` is treated as a
revision **only** for the data-bearing types `0x2F` and `0x2B`. On `0x30`/`0x31`/`0x32`/
`0x36`/`0x24` that byte is a sequence number or sub-channel; reading it as a revision
produces hundreds of phantom revisions (the first census pass did exactly that and was
discarded).

### Type 43 / 51 / 52 reconciliation

| Packet type | Frames |
|---|---:|
| `0x2B` Type 43 (DATA) | 23,288 — revisions 21 (23,208) and 17 (80) |
| `0x33` Type 51 (REALTIME_IMU_STREAM) | **0** |
| `0x34` Type 52 (HISTORICAL_IMU_STREAM) | **0** |

The earlier "Type 51/52" observations were a labelling artefact. `capture_51_52.jsonl`
(4,339 frames), `capture_type51.jsonl` (27) and `whoop5_imu_5043.jsonl` (42) contain no
`0x33` or `0x34` frame at all — all IMU evidence is Type 43 revision 21. `0x33`/`0x34`
were never enabled on this hardware, so `DedicatedIMURawRecord.decodeVerifiedInner`
(which requires `bytes[0] == 51 || 52`) is unreachable for every retained capture. It is
correctly written as a defensively-gated decoder, not as the production path.

`0x32` is the console-log route (1,457 ASCII firmware log frames). `0x23` is the
host command type; the two inbound instances are outbound `CLIENT_HELLO` echoes on the
command characteristic, not band sensor data.

### V20 count reconciliation

The brief cites 21,442 CRC-valid V20 frames / 20,789 unique. This run reproduces
**21,381 / 20,728** from every archive reachable on this machine, a delta of exactly +61
in both. Those 61 frames are not in the Dec 9 diagnostic archive (manifest
`createdAt 2026-12-09T07:48:05Z`), the Nov 24/28 exports, or the root captures. A newer
export is required to close the difference; the tooling reports its own number rather
than adopting the higher one.

## 3. V21 "conflicting records" — resolved, not a sensor defect

`RevisionChain.conflicting_frames` reported **1,763** conflicting V21 identities. Grouping
the same 22,555 identities *including* the packet type yields **0**.

Every one of the 1,763 groups is a pair in which the live Type-43 copy (`0x2B`) and the
historical Type-47 copy (`0x2F`) of the same buffer differ in **exactly one byte**:

```
identity unix=1796206912 subsec=2949 seq=2031758
  variant A len=1232 accel=100 gyro=0  head=2f15808e001f0040f10f6b850b...
  variant B len=1232 accel=100 gyro=0  head=2b15808e001f0040f10f6b850b...
  differing offsets vs A: count=1  offsets=[0]
```

Across all 1,763 groups the differing-offset histogram is `{0: 1763}` and the packet-type
set is `{0x2B, 0x2F}` — nothing else. The record is delivered twice, byte-identical apart
from its transport tag.

`whoop/revision_verification._header_identity()` omitted the packet type, so the harness
reported a transport redundancy as a data-integrity conflict. That is a defect in the
verification layer: 1,763 false findings would have masked a genuine same-transport
conflict inside them.

**Fix applied** — `whoop/revision_verification.py`:

```python
return (inner[0], inner[1], _u32(inner, 7), _u16(inner, 11), _u32(inner, 3))
```

Before/after on the real corpus (`tools/conflict_forensics.py`, `--ignore-packet-type`
reproduces the old identity):

| Metric | Before | After |
|---|---:|---:|
| V21 identities | 20,792 | 22,555 |
| V21 conflicting identities | 1,763 | **0** |
| V21 differing offsets in "conflicts" | `{0: 1763}` | n/a |

## 4. Phase 2 — V18 every-byte matrix

15,675 decoded root-capture frames were used for the first offset census; every
load-bearing finding was then re-verified over all **2,787,808** V18 frames with
`tools/v18_corpus_bytes.py` and `tools/v18_spo2_byte.py`. Offsets are inner-relative
(8-byte Format-1 header removed).

| Offset(s) | Field | Decoded | Disposition |
|---|---|:--:|---|
| 0 | packet type `0x2F` | yes | validated |
| 1 | revision 18 | yes | dispatch |
| 2 | flags | yes | bit 7 → `ppgSampleRateHz` |
| 3–6 | record index | yes | dedup / ordering |
| 7–10 | unix | yes | identity |
| 11–12 | subsec Q15 | yes | identity |
| 13 | — | no | **always 0** in 2,787,808 frames (1 distinct) |
| 14 | heart rate | yes | production |
| 15 | declared RR count | yes | production |
| 16–23 | 4 × i16 RR | yes | production, only declared slots |
| 24 | — | no | 94.05% zero, 29 distinct, values `0/128/64/192` — bitfield, **unknown semantics** |
| 25 | cardiac flags | yes | diagnostic |
| 26 | — | no | 241 distinct, 2.55% zero — **unknown semantics** |
| 27 | — | no | 92 distinct, top `0/64/8/1` — **unknown semantics** |
| 28 | HR quality flags | yes | diagnostic (bit 7 unset in every frame) |
| 29 | alternate HR | yes | diagnostic |
| 30–31 | — | no | **always 0** |
| 32 | — | no | 235 distinct, **never zero**, top `255` (57.8%) — signed diagnostic, **unknown semantics** |
| 33–36 | dynamic accel f32 | yes | production |
| 37–40 | gravity X f32 | yes | production |
| 41–44 | gravity Y f32 | yes | production |
| 45–48 | gravity Z f32 | yes | production |
| 49–50 | step counter u16 | yes | production |
| 51 | step cadence | yes | production |
| 52–54 | — | no | 52 always 0; 53/54 96% zero — reserved |
| 55 | activity class | yes | production |
| 56 | — | no | 2 distinct (`0`, `16`) — **unknown semantics** |
| 57–60 | — | no | **always 0** |
| 61–64 | temp aux i16 ×2 | yes | diagnostic |
| 65–66 | skin temp i16 /100 | yes | production |
| 67–72 | status words ×3 | yes | diagnostic |
| 73 | sleep-state byte | yes | reported, enum unestablished |
| 74 | SpO2 candidate | yes | see below |
| 75–95 | — | no | **always 0** in 2,787,808 frames — padding/reserved |
| 96 | — | no | **always 1** — constant marker |
| 97 | — | no | 158 distinct, 95.1% zero — **unknown semantics** |
| 98, 99 | — | no | 222/225 distinct, 0.08% zero — **unknown semantics** |
| 100, 101 | PSNR B/A | yes | diagnostic |
| 102–104 | — | no | **always 0** |
| 105–108 | signal-quality log-variance f32 | yes | diagnostic |
| 109–111 | — | no | **always 0** |

Float-layout evidence: a sliding f32 test flags exactly four windows that decode to
ordinary floats on ≥99.99% of frames with plausible magnitudes — `[33:37]` (0.0135 g),
`[37:41]` (0.008 g), `[41:45]` (0.507 g), `[45:49]` (0.864 g). Every other alignment
produces denormal or absurd values. This independently confirms the four float fields and
rules out a hidden fifth float.

### Correction to an earlier reading of byte 74

On the 15,675 root-capture frames byte 74 was zero in every frame, which suggested the
native oxygen candidate path never produced output. That is **not** true corpus-wide:

| Byte 74 class | Frames | Share |
|---|---:|---:|
| absent (0) | 2,764,588 | 99.170% |
| usable percentage (70–100) | **12,848** | 0.461% |
| saturated (bit 7 set) | 5,712 | 0.205% |
| diagnostic code | 4,660 | 0.167% |

So the band does emit candidate percentages (30 distinct values, 70…100), just rarely.
This is the input PR #545 is gating and persisting; this audit does not touch that path.
The finding to carry forward is the **rarity**: 0.46% of seconds. Any night-level oxygen
metric must be built from the V20/V26 optical blocks, not from this byte.

## 5. Phase 4 — persistence gap (the largest verified defect)

Production archive, 22.6 days of wear:

| Table | Rows |
|---|---:|
| `history_sample` | 1,442,169 |
| `live_rr_record` | 409,901 |
| `stress_minute` | 12,537 |
| `analysis_checkpoint` | 334 |
| `history_sync_checkpoint` | 1 |
| **`revision_evidence`** | **0** |
| **`supplemental_route`** | **0** |

`revision_evidence` is the bounded raw store for every non-V18 revision
(`HistoryDatabase.isPersistableRevisionFrame`: `frame[0] == 0x2F`, revision in
`{9,10,11,12,16,17,18,19,20,21,22,24,25,26}`). Across a corpus containing 21,381 V20,
23,208 V21, 92,619 V26 and 80 R17 CRC-valid frames, it holds nothing. `strap-history-v18.json`
and `persisted-records.plist` from the same export contain no revision keys either, so
there is no second store.

Tracing the write path in the running build (`221d688`) shows every gate individually
satisfied: `pendingNativeDeepTelemetry.ingest` accepts 16/17/20/21/22/26,
`queuePendingRevisionFrame` is reached from the historical branch,
`activeRevisionDeviceID` resolves from the connected peripheral, and
`persistHistoryChunk` forwards `revisionBatches` into
`persistChunkReportingProgress`. The frames were therefore decoded, counted and dropped.

The one proven exclusion mechanism is in
`ios/Strap/Band/HistoricalCaptureRecovery.swift`:

```swift
modified >= now.addingTimeInterval(-7 * 86400)
```

Only capture files modified in the last seven days are considered for replay. The archive
contains `raw-rev-replay-v1:` completion markers for exactly **six** files
(`capture-20261209-130336…` … `130841`), and those six contain **only** revision 18
(45 frames each, 270 total) — nothing for the revision pass to persist. The files that do
carry V20/V26 (`capture-20261203-*`, `capture-20261206-*`, …) have no revision marker at
all: they aged out of the window before the revision pass existed and there is no
age-independent backfill.

A second, smaller defect compounds it: `totalRevisionsRecovered += revisionBatch.count`
counted frames handed to SQLite rather than frames it accepted, so a failed or fully
ignored batch still reported progress and the file was still marked complete.

**Fix applied** — `ios/Strap/Band/HistoricalCaptureRecovery.swift`:

* a `commitRevisionBatch` helper counts a batch only after
  `commitRevisionEvidenceBatched` returns without throwing;
* the revision replay marker for a file is written only when no batch failed, so a
  failed import stays retryable instead of being marked complete forever.

Not changed, and deliberately so: the seven-day window. Removing it turns every launch
into a potential 1.4 GB replay. That is a launch-I/O policy decision that needs owner
approval and a bounded design (oldest-first, N files per launch, resumable), not a
unilateral edit inside a byte-audit branch.

### Unknown records remain recoverable

`revision_evidence` uses `INSERT OR IGNORE` against
`PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)`; replay is idempotent and
raw capture files are never deleted by this path. `ingestQuarantineLedger` and the trim
ACK gate are untouched, so nothing here weakens history ACK safety.

### V20 count, exact wording

`21,381` CRC-validated and `20,728` distinct, reconciled in §2.

## 6. What was implemented (Initial Audit + Final Production Resolution)

All verified downstream root causes identified in §§1–5 have now been fixed in production Swift and Python, coordinated cleanly with PR #554 (`fix/respiratory-optical-reliability-20261210`):

| Area | Root cause resolved | Production files changed |
|---|---|---|
| Live `0x2B` acquisition & gating | `HistoryDatabase.isPersistableRevisionFrame` accepted only `0x2F` and rejected all `0x2B`; `BandLink` gated live R17 on `MGEcgPacket.isMG` (false for `"WHOOP MG"`) & `!samples.isEmpty`, never queuing live `0x2B` `V21` or `R17`; `Gen5IMUBuffer` did not check `bytes[1] == 21` or `subsec < 32768`; unsupported revisions (`9, 10, 11, 12, 19, 25`) were in the persistence gate | `ios/Strap/Protocol/Gen5IMUBuffer.swift`, `ios/Strap/Band/HistoryDatabase.swift`, `ios/Strap/Band/BandLink.swift`, `whoop/revision_registry.py`, `whoop/revision_verification.py` |
| Persistence accounting & conflict isolation | Opus's `89101eaa` wrapper only gated `totalRevisionsRecovered` without classifying duplicates, cross-transport copies, conflicts, rejections, or failed transactions; same-transport conflicts risked silent suppression or consumer confusion | `ios/Strap/Band/HistoryDatabase.swift`, `ios/Strap/Band/HistoricalCaptureRecovery.swift` |
| Source attribution & bounded resumable backfill | `CaptureSourceRegistry` capped at 128 entries in `UserDefaults` (`count: 0` in exported plist) and dropped older captures; 7-day permanent cutoff excluded `20261116`–`20261202` captures; untagged files triggered full-corpus re-scan every launch without byte-offset checkpoints | `ios/Strap/Band/HistoryDatabase.swift` (`capture_inventory`), `ios/Strap/Band/HistoricalCaptureRecovery.swift`, `ios/Strap/Band/HistoricalArchiveWriter.swift`, `ios/Strap/Band/BandLink.swift` |
| Consumer deduplication & lifecycle durability | Live `0x2B` entries buffered outside historical drains lacked background/disconnect flush; `latestRevisionFrames` counted dual-transport copies against the tail window; `PhysiologicalFeatureProvider.imuByUnix` / `ecgByUnix` overwrote without checking conflicts | `ios/Strap/Band/HistoryDatabase.swift`, `ios/Strap/Band/BandLink.swift`, `ios/Strap/Analysis/PhysiologicalFeatureProvider.swift` |
| PR #554 coordination | Merged `origin/fix/respiratory-optical-reliability-20261210` cleanly and preserved optical recipe versioning, `optical_respiratory_burst` dirty-state tracking, transactional rebuilds, hydration snapshots, and live burst preservation | `ios/Strap/Band/HistoricalCaptureRecovery.swift`, `ios/Strap/Band/HistoryDatabase.swift`, `ios/Strap/Band/HistoricalArchiveWriter.swift`, `ios/Strap/Band/BandLink.swift` |

### Local Python & Guard Verification

```text
python -m unittest discover -s tests -p "test_*.py" : 982 passed, 2 skipped, 7 expected failures
python -m unittest tests.test_production_replay tests.test_revision_verification tests.test_archive_accountability : 54 passed
python scripts/check_algorithm_freeze.py          : exit 0 (16 protected regression tests present)
git diff --check                                  : clean
```

## 7. Production Archive Copy Replay (Python Reference Replay)

Executed `tools/replay_production_archive.py` strictly against **separate temporary copies** of `diag-dec10/history.sqlite` (original untouched; Windows lacks Xcode/Swift toolchain, so this is a **Python reference replay** mirroring Swift's exact `HistoryDatabase` + `HistoricalCaptureRecovery` rules, while native Swift XCTests run via GitHub Actions `ios.yml`).

### Scenario A — Strict Production Attribution (`diag-dec10`, 1,698 non-empty captures)

- **Before:** `history_sample = 1,442,169`; `revision_evidence = 0`; `capture_inventory = 0`.
- **After:** `history_sample = 1,442,169`; `revision_evidence = 0` (0 untagged frames leaked into any device identity); `capture_inventory = { completed_v18_only: 1,009, isolated_unattributed: 689 }`; `unattributed_isolated_total = 92,377` (`V20: 21,350`, `V21: 21,351`, `V26: 49,676`), all preserved in raw `.jsonl` and tracked in SQLite without re-scanning on restart (`restart_o1_skipped_files = 1,698 / 1,698`).

### Scenario B — Owner-Attributed Separate Copy Replay (Full 2,985-file / 3.4M-frame corpus)

| Revision | Captured Frames | Unique Identities | Eligible | Newly Persisted (`revision_evidence`) | Exact Dup | Cross-Transport Dup (`0x2B`↔`0x2F`) | Conflicts | Hydrated & Decodable (Python) | Native Swift Consumer Reach | Unexplained Missing |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|
| **R17** | 80 | 80 | 80 | 80 | 0 | 0 | 0 | 80 | Up to 300-frame relaunch tail into `NativeDeepTelemetry.ecgSummary` / `PhysiologicalFeatureProvider.ecgByUnix` (`passiveECG` requires `sampleCount > 0`; all 80 captured R17 status frames have `sampleCount == 0`) | **0** |
| **V18** | 2,787,808 | 1,459,647 | 2,787,808 | (lives in `history_sample`: 1,442,169 pre-existing rows; 15,550 additional captured epochs outside copy) | 2,772,258 | 0 | 0 | (V18 DB) | Full 72h+ retained window -> `SleepDetect`, `Recovery`, `HRV`, `Steps` | **0** |
| **V20** | 21,381 | 20,728 | 21,381 | 20,728 | 653 | 0 | 0 | 20,728 | Full-night `optical_respiratory_burst` rebuild (up to 2,048 bursts) + 300-frame `latestRevisionFrames` tail | **0** |
| **V21** | 23,208 | 20,792 | 23,208 | 20,792 (22,555 rows with dual-transport) | 653 | 1,763 | 0 | 20,792 | Bounded 300-frame (`~5 min`) `latestRevisionFrames` tail into `PhysiologicalFeatureProvider.imuByUnix` / `NativeIMUClassifierEvidence`; remaining 20,492 durable in SQLite | **0** |
| **V26** | 92,619 | 47,787 | 92,619 | 47,787 | 44,832 | 0 | 0 | 47,787 | Full-night `optical_respiratory_burst` rebuild (up to 2,048 bursts) + 300-frame `latestRevisionFrames` tail | **0** |

- Total `revision_evidence` rows persisted in Scenario B copy: **91,150** (`80` R17 + `20,728` V20 + `22,555` V21 including `1,763` `0x2B`/`0x2F` transport copies + `47,787` V26).
- `revision_evidence_conflict`: **0** (all 1,763 previously flagged V21 "conflicts" confirmed as cross-transport equivalents).
- `rejected_by_reason`: **{}** (`0` structural rejections across verified frames).
- Restart O(1) skip verification: **2,985 / 2,985** files skipped without re-reading.

## 8. Production Reliability Repairs (Post-Audit Hardening)

- **Native compilation & test fixes**: Fixed `CaptureWriter.flushToDisk` completion signatures in `BandLink.handleApplicationDidEnterBackground`, added `UIApplication.shared.beginBackgroundTask` lease via thread-safe `BackgroundTaskLease`, fixed `HistoricalArchiveWriter(url:)` in `ByteUtilizationRegressionTests`, merged `origin/main` (preserving SpO₂ `oxygenRecipe`, PR #553 V20 metadata, PR #552 Puffin accounting, and PR #554 optical/respiration reliability + non-throwing flush test).
- **Two-lane serialized backfill & Sleep/Recovery isolation**: Split `recoverSavedCaptures()` (Lane 1: recent `<= 72h` only) from `runHistoricalBackfillSlice()` (Lane 2: older `> 72h` backlog only), both serialized through `HistoricalArchiveWriter.replayCapturesSlice` on the single SQLite writer queue. Older backfill never blocks `recalculateRetainedMetrics()`, never triggers 72h archive reloads, never stalls BLE drains, and never interferes with IPA upgrade settlement.
- **Live `0x2B` throttling & zero-allocation validation**: Batched live `0x2B` flushes (`5s` / `64` frames; `0.5s` for R17 bursts) without mutating `isSavingHistory`, throttled live hydration (`>= 10s`), and replaced full sample-allocating decoders inside `HistoryDatabase.validateRevisionFrame` with zero-allocation structural validation.
- **Late attribution & atomic checkpoints**: Fixed `HistoricalCaptureRecovery` to reset `resumeOffset = 0` whenever a previously `isolated_unattributed` capture gains verified attribution (including via `registerCaptureSource`), short-circuited unchanged files in `capture_inventory` to eliminate redundant `history_meta` queries per launch, committed `raw-replay-v1` / `raw-rev-replay-v1` atomically with `capture_inventory`, and synchronized `lineOffsetBase` on oversized line discards and mid-frame interruptions.

## 9. Remaining Scope / Non-Speculative Boundaries

1. **Legacy unattributed `.jsonl` files** in historical exports lack persisted `UserDefaults` / `capture_inventory` source mappings (`diag-dec10` had `0` marker rows and no `sourceMap` entries in `persisted-records.plist`). Per attribution policy, they remain safely isolated (`isolated_unattributed`) and are never guessed into the active device; if verified attribution is later registered, `HistoricalCaptureRecovery` re-scans from byte 0 and recovers all frames.
2. **V18 unknown bytes (`24, 26, 27, 32, 53, 54, 56, 97, 98, 99`)** and **unsupported revisions (`11, 12, 19, 25`) / unverified live R10** remain undecoded / rejected until independently corroborated.
3. **Native macOS / iOS execution** runs on GitHub Actions (`ios.yml` & `visual-regression`), as Windows has no Xcode toolchain. Physical-device BLE timing with real hardware drains remains a device-level verification step.
