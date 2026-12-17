# V38 — hardware gait producer resolved; general WAD boundary remains separate

Cross-project reconciliation, not a claim to have recovered the original 45-type workout classifier. Reference firmware 50.41.1.0 expanded SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. The parallel #627 report FIRMWARE_GAIT_PRODUCER_TRACE_20261214.md at 0cfc58b5784124c2883de815e837bf7ad56dc187 resolves the normal producer that V33–V37 still treated as open. Fresh independent bounded Thumb reads in this pass confirm:

- 0x4c05c..0x4c066 passes context+0x1540+0x14 to 0x4ec24.
- 0x4ec3c invokes 0x1bf3c with the local buffer; on success 0x4ec48..0x4ec4e loads the packed first four bytes and stores them at subobject+0x4be. This reaches context+0x1a12..0x1a15.
- 0x1c59c..0x1c616 repeatedly samples hardware count using 0x79b0c, calls 0x79b44 for cadence at 0x1c5e0 and 0x79b4c for class at 0x1c5ea. Stores count u16 at +0, raw cadence at +2, activity class at +3. 0x79b44 and 0x79b4c select indirect registers 0x9f and 0xa0 respectively. This provides an exact packed-word writer rather than the earlier unproductive search for a direct STRB at +0xa15.
- TDK InvenSense AN-000478 rev 1.0 section 4.2.4 page 23 (independently inspected original page) defines the matching 0x9c/0x9d second count buffer, 0x9f cadence period register and 0xa0 POWER_ACTIVITY_CLASS. The latter has values 0 unknown, 1 walk, 2 run, others reserved. URL: https://invensense.tdk.com/wp-content/uploads/2024/07/AN-000478_ICM-45605-ICM-45686-User-Guide.pdf . Unknown does not mean stationary; raw period is not steps/minute. The pedometer ODR remains unverified for the installed device and must not be guessed.
- Prior serializers read this exact class offset into R18 inner[55] with >2 mapped to 255, or copy to reference R22 tag 6 inner[17]. No full sport ID or workout boundaries follow. No evidence of the original embedded sensor ROM algorithm or current installed 50.44.1.0 parity.

The normal hardware field producer is no longer an unresolved target. The event 0x4a context publisher and transformed-context routes remain open but are no longer blockers to identifying this *normal* class-byte source. Do not conflate the sensor's unknown/walk/run classification with the general activity taxonomy. #627 already adds native reference diagnostics and regression coverage for the raw values; do not duplicate or override its production/diagnostic changes in #640.

## General WAD priority

The parallel V36/V37 reports already qualify keyed activity result codecs and SIP file-to-HTTP-body construction. These prove separate result and transport paths, not inference placement. The next high-value evidence is outer result ownership and incoming value provenance. Ghidra read at 0x102d9dbe8 failed; no new decompilation obtained. The V37 full-image publisher report is not in the scoped diagnostic list at this check. No reason to run that scanner merely to repeat the resolved normal hardware source.

Existing pinned owner-run tools:
    node tools/research/wad_ipa_result_owners_v36.cjs --self-test
    node tools/research/wad_ipa_result_owners_v36.cjs EXTRACTED_EXECUTABLE
    node tools/research/wad_ipa_post_activity_trace_v37.cjs --self-test
    node tools/research/wad_ipa_post_activity_trace_v37.cjs EXTRACTED_EXECUTABLE

Keep outputs wad-ipa-result-owners-v36.log and wad-ipa-post-activity-v37.log in shared diagnostics. The bridge cannot run these scripts itself. No band connection, new physical replay, model export, firmware write, network request to WHOOP, or scoring changes. This update reconciles actual executable evidence with the other branch and retires an obsolete investigation priority; it is documentation only. Exact original whole-workout detection, 45-type classification and start/end decision logic remain unverified.
