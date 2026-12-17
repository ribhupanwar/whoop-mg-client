# V54 — R21 content reconciliation and storage attribution boundary

Source inspection at prior branch head confirms HistoryDatabase.insertRevisionEvidenceValidated stores raw payload under source/revision/epoch/subsec/sequence. Exact duplicate payloads are skipped; equivalent cross-transport payloads may have distinct durable rows; conflicting same-header payloads are stored separately in revision_evidence_conflict; a newly inserted non-equivalent V21 payload may populate imu_second_summary. Presence of a derived row does not prove consumer execution or valid physiology.

New owner-local audit wad_r21_reconcile_v54.py uses the existing V51 recognized-route CRC pipeline via an optional callback before workout filtering. No vendor CSV required. All selected raw files must replay without a file-level exception; CRC/stream integrity remains separately reported. Retained body equality is exact in memory, not based on partial samples. Counts partition distinct full bodies by primary exact, transport-neutral primary, conflict content, different content at same header, or absent header. Both directions of primary content matching are counted. Source-neutral results are not physical uniqueness. Separately qualify candidate inventory associations only with unique basename, exact file size, and explicit_runtime/owner_confirmed_same_band confidence. A recorded label is not independently authenticated device attribution. Report cross-source matches and unavailable attribution separately. Compare persisted source-specific primary content and count associated summary keys plus seconds with recorded conflicts; no claim summary payload validity or actual consumer use. No timestamps, row contents, source identifiers or per-body digests emitted.

Read-only SQLite temporary copy; require raw and conflict tables; optional inventory/summary tables do not become fabricated empty evidence. Same archive SHA256 must match the V51 audit before comparing denominators. V51 prior result 21556 raw occurrences versus 197 stored rows is not a proven 21359-record loss. This audit has not yet run on the actual private archive.

Validation: seven Python unittest methods passed locally on real in-memory SQLite using source blob 56b4893b1eab39bd7288ec2b59b7d2cc83167e29 and test blob 9b30482e26e9a51def97d6342c229d35f98106ce. Tests cover byte equality, cross-transport union across sources, conflicts, missing headers, attribution guards, invalid storage identity, missing schema, query_only enforcement and empty denominators. Additional V51 callback regression added, not yet executed here; full ZIP/owner Windows integration pending. No production, physiology, firmware, BLE or classifier changes. Keep #640 draft.

Run from research checkout:
    python -m unittest discover -s tools/research -p test_wad_r21_reconcile_v54.py
    python -m unittest tools.research.test_wad_raw_overlap_v51
    python -m tools.research.wad_r21_reconcile_v54 PRIVATE_DIAGNOSTICS.zip

No band connection or vendor API needed. Actual original multi-sport classifier remains unresolved.
