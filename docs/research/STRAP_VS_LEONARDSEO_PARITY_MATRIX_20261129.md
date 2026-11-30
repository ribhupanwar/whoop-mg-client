# STRAP vs LeonardSEO/wearable5.0 — Source-Level Parity Matrix

**Upstream pinned:** `LeonardSEO/wearable5.0` @ `fd3e087970cbff236fee5dae7371b4bda0e6e3d7` (MIT). Reference: `FINDINGS.md` (last updated 2026-11-20), `NOOP_HANDOFF.md`.
**STRAP base:** `origin/main` @ `0f86e041ab6d174d6237ab12eda19acca896503d`.
**Method:** source-level inspection of both trees plus the upstream evidence tiers (own-strap / corpus / apk / noop / constructed). No private captures or personal biometrics are reproduced here. Every "difference" below was checked against the actual STRAP code, not assumed.

Evidence tiers (upstream): **own strap** = one owner's strap vs that owner's WHOOP export; **corpus** = 31,489 public CRC-valid 5/MG frames; **apk** = static analysis of the official Android app; **noop/goose/johga** = community; **constructed** = arithmetic only.

Legend — STRAP status: **[PROD]** production/scored · **[CANDIDATE]** diagnostic/shadow, no score consumer · **[FLAG]** behind a feature flag · **[QUARANTINED]** deliberately not sent.

---

## 1. Already implemented in STRAP (do not duplicate)

| Capability | LeonardSEO evidence | STRAP equivalent (file:line) | Status |
|---|---|---|---|
| SpO₂ byte-82 tri-mode candidate (70–100 %, 0x80 saturated, other = diagnostic) | §13 own strap + corpus, r=0.80, 0.53 % | `whoop/records.py:218-236` `decode_spo2_candidate`; `ios/Strap/Protocol/V18Record.swift:207-223` `spo2Candidate` | [CANDIDATE] |
| R-R unit = **milliseconds** (not 1/1024 s) | §8 corpus, 0.996 over 166,882 records | `whoop/records.py:255-274` (int16 ms, 200–3000); `V18Record.swift:234-257` | [PROD] |
| HRV RMSSD with artifact/ectopic rejection + coverage gates | §12/§18 own strap, 1.60 ms, r=0.89 | `whoop/metrics.py:40-90,164-259`; `ios/Strap/Analysis/Hrv.swift:28-191,465-638` | [PROD] |
| RHR = median of rolling means (not minimum) | §18 own strap (RHR 4.6 bpm low, constant) | `whoop/metrics.py:805-850`; `Hrv.swift:691-715` | [PROD] |
| Respiratory rate from R-R tachogram (spectral, SNR gate) | §15 corpus, 0.16/min, r=0.77 | `whoop/health.py:1378-1607`; `ios/Strap/Analysis/Respiration.swift:22-333` | [PROD] |
| Sleep onset/wake/lifecycle (actigraphy + HR drop, band-state confirm, bathroom resumption) | §18 own strap, onset lag 13.9 min | `ios/Strap/Analysis/SleepDetect.swift`; `SleepSession.swift`; `AppStore.swift:309-380` | [PROD] |
| Recovery composite (baseline-relative, ≥7-day warmup) | §18 (WHOOP computes server-side; REC-L 4.3) | `ios/Strap/Analysis/Recovery.swift:22-92`; `whoop/health.py:1217-1273` | [PROD] |
| Strain (TRIMP + reverse-engineered WHOOP curve) + Karvonen HR zones | §18 (zones 40/60/70/80/90 % HRR) | `WhoopDerivedStrain.swift`; `Hrv.swift:732-815`; `Karvonen.swift` | [PROD]/[CANDIDATE-derived] |
| Sleep need/debt (14-night Kitamura model, 2 h cap) | §18 (baseline+debt+strain+nap) | `ios/Strap/SleepCoach.swift:53-213`; `whoop/health.py:1673-1719` | [PROD] |
| Commit-before-ACK + SQLite WAL + replay dedup | §17 own strap (reread) | `Band/HistoryDatabase.swift:6-201`; `BandLink.swift:2718-2755`; `HistoricalArchiveWriter.swift` | [PROD] |
| IMU R21 accel scale 4096 LSB/g, gyro 2000/32768 dps | §18 corpus, 1.003 g | `whoop/records.py:48-59,411-492`; `Gen5IMUBuffer.swift:69-86` | [CANDIDATE/diagnostic] |
| ECG R16/R17 passive decode | §9 corpus, 81 records | `ios/Strap/Protocol/MGEcgPacket.swift:5-100` | [CANDIDATE/diagnostic] |

**Conclusion:** the decoder-level and core physiology surface is at parity. The byte-82 candidate, RR-in-ms, HRV/RHR, RR-tachogram respiration, sleep lifecycle, recovery, commit-before-ACK durability and IMU scaling all exist and match the upstream evidence. **No decoder duplication is warranted.**

---

## 2. Differences and genuinely-missing, evidence-supported items

| # | Topic | Upstream (LeonardSEO) | STRAP current | Difference | Validation status | Proposed action | Risk |
|---|---|---|---|---|---|---|---|
| D1 | **SpO₂ window aggregation** | §13/§18: median of valid seconds per 30 s burst, ≥5 valid; nightly = median of window medians; 30 s bursts every 1,200 s | `health.spo2_candidate_summary` uses **mean** over all in-band seconds (`health.py:1623-1654`); no burst/window structure; `OxygenWindowEvidence` (median ≥5 s) exists but is not the nightly summary (`Recovery.swift:239-277`) | STRAP nightly candidate uses a mean (outlier-sensitive) and ignores the burst schedule | Upstream **own strap** validated (12 nights) | **Implemented (this PR):** new candidate module `whoop/spo2_windows.py` (median-of-valid-seconds per burst, ≥5 valid) + `tests/test_spo2_windows.py`. Additive, candidate-only, no decoder change. | Low — new files, no production consumer |
| D2 | **Native respiratory `inner[35]` candidate** | §15 (R-R tachogram is the validated path) | Absent on `main`; **added by PR #376** (`nativeRespRateRPM`, `native_resp_rate_rpm`) | Already covered by an active PR | Upstream: native byte not validated; R-R path is | **Defer to #376** — do not duplicate | — |
| D3 | **HR zones lower bound** | §18: WHOOP zones are 40/60/70/80/90 % HRR | `Karvonen.swift:16-22` uses 50/60/70/80/90/100 % | First lower bound 50 % vs 40 % | Upstream **own strap** measured (96–99 % on 3 workouts) | **Do not change** — owner approval required for user-facing zones | High (user-facing) |
| D4 | **Sleep-onset lag** | §18: band-state onset lags WHOOP by ~14.1 min (SD 1.5), near-constant | Onset from actigraphy + HR settling, no fixed offset | STRAP does not apply a fixed lag | Upstream own strap, one wearer | **Do not hardcode** a wearer-specific offset | High (fabrication risk) |
| D5 | **RHR systematic offset** | §18: RHR 4.6 bpm low, ~constant (1.2 after shift) | No universal correction | None applied | Upstream own strap, one wearer | **Do not add** a universal correction without independent evidence | High (fabrication risk) |
| D6 | **Historical flash reread / SET_READ_POINTER (33)** | §17 own strap: re-read trimmed history via moved-trim ACK | Not implemented; destructive cmds quarantined (`constants.py:77`) | Reread absent by design | Upstream own strap, one strap | **Keep quarantined** — requires separate explicit authorization + device test | High (destructive) |
| D7 | **Sleep debt factor (1/2 vs 9/14)** | §18: debt = ½ or 9/14 of shortfall, capped 7,668,000 ms; which applies is open | Kitamura 14-night model, 2 h cap | Different debt model | Upstream **Measured**, one wearer, factor unresolved | **No change** — unresolved upstream, no held-out STRAP benchmark | Medium |
| D8 | **Optical HR R20/R26** | §4/§14/§16: R20 validated resting only; R26 fails awake/moving; acceptance filter | `V26PulseEvidence` autocorrelation candidate; R20 diagnostic | No production optical HR | Upstream: candidate, motion-limited | **Keep candidate** — no production promotion | Low |
| D9 | **R21 gyro / R22 v9 / R26 units / Rev10** | §6/README: **Open** | Decoded for diagnostics, units unverified | Both open | Upstream **Open** | **Research only** — no scored use | Low |

---

## 3. Benchmark results (identical inputs)

- **SpO₂ aggregation (this PR):** unit-tested on synthetic second streams (`tests/test_spo2_windows.py`, 7 tests): median-not-mean, ≥5-valid gate, status/sentinel exclusion, burst-gap splitting, median-of-window-medians. 64/64 selected Python tests pass locally (new + protected sleep/resp/steps/hrv/rr suites).
- **Recovery / HRV / RHR / respiration:** no new benchmark produced here. Upstream reports (12 paired nights, one wearer) are **Measured**, not settled; STRAP's production algorithms are already at parity and are protected. A chronological held-out comparison requires the retained private captures and is out of scope for this environment. PR #376 reports a 308-cycle chronological comparison (STRAP MAE 7.72 vs GenieMax 9.91) for the GenieMax track.
- **Native CI:** the six protocol matrix jobs + protected-algorithm guard run on this PR (see §6). Local Windows cannot run the iOS/watchOS simulator jobs; those are reported from GitHub Actions only.

---

## 4. Remaining reverse-engineering questions (upstream Open)

1. Which sleep-debt factor (½ vs 9/14) WHOOP applies, and what selects it (§18).
2. R21 gyroscope scale, R22 v9 channel mapping, R26 sample units, Rev10 layout (README D9/H5).
3. Which R20 LED source is red vs infrared, and the SpO₂ calibration curve (§5) — not needed while byte 82 is read directly.
4. Whether trimmed pages sent after the first sync are re-scored by WHOOP (§17).
5. Sleep stages (not attempted upstream; export holds per-stage minutes).
6. Physical scale / sample rate of R16/R17 ECG (§9).

---

## 5. Compliance

- Upstream MIT; attribution retained (this doc + module header cite the pinned commit). No upstream source copied verbatim; the aggregation is independently written from the documented method.
- No private captures, personal golden results, or fabricated coefficients committed.
- No destructive/undocumented commands added; SET_READ_POINTER stays quarantined.
- No writes to active PR branches (#376 untouched); this change is isolated to new files on `feat/leonardseo-spo2-window-candidate`.
- Experimental value remains a **candidate** behind existing candidate/flag status; no production metric changes.