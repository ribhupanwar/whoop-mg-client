# V297–V300 native R21 physical input audit

15 December 2026. Actual read-only replay of an existing owner-shared MG capture through the new independent JS inbound AA01 CRC reassembler, exact logged-frame witness, strict R21 qualification, native 100 Hz g/deg/s scaling, continuity partition and 50 Hz pair-average adapter. The capture is not exercise-labeled. No raw bytes or absolute timestamps committed. No live BLE commands sent.

```json
{
  "scope": "CRC-reassembled live R21 clock and units adapter; no fitted native classifier",
  "crcValidFrames": 20,
  "liveR21": 12,
  "headers": 12,
  "accelVectors": 1198,
  "gyroVectors": 1198,
  "accelRailVectors": 0,
  "gyroRailVectors": 4,
  "contiguousTimePairs": 11,
  "consecutiveIndexPairs": 11,
  "qualification": {
    "partial": 2,
    "qualified": 10
  },
  "qualifiedRunSeconds": [
    10
  ],
  "downsampledRows": 500,
  "tenSecondWindows": 1,
  "domain": "mg-live-r21-50hz-pairmean-g-dps",
  "labelsEmitted": 0,
  "countsEmitted": 0,
  "workoutsPersisted": 0
}
```

The numeric adapter is a domain-specific input contract, not permission to transfer a RecoFit or uLift classifier. Partial, saturated, configuration-mismatched and discontinuous frames cannot bridge. Ten-second windows are nonoverlapping, not counts of independent participants. Production label/count outputs remain absent. Native physical classification and an independent held-out cohort remain unqualified.

Run: `node tools/research_activity_native_domain_v300.cjs PRIVATE_CAPTURE.jsonl`. Node tests pending CI.
