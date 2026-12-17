# V32 — original general-activity producer evidence and MG event census

## Exact IPA provenance and eliminated false leads

STRAP-PC reported a ready read-only WHOOP 5.83.0 build 805928 project. The reused completed job 95754227e5b446b58961e3202f3594c1 verified executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and 210,741 indexed functions. No full reanalysis, model extraction, or vendor network calls were made.

Re-read the complete retained ipa-activity-index.log and ipa-activity-owners.log via bounded diagnostic windows. They identify the same executable hash. These are retained reports, not a new full binary scan. Their field-record owners establish:

- autoActivityRecs: WhoopAI.WhoopAiFeatureFlags (descriptor 0x10a94f99c), WhoopDesign.DesignSystemFeatureFlag (0x10a9a22f8), WhoopAIInsights.AIInsightsFeatureFlags (0x10a9e8438).
- startGhostActivity: WhoopAI.AIConversationViewAnalyticsEvent (0x10a94f024), AIChatDomain.AIChatAnalyticsAction (0x10a9dec40).
- saveWADActivity: WhoopDataSyncing.ProcessNowFeature (0x10a985814), an enum alongside sleep processing, add/edit activity and strength-trainer save contexts.

These field names are not evidence of executable sport inference. The separate detection/classification preferences and result DTOs remain as documented in V31. A fresh complete Mach-O inventory returned 22 binaries including the main app and two extensions; no separately named general sport-classifier framework was found. This does not exclude embedded code, downloaded assets, or server inference. The retained motion asset inventory is specific to the known CoreML bundle, not an exhaustive negative model search. A larger new ZIP member page request failed; no new full asset enumeration claimed. Seven target/control function reads failed, including previously readable 0x106ac0640, showing the current decompile-query route is unreliable rather than proving missing functions.

Official WHOOP documentation describes separate detection and classification behavior. The public workout API exposes sport_name, start/end, created_at/updated_at and score state. Its sample retains a legacy sport_id whose example value is inconsistent with its sport table; use the documented current name field rather than inferring labels from that example. A returned workout result or webhook proves server-side availability, not server-side model execution or the first visible classification time. Public API references:
- https://developer.whoop.com/docs/developing/user-data/workout/
- https://developer.whoop.com/api/
- https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection

The owner's my_whoop_data_2026_12_12.zip exists in scoped diagnostics inventory and contains workouts.csv (8,308 uncompressed bytes), but the archive member reader is restricted to authorized diagnostic content and no corresponding Library file was found. No workout rows were read or assumed; no raw personal data committed.

## Firmware follow-up

Pinned reference expanded firmware 50.41.1.0 SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80, base-zero Ghidra import, 1,828 indexed functions. Runtime mapping and equivalence to the installed 50.44.1.0 remain unverified. Re-read firmware-gait-writers.log: the bounded static scan found zero direct class-byte store candidates, one tuple store candidate not covering the class byte, 11 tuple loads and two context-pointer load sites. This is not proof that no indirect or packed producer exists.

New direct Thumb reads at file offsets:
- 0x4c072..0x4c080: load the context pointer, read the u16 at +0x1a12 and pass it to a callee with r0=0x60. This is a reader, not a gait-class writer.
- 0x47482..0x47486: write a pointer from an object into the known context pointer slot.
- 0x476d8..0x476fa: read that slot, store a byte to context +0x1a40, and conditionally call the known processing routine 0x58dd8. This does not write +0x1a15.
The three requested function lookups were unindexed; only direct instruction evidence is claimed. No gait-to-sport mapping or firmware modification.

## Actual physical MG capture event census

Added tools/research/activity_wire_census_v32.py and five local unittest methods. The tool uses the existing strict AA01 reassembler, counts raw packet IDs and u16 event IDs (inner offset 2 for type 0x30), compares the event-ID histogram with the capture decoder log, and exports aggregate-only counts. Event ID layout verified against whoop/packets.py blob 3779fc2ce8a42c6a1cf2576ce8c0dc6f6bee8872. Known event name annotations are a deliberately limited dictionary, not a full event decoder. Unrecognized values remain numeric. The tests cover malformed and empty frames, full u16 IDs, unknown events, mismatch rejection and wrapper behavior. All five passed. Tested blobs 08c70a53df30537ca49d0a2a9b31a175891959c5 and 70b350fa8d274dbe29c1007202e3aee83f6125d3.

Executed the tested module against the same three private MG captures through the local copy of V20's CRC16/CRC32 reassembly routines. Exact reassembled frame-to-log match. No new physical session; do not add these counts to prior V20–V30 replay totals.

| Raw packet type (decimal) | Office | First wrist probe | Successful wrist probe | Total |
|---|---:|---:|---:|---:|
| 36 | 8 | 8 | 8 | 24 |
| 40 | 0 | 0 | 6 | 6 |
| 43 | 0 | 0 | 31 | 31 |
| 47 | 15 | 0 | 0 | 15 |
| 48 | 18 | 6 | 7 | 31 |
| 49 | 6 | 0 | 0 | 6 |
| 50 | 24 | 0 | 0 | 24 |
| 51/52 | 0 | 0 | 0 | 0 |
| Total | 71 | 14 | 52 | 137 |

| Raw event ID | Count | Existing interpretation |
|---|---:|---|
| 9 | 1 | Wrist on |
| 12 | 1 | BLE connection down |
| 14 | 8 | Double tap |
| 123 | 3 | Generic firmware event |
| 124 | 18 | Unresolved |

Raw/decoded event-ID histograms match in all three captures. Generic events 123/124 are not proven sport events or proven irrelevant; no event-body semantic claim. These are unlabeled office/wrist probes and cannot establish event absence during actual workouts or exclusive server-side classification. No completed sports session or true onset/end available.

Reproduce from repository root:
    python -m unittest discover -s tools/research -p test_activity_wire_census_v32.py
    python -m tools.research.activity_wire_census_v32 PRIVATE_CAPTURE.jsonl

Only the isolated test and real-frame report functions were run locally; the full repo CLI/native app CI is separate. No original general sport model, threshold, final repetition aggregation, or sport classification accuracy recovered this turn. No change to production BLE, sleep, recovery, strain, HRV, storage, scoring or workout behavior. Next evidence gate: trace unknown event payloads with a controlled, labeled owner-approved activity capture and compare independently observed start/end/first result appearance against the original app's authorized results. A paired result alone is not proof of the processor location. Keep draft.
