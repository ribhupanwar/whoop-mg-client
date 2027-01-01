"""Non-retroactive per-session firmware provenance ledger.

Records firmware/sigproc versions strictly when explicitly observed from
``client_hello`` or ``boot_device_info``. Queries for timestamps prior to the
first observation (or after an explicit ``unknown_gap`` boundary) return
``None`` — historical records are never retroactively attributed.
"""

from __future__ import annotations

from dataclasses import dataclass
import math
from typing import Any

VALID_SOURCES = frozenset({"client_hello", "boot_device_info", "unknown_gap"})


def _valid_unix(value: float) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        raise ValueError("observed_unix must be a finite, nonnegative number")
    return float(value)


def _valid_version(value: str | None, *, allow_none: bool) -> str | None:
    if value is None:
        if allow_none:
            return None
        raise ValueError("firmware_version is required for observed firmware entries")
    if not isinstance(value, str):
        raise ValueError("version must be a string")
    cleaned = value.strip()
    if not cleaned:
        if allow_none:
            return None
        raise ValueError("firmware_version must not be empty")
    return cleaned


@dataclass(frozen=True)
class FirmwareProvenanceEntry:
    observed_unix: float
    firmware_version: str | None
    sigproc_version: str | None
    source: str

    def __post_init__(self) -> None:
        object.__setattr__(self, "observed_unix", _valid_unix(self.observed_unix))
        if self.source not in VALID_SOURCES:
            raise ValueError(f"unsupported provenance source: {self.source!r}")
        if self.source == "unknown_gap":
            object.__setattr__(self, "firmware_version", None)
            object.__setattr__(self, "sigproc_version", None)
        else:
            object.__setattr__(self, "firmware_version", _valid_version(self.firmware_version, allow_none=False))
            object.__setattr__(self, "sigproc_version", _valid_version(self.sigproc_version, allow_none=True))

    def to_dict(self) -> dict[str, Any]:
        return {
            "observed_unix": self.observed_unix,
            "firmware_version": self.firmware_version,
            "sigproc_version": self.sigproc_version,
            "source": self.source,
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> FirmwareProvenanceEntry:
        return cls(
            observed_unix=raw["observed_unix"],
            firmware_version=raw.get("firmware_version"),
            sigproc_version=raw.get("sigproc_version"),
            source=raw["source"],
        )


class FirmwareProvenanceLedger:
    """Append-only chronological firmware observations (never stores device IDs or secrets)."""

    SCHEMA_VERSION = "firmware_provenance_ledger/v1"

    def __init__(self, entries: list[FirmwareProvenanceEntry] | None = None) -> None:
        self._entries: list[FirmwareProvenanceEntry] = []
        if entries:
            for entry in entries:
                self.record(entry)

    @property
    def entries(self) -> tuple[FirmwareProvenanceEntry, ...]:
        return tuple(self._entries)

    def record(self, entry: FirmwareProvenanceEntry) -> None:
        if (
            self._entries
            and self._entries[-1].firmware_version == entry.firmware_version
            and self._entries[-1].sigproc_version == entry.sigproc_version
            and self._entries[-1].source == entry.source
            and entry.observed_unix >= self._entries[-1].observed_unix
        ):
            # Collapse consecutive identical state observations to keep exports compact.
            return
        self._entries.append(entry)
        self._entries.sort(key=lambda e: e.observed_unix)

    def observe(
        self,
        *,
        observed_unix: float,
        firmware_version: str,
        sigproc_version: str | None = None,
        source: str = "client_hello",
    ) -> FirmwareProvenanceEntry:
        entry = FirmwareProvenanceEntry(
            observed_unix=observed_unix,
            firmware_version=firmware_version,
            sigproc_version=sigproc_version,
            source=source,
        )
        self.record(entry)
        return entry

    def mark_unknown_gap(self, *, observed_unix: float) -> FirmwareProvenanceEntry:
        entry = FirmwareProvenanceEntry(
            observed_unix=observed_unix,
            firmware_version=None,
            sigproc_version=None,
            source="unknown_gap",
        )
        self.record(entry)
        return entry

    def resolve(self, unix: float) -> FirmwareProvenanceEntry | None:
        """Return the active firmware observation at ``unix``, or ``None`` if unknown.

        Never retroactively attributes timestamps earlier than the first observation.
        """
        ts = _valid_unix(unix)
        active: FirmwareProvenanceEntry | None = None
        for entry in self._entries:
            if entry.observed_unix > ts:
                break
            active = entry
        if active is None or active.source == "unknown_gap":
            return None
        return active

    def to_dict(self) -> dict[str, Any]:
        return {
            "schema": self.SCHEMA_VERSION,
            "retroactive_guessing": False,
            "entries": [e.to_dict() for e in self._entries],
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> FirmwareProvenanceLedger:
        if raw.get("schema") != cls.SCHEMA_VERSION:
            raise ValueError(f"unexpected provenance schema: {raw.get('schema')!r}")
        entries = [FirmwareProvenanceEntry.from_dict(item) for item in raw.get("entries", [])]
        return cls(entries=entries)
