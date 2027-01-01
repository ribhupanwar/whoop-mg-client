"""Read-only R22 tag-5/R26 ring-copy comparison on attributed archive rows.

The pinned 50.41.1.0 writers copy the same 68-byte suffix of a ring
entry. This diagnostic does not establish capture firmware, record identity,
clock alignment, freshness, or physiological validity.
"""
from __future__ import annotations

import sqlite3


_QUERY = """
WITH candidates AS (
    SELECT e.revision,
           CASE e.revision WHEN 22 THEN substr(e.payload,16,68)
                           ELSE substr(e.payload,8,68) END AS block,
           EXISTS (SELECT 1 FROM revision_evidence_conflict c
                   WHERE c.source=e.source AND c.revision=e.revision
                     AND c.packet_type=47 AND c.epoch=e.epoch
                     AND c.subsec=e.subsec AND c.sequence=e.sequence) AS conflict
    FROM revision_evidence e
    WHERE e.source=? AND e.epoch>0 AND e.subsec>=0 AND e.subsec<32768
      AND ((e.revision=22 AND length(e.payload)=176
            AND substr(e.payload,1,2)=X'2F16'
            AND substr(e.payload,14,2)=X'0500')
        OR (e.revision=26 AND length(e.payload)=76
            AND substr(e.payload,1,2)=X'2F1A'))
), grouped AS (
    SELECT revision, substr(block,1,8) AS prefix,
           count(*) AS observations, count(DISTINCT block) AS variants,
           min(block) AS block, max(conflict) AS conflict
    FROM candidates
    WHERE substr(block,1,4)<>zeroblob(4)
      AND substr(block,6,1)<X'80'
    GROUP BY revision, prefix
), keys AS (
    SELECT DISTINCT prefix FROM grouped
), classified AS (
    SELECT CASE
        WHEN coalesce(a.conflict,0) OR coalesce(b.conflict,0) THEN 'recorded_conflict'
        WHEN coalesce(a.variants,0)>1 OR coalesce(b.variants,0)>1 THEN 'ambiguous_prefix'
        WHEN a.revision IS NULL THEN 'r26_only'
        WHEN b.revision IS NULL THEN 'r22_only'
        WHEN a.block=b.block THEN 'exact_68_byte_match'
        WHEN substr(a.block,1,67)=substr(b.block,1,67) THEN 'processing_byte_only_mismatch'
        ELSE 'other_payload_mismatch' END AS outcome,
        coalesce(a.observations,0) AS r22_rows,
        coalesce(b.observations,0) AS r26_rows
    FROM keys k
    LEFT JOIN grouped a ON a.prefix=k.prefix AND a.revision=22
    LEFT JOIN grouped b ON b.prefix=k.prefix AND b.revision=26
)
SELECT outcome, count(*), sum(r22_rows), sum(r26_rows)
FROM classified GROUP BY outcome
"""


_OUTCOMES = (
    "exact_68_byte_match", "processing_byte_only_mismatch", "other_payload_mismatch",
    "ambiguous_prefix", "recorded_conflict", "r22_only", "r26_only",
)


def summarize_pip_ring_parity(conn: sqlite3.Connection, source: str) -> dict:
    """Compare raw embedded prefixes, never the outer R22 timestamp.

    Aggregate only; repeated identical ring copies count once per raw prefix.
    Ambiguous prefix groups and recorded envelope conflicts take precedence.
    The source is already selected by the archive replay caller. This function
    does not revalidate capture CRC or source attribution.
    """
    if not isinstance(source, str) or not source.strip():
        raise ValueError("a selected archive source is required")
    outcomes = {key: {"prefixes": 0, "r22_rows": 0, "r26_rows": 0} for key in _OUTCOMES}
    for outcome, prefixes, r22_rows, r26_rows in conn.execute(_QUERY, (source,)):
        outcomes[outcome] = {"prefixes": prefixes, "r22_rows": r22_rows, "r26_rows": r26_rows}
    return {
        "reference_firmware": "50.41.1.0",
        "capture_firmware_equivalence_verified": False,
        "comparison_scope": "selected_archive_source_raw_embedded_prefix",
        "physical_record_identity_verified": False,
        "outcomes": outcomes,
    }
