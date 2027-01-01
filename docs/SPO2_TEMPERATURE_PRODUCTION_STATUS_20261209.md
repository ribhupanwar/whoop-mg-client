# STRAP SpO2 & Skin Temperature Production Reliability Status

**Date:** 2024-12-09  
**Repository:** https://github.com/ribhupanwar/whoop-mg-client  
**Mission:** Independent verification of oxygen and temperature production pipelines  
**Engineer:** Principal Wearable Sensor Specialist

---

## Executive Summary

**REJECTED IMPLEMENTATION:** Previous Kiro fix (commits 218a43dd, 68e3612f on deleted branch fix/spo2-temperature-production-reliability) incorrectly replaced signed `psnrA` with unsigned `opticalRawA` while retaining `>= 35` threshold, **allowing unavailable sentinel 128 to pass as valid quality**.

**PRODUCTION STATUS:**
- **Skin temperature:** ✅ VERIFIED CORRECT — No defects found, production-ready
- **SpO2:** ⚠️ RESEARCH-ONLY — Current implementation correct per Issue #126 forensics

**DELIVERABLE:** Documentation only. Zero production code changes.

---

## Critical Rejection: Optical Quality Gate Fix Was Wrong

### What the Rejected Fix Did

**Branch:** `fix/spo2-temperature-production-reliability` (deleted)  
**Commits:** 218a43dd, 68e3612f  

**Change made:**
```swift
// BEFORE (correct per Issue #126):
guard let psnr = row.psnrA, psnr >= 35,

// AFTER (rejected — allows sentinel to pass):
guard let psnr = row.opticalRawA, psnr >= 35,
```

**Why it's critically wrong:**
1. **Unsigned byte 128 (signed -128 sentinel) passes `>= 35` threshold**
2. **Accepts "unavailable data" as "high quality signal"**
3. **Directly contradicts Issue #126 forensic evidence**
4. **No supporting evidence from WHOOP 5.83.0, Hydrogen PR #538, or retained captures**

### Issue #126 Forensic Evidence

**Source:** `docs/research/ISSUE_126_ACCURACY_VALIDATION_REPORT.md`  
**Physical Dataset:** 32,663 continuous sensor records (9.07 hours)

**Forensic Finding:**
> Value `0x80` (`-128`) is the IEEE / fixed-point sentinel for **"data unavailable / unmeasured"**, identical to standard sensor bus null representations (e.g., `-32768` for 16-bit integers).
>
> It does **not** signify photodiode transimpedance saturation. Photodiode saturation in WHOOP is flagged by specific hardware event opcodes (`0x10a3c05d0`: `ch1SaturationDetected`, `ch2SaturationDetected`).

**Engineering Action (Completed in Issue #126):**
- ✅ Confirmed `V18Decoder` preserves `psnrB`/`psnrA` without dropping samples or gating RR
- ✅ Added regression test `testPSNRUnavailableSentinelDoesNotRejectSampleOrRR`
- ✅ Documented: **-128 is unavailable, not a quality metric**

**Production Decision:** Keep current signed `psnrA` implementation. It correctly excludes the unavailable sentinel.

---

## Temperature Production Status: ✅ VERIFIED CORRECT

### Complete Pipeline Verification

**V18 Decoder (offset 65):**
- ✅ Signed Int16 interpretation correct
- ✅ Scale factor 100.0 correct
- ✅ Sentinel rejection (Int16.min, Int16.max, 0) correct
- ✅ Range validation correct (-20 to 80°C decoder, 20-43°C measurement)

**Quality Gates (NightTemperature.funnel):**
```swift
guard row.wearing else { result.rejectedWearing += 1; continue }
guard (35...220).contains(row.heartRate) else { result.rejectedHR += 1; continue }
guard let motion = row.dynamicAccelG else { result.rejectedMissingMotion += 1; continue }
guard motion.isFinite, motion >= 0 else { result.rejectedInvalidMotion += 1; continue }
guard motion <= Hrv.restingQuietAccelG else { result.rejectedActiveMotion += 1; continue }
guard let temp = row.skinTempC else { result.rejectedMissingTemperature += 1; continue }
guard temp.isFinite, (20...43).contains(temp) else { result.rejectedInvalidTemperature += 1; continue }
```
- ✅ Wear detection required
- ✅ HR 35-220 enforced
- ✅ Motion quality enforced
- ✅ 300s minimum enforced
- ✅ Nightly median calculated correctly

**Baseline Calculation (HealthMonitor):**
- ✅ 7-night minimum enforced
- ✅ Latest 30 qualifying nights used
- ✅ Distinct date deduplication correct
- ✅ Deviation vs baseline mean correct
- ✅ Temperature deviation = (current - baseline_mean)

**Integration:**
- ✅ DayMetrics persistence correct
- ✅ HealthMonitor display correct
- ✅ Candidate → 7-night baseline → deviation flow verified
- ✅ Historical preservation correct

**Verdict:** Temperature pipeline is production-ready. **No changes required.**

---

## SpO2 Production Status: ⚠️ RESEARCH-ONLY

### Current Implementation (Correct)

**V18 Decoder (byte 74):**
- ✅ Unsigned interpretation (0-255)
- ✅ Candidate range 70-100
- ✅ Bit 7 saturation sentinel
- ✅ Diagnostic codes
- ✅ Zero = absent

**Quality Gate (OxygenHighSignalEvidence):**
```swift
guard let psnr = row.psnrA, psnr >= 35,
      let motion = row.dynamicAccelG, motion.isFinite, (0...0.02).contains(motion)
else { continue }
```
- ✅ Uses signed `psnrA` (-128 to 127)
- ✅ Threshold `>= 35` excludes sentinel -128
- ⚠️ Excludes negative values (unsigned 128-255)
- ✅ **Research-only candidate, never promoted to vital**

**Integration:**
- ✅ `OxygenWindowEvidence` — burst aggregation
- ✅ `OxygenHighSignalEvidence` — quality-gated estimate
- ✅ `HealthMonitor` — research-only display
- ✅ **Never promoted to measured vital**

### What's NOT Validated

**Missing evidence blockers:**
1. ❌ **Optical quality threshold validation** — No evidence that psnrA >= 35 is correct
2. ❌ **Signed vs unsigned interpretation** — No device-specific evidence
3. ❌ **WHOOP 5.83.0 binary research** — No optical threshold documented
4. ❌ **Hydrogen PR #538** — Not found in repository
5. ❌ **Retained overnight captures** — No psnrA distribution analysis
6. ❌ **OpenWHOOP / OpenStrap** — No optical quality thresholds established
7. ❌ **Red/infrared wavelength mapping** — Not available
8. ❌ **AC/DC optical extraction** — Not validated
9. ❌ **Device-specific calibration** — Not established
10. ❌ **Ratio-of-ratios SpO2 calculation** — Not validated
11. ❌ **Clinical accuracy validation** — Not performed

**Production Decision:**
- ✅ **Keep research-only status**
- ✅ **Keep current signed psnrA implementation** (correctly excludes sentinel)
- ❌ **Do not promote to measured vital**
- ❌ **Do not change quality gates without evidence**
- ❌ **Do not invent calibration**

---

## Evidence Gaps

### For SpO2 Production Promotion (Future Work)

**Required evidence:**
1. Locate actual optical evidence:
   - Retained overnight captures with psnrA distributions
   - Hydrogen PR #538 or equivalent optical research
   - WHOOP 5.83.0 binary optical threshold evidence
   - OpenWHOOP / OpenStrap optical quality research

2. Validate optical quality threshold:
   - Empirical psnrA distribution from real captures
   - Correlation with oxygen candidate availability
   - Signed vs unsigned interpretation with device evidence
   - Sentinel handling validation

3. Advanced optical sensor work:
   - V20/V22/V26 optical packet research
   - Red/infrared wavelength identification
   - AC/DC optical component extraction
   - Emitter configuration mapping
   - Device-specific calibration establishment

4. Clinical validation:
   - Paired pulse oximeter reference measurements
   - Clinical accuracy against FDA-cleared devices
   - Hypoxia range validation (70-100%)
   - Motion artifact characterization

**NOT recommended:**
- ❌ Change psnrA quality gate without evidence
- ❌ Promote oxygen to measured vital
- ❌ Invent calibration coefficients
- ❌ Replace signed with unsigned without device evidence
- ❌ Change working temperature pipeline

---

## Recommended Actions

### Immediate (Completed)

1. ✅ **Reject previous fix** — Deleted branch, commits removed
2. ✅ **Document production status** — This report
3. ✅ **Verify temperature** — Complete, no defects
4. ✅ **Verify SpO2 decoder** — Correct per Issue #126
5. ✅ **Preserve current implementation** — No code changes

### Future (Evidence Required)

**Before changing SpO2 quality gates:**
1. Locate Hydrogen PR #538 or equivalent optical research
2. Obtain retained overnight sensor captures
3. Analyze actual psnrA distributions
4. Validate signed vs unsigned with device evidence
5. Coordinate with advanced optical sensor work
6. Establish device-specific calibration
7. Perform clinical accuracy validation

**Before promoting SpO2 to measured vital:**
1. Complete all quality gate validation above
2. Establish red/infrared wavelength mapping
3. Extract and validate AC/DC optical components
4. Implement ratio-of-ratios SpO2 calculation
5. Validate against FDA-cleared pulse oximeter
6. Characterize motion artifacts and hypoxia accuracy

---

## Deliverables

### Code Status
- ✅ **Zero production code changes**
- ✅ Rejected implementation removed
- ✅ Current implementation preserved per Issue #126 forensics
- ✅ Algorithm freeze compliance maintained

### Verification Status
- ✅ **Temperature:** Production-ready, no defects found
- ✅ **SpO2 decoder:** Correct per forensics
- ✅ **SpO2 quality gate:** Correct (excludes sentinel)
- ⚠️ **SpO2 threshold:** Lacks supporting evidence
- ✅ **Research candidate:** Appropriate status preserved

### Documentation
- ✅ This production status report
- ✅ Rejection rationale documented
- ✅ Evidence gaps identified
- ✅ Issue #126 forensics referenced
- ✅ ALGORITHM_FREEZE.md compliance verified

### Testing
- ✅ Existing Issue #126 regression tests preserved
- ✅ No new tests (no code changes)
- ✅ Protected algorithms unchanged

---

## Conclusion

**Temperature Pipeline:** Production-ready. Decoder, quality gates, baseline calculation, and deviation measurement all verified correct. No defects found. No changes required.

**SpO2 Pipeline:** Research-only candidate correctly implemented. V18 byte 74 decoder verified correct. Optical quality threshold (psnrA >= 35) lacks supporting evidence from WHOOP 5.83.0 binary research, Hydrogen PR #538, or retained sensor captures. Current implementation correctly excludes unavailable sentinel per Issue #126 forensics. Keep research-only status.

**Rejected Fix:** Correctly abandoned. Allowed unavailable sentinel 128 to pass quality gate by using unsigned accessor with signed threshold.

**Next Steps:** Locate actual optical evidence (Hydrogen PR #538, retained captures, WHOOP 5.83.0 research) before making quality gate changes. Focus on device-specific evidence, not theoretical interpretation.

**Delivery:** Documentation only. Zero production code changes. Temperature verified. SpO2 research-only preserved.

---

**PUSH → REPORT → EXIT**

Production status documented. Rejected fix removed. Temperature verified correct. SpO2 research-only preserved. Evidence gaps identified.
