"""Authoritative registry of every WHOOP Gen5 historical-record revision.

One table, one meaning per revision. The registry is the single source of truth
the verification harness uses to decide, for a given inner packet, whether a
frame is a *known revision with a verified decoder*, a *diagnostics-only*
record, a *vendor alias*, or *unsupported*. It never invents layout bytes: a
revision is only marked ``production`` when an existing production decoder and
a retained hardware capture both back it, and every unverified entry says so.

Evidence vocabulary
-------------------
``observed_hardware``
    At least one CRC-validated frame of this revision exists in a retained
    capture *and* a decoder reconstructs it deterministically.
``reference_derived``
    Layout comes from OpenStrap/NOOP/Ghidra evidence, not from a retained
    frame of this exact revision on this hardware. Synthetic fixtures only.
``vendor_alias``
    The vendor binary labels the same 1 Hz summary differently; no
    revision-tagged frame of this value was observed in retained captures.
``unsupported``
    No decoder, no layout, no retained frame. Never guess.

Support vocabulary
------------------
``production``
    Feeds a scored physiological consumer (HRV/RHR/recovery/sleep/steps/...).
``diagnostics_only``
    Decoded and persisted as raw evidence, but no scored consumer.
``research_only``
    Decoded behind the research namespace; outputs are not scored.
``passive_only``
    Passive raw/candidate evidence only; no routable qualified decoder.
``alias``
    Resolves to another revision's decoder; the numeric value is not a layout.
``unsupported``
    Recognized as a revision number, but no decoder exists.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Callable

from . import records


@dataclass(frozen=True)
class RevisionSpec:
    revision: int
    label: str
    family: str
    transport_packet_types: tuple[int, ...]
    expected_inner_length: int | None
    decode: Callable[[bytes], object] | None
    evidence: str
    support: str
    availability: tuple[str, ...]
    alias_of: int | None = None
    parent_revision: int | None = None
    notes: str = ""

    @property
    def is_implemented(self) -> bool:
        """Whether this exact top-level on-wire revision has a decoder.

        Nested layouts (R22 tag 9) and vendor naming aliases are not top-level
        decoder support and must never be used to re-tag arbitrary packets.
        """
        return self.decode is not None and self.parent_revision is None and self.alias_of is None

    @property
    def is_scored(self) -> bool:
        return self.support == "production"


_CONSUMERS: dict[int, tuple[str, ...]] = {
    18: (
        "whoop.metrics.hrv_from_rr",
        "whoop.metrics.resting_heart_rate",
        "whoop.steps.step_total",
        "whoop.health (Recovery/Sleep/RHR/HRV)",
    ),
    20: ("whoop.records.V20DrainQuality",),
    21: ("whoop.raw_pipeline_diagnostics.RawPipelineAudit",),
}


def _r22_v9(inner: bytes):
    """R22 revision 9 = the v9/sub0 queued-optical sub-layout of V22."""
    record = records.decode_v22(inner)
    if record is None:
        return None
    # An opaque R22 wrapper (including v8 and nonzero subversions) is not
    # a successfully decoded v9/sub0 nested record.
    return record.queued_optical


REGISTRY: dict[int, RevisionSpec] = {
    9: RevisionSpec(
        revision=9,
        label="R22 v9/sub0 queued optical",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=records.V22_INNER_LEN,
        decode=_r22_v9,
        evidence="reference_derived",
        support="research_only",
        availability=("optical",),
        parent_revision=22,
        notes=(
            "Nested R22 tag-9/sub0 queued-optical layout from OpenStrap/NOOP. "
            "It is not evidence for a top-level revision-9 packet."
        ),
    ),
    10: RevisionSpec(
        revision=10,
        label="Rev10 legacy raw (RawDataRev10)",
        family="gen5-live-raw",
        transport_packet_types=(0x28, 0x2B),
        expected_inner_length=1932,
        decode=None,
        evidence="reference_derived",
        support="passive_only",
        availability=("heart_rate", "motion"),
        notes=(
            "Ghidra layout exists and Swift Gen5R10RawCandidate stores it passively. "
            "Python r10_wire_candidate now mirrors the static Swift shape for offline research. "
            "No qualified routing or physical Rev10 frame in retained captures."
        ),
    ),
    11: RevisionSpec(
        revision=11,
        label="R11 static optical parser body (wire identity unqualified)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="reference_derived",
        support="unsupported",
        availability=(),
        notes=(
            "5.83.0 IPA static parser-body evidence: 1909 bytes plus 0-3 zero padding bytes. "
            "r11_body_evidence decodes a caller-qualified body, not a top-level Gen5 frame. "
            "Do not infer a BLE body start or reuse WHOOP 4 framing."
        ),
    ),
    12: RevisionSpec(
        revision=12,
        label="Revision 12 (undocumented)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="unsupported",
        support="unsupported",
        availability=(),
        notes="No layout, no decoder, no retained frame. Never guess offsets.",
    ),
    16: RevisionSpec(
        revision=16,
        label="R16 raw ECG (18-bit + lead I/Q)",
        family="gen5-ecg",
        transport_packet_types=(0x2F, 0x2B),
        expected_inner_length=records.R16_MIN_INNER_LEN,
        decode=records.decode_r16,
        evidence="reference_derived",
        support="diagnostics_only",
        availability=("ecg",),
        notes="Voltage calibration unverified; samples kept as native codes.",
    ),
    17: RevisionSpec(
        revision=17,
        label="R17 filtered ECG / HRV candidate",
        family="gen5-ecg",
        transport_packet_types=(0x2F, 0x2B),
        expected_inner_length=records.R17_FIXED_LEN,
        decode=records.decode_r17,
        evidence="observed_hardware",
        support="diagnostics_only",
        availability=("ecg", "hrv_raw"),
        notes=(
            "CRC-validated live R17 packets exist in retained local captures. "
            "HRV-related word stays raw; units remain unresolved (NOOP PROTOCOL_ECG)."
        ),
    ),
    18: RevisionSpec(
        revision=18,
        label="V18 1 Hz biometric summary",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=records.V18_INNER_LEN,
        decode=records.decode_v18,
        evidence="observed_hardware",
        support="production",
        availability=("heart_rate", "rr", "optical_diag", "temperature", "motion", "steps", "spo2_candidate"),
        notes="The only revision that becomes a scored 1 Hz physiological sample.",
    ),
    19: RevisionSpec(
        revision=19,
        label="Revision 19 (undocumented)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="unsupported",
        support="unsupported",
        availability=(),
        notes="No layout, no decoder, no retained frame. Never guess offsets.",
    ),
    20: RevisionSpec(
        revision=20,
        label="V20 five-block optical",
        family="gen5-optical",
        transport_packet_types=(0x2F,),
        expected_inner_length=records.V20_INNER_LEN,
        decode=records.decode_v20,
        evidence="observed_hardware",
        support="diagnostics_only",
        availability=("optical",),
        notes="Optical channel identity and ADC calibration unverified.",
    ),
    21: RevisionSpec(
        revision=21,
        label="V21 100 Hz six-axis IMU",
        family="gen5-imu",
        transport_packet_types=(0x2F, 0x2B),
        expected_inner_length=records.V21_INNER_LEN,
        decode=records.decode_v21,
        evidence="observed_hardware",
        support="diagnostics_only",
        availability=("motion",),
        notes="Gyro scale / cadence unverified for scored use.",
    ),
    22: RevisionSpec(
        revision=22,
        label="V22 tagged research telemetry",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=records.V22_INNER_LEN,
        decode=records.decode_v22,
        evidence="reference_derived",
        support="research_only",
        availability=("optical", "motion"),
        notes="Reference tags 1..6 and v9/sub0; v8 and unknown subversions remain opaque. No retained physical V22 in the audited corpus.",
    ),
    24: RevisionSpec(
        revision=24,
        label="R24 Processed Steps Data (vendor category; wire layout unqualified)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="reference_derived",
        support="unsupported",
        availability=(),
        notes=(
            "5.83.0 IPA names Processed Steps Data (R24). A vendor label is not "
            "proof of V18 layout equivalence. No verified Gen5 R24 body. "
            "WHOOP 4 R24 layout is not usable for WHOOP 5.0/MG."
        ),
    ),
    25: RevisionSpec(
        revision=25,
        label="Revision 25 (undocumented)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="unsupported",
        support="unsupported",
        availability=(),
        notes="No layout, no decoder, no retained frame. Never guess offsets.",
    ),
    26: RevisionSpec(
        revision=26,
        label="V26 25-sample optical waveform",
        family="gen5-optical",
        transport_packet_types=(0x2F,),
        expected_inner_length=records.V26_INNER_LEN,
        decode=records.decode_v26,
        evidence="observed_hardware",
        support="diagnostics_only",
        availability=("optical",),
        notes="Delta-coded optical evidence; pulse/respiration estimators are research-only.",
    ),
    28: RevisionSpec(
        revision=28,
        label="R28 Spectrum Information Packet (vendor category)",
        family="gen5-historical",
        transport_packet_types=(0x2F,),
        expected_inner_length=None,
        decode=None,
        evidence="reference_derived",
        support="unsupported",
        availability=(),
        notes=(
            "5.83.0 IPA sensor category and SIP upload request are identified. "
            "No established Gen5 body offsets, length, physical units or captured frame."
        ),
    ),
}

# Existing structured archive allowlist mirrors the native persistence policy.
# Inclusion (notably R24) does NOT establish a qualified decoder or body schema.
# Do not change archive routing here; unsupported wire bytes remain evidence.
ARCHIVE_REVISIONS: frozenset[int] = frozenset(
    {16, 17, 18, 20, 21, 22, 24, 26}
)

# Revisions that are genuinely implemented somewhere in this repository.
IMPLEMENTED_REVISIONS: frozenset[int] = frozenset(
    rev for rev, spec in REGISTRY.items() if spec.is_implemented
)

SUPPORTED_SCORED: frozenset[int] = frozenset(
    rev for rev, spec in REGISTRY.items() if spec.is_scored
)


def spec_for(revision: int) -> RevisionSpec | None:
    return REGISTRY.get(revision)


def resolve(revision: int) -> RevisionSpec | None:
    """Follow a vendor alias to the layout that actually decodes the frame."""
    spec = REGISTRY.get(revision)
    while spec is not None and spec.alias_of is not None:
        spec = REGISTRY.get(spec.alias_of)
    return spec


def consumers_for(revision: int) -> tuple[str, ...]:
    return _CONSUMERS.get(revision, ())


def registry_rows() -> list[dict]:
    """Serializable one-row-per-revision table for reports and tests."""
    rows: list[dict] = []
    for revision in sorted(REGISTRY):
        spec = REGISTRY[revision]
        rows.append(
            {
                "revision": revision,
                "label": spec.label,
                "family": spec.family,
                "transport_packet_types": [f"0x{p:02X}" for p in spec.transport_packet_types],
                "expected_inner_length": spec.expected_inner_length,
                "implemented": spec.is_implemented,
                "evidence": spec.evidence,
                "support": spec.support,
                "scored": spec.is_scored,
                "alias_of": spec.alias_of,
                "parent_revision": spec.parent_revision,
                "availability": list(spec.availability),
                "consumers": list(consumers_for(revision)),
                "notes": spec.notes,
            }
        )
    return rows
