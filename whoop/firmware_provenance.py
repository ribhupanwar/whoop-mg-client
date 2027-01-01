"""Non-retroactive device/session-scoped firmware provenance ledger (schema v2).

Canonical ``snake_case`` JSON schema shared 1:1 with
``ios/Strap/Analysis/FirmwareProvenanceLedger.swift``.

Guarantees:
- Never retroactively assigns firmware versions to earlier sensor timestamps.
- Never compacts away distinct observation timestamps (fixes late-arrival
  ``unknown_gap`` ordering: ``A@100, A@300, gap@200`` preserves ``A@300``).
- Fails closed to ``conflict`` on same-timestamp firmware disagreements.
- Isolates devices strictly by opaque ``device_scope`` (never stores MACs,
  serials, or raw peripheral identifiers).
- Enforces optional ``session_expires_unix`` expiration.
- Separates ``observed_unix`` (wall-clock observation) from optional
  ``acquisition_unix`` (sensor acquisition time).
"""

from __future__ import annotations

from dataclasses import dataclass
import math
from typing import Any

SCHEMA_VERSION = "firmware_provenance_ledger/v2"
OBSERVED_SOURCES = frozenset({"client_hello", "boot_device_info", "dis_firmware_read"})
MARKER_SOURCES = frozenset({"unknown_gap", "conflict"})
VALID_SOURCES = OBSERVED_SOURCES | MARKER_SOURCES


def _valid_unix(value: Any, name: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        raise ValueError(f"{name} must be a finite, nonnegative number")
    return float(value)


def _valid_optional_unix(value: Any, name: str) -> float | None:
    if value is None:
        return None
    return _valid_unix(value, name)


def _valid_nonempty_str(value: Any, name: str) -> str:
    if not isinstance(value, str):
        raise ValueError(f"{name} must be a string")
    cleaned = value.strip()
    if not cleaned:
        raise ValueError(f"{name} must not be empty")
    return cleaned


def _valid_optional_str(value: Any, name: str) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError(f"{name} must be a string or null")
    cleaned = value.strip()
    return cleaned or None


@dataclass(frozen=True)
class FirmwareProvenanceEntry:
    device_scope: str
    session_id: str
    observed_unix: float
    source: str
    firmware_version: str | None = None
    sigproc_version: str | None = None
    acquisition_unix: float | None = None
    session_expires_unix: float | None = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "device_scope", _valid_nonempty_str(self.device_scope, "device_scope"))
        object.__setattr__(self, "session_id", _valid_nonempty_str(self.session_id, "session_id"))
        obs = _valid_unix(self.observed_unix, "observed_unix")
        object.__setattr__(self, "observed_unix", obs)
        acq = _valid_optional_unix(self.acquisition_unix, "acquisition_unix")
        object.__setattr__(self, "acquisition_unix", acq)
        exp = _valid_optional_unix(self.session_expires_unix, "session_expires_unix")
        if exp is not None and exp < obs:
            raise ValueError("session_expires_unix must be >= observed_unix")
        object.__setattr__(self, "session_expires_unix", exp)
        if self.source not in VALID_SOURCES:
            raise ValueError(f"unsupported provenance source: {self.source!r}")
        if self.source in MARKER_SOURCES:
            if self.firmware_version is not None or self.sigproc_version is not None:
                raise ValueError(f"{self.source} entries must have null firmware_version and sigproc_version")
        else:
            object.__setattr__(self, "firmware_version", _valid_nonempty_str(self.firmware_version, "firmware_version"))
            object.__setattr__(self, "sigproc_version", _valid_optional_str(self.sigproc_version, "sigproc_version"))

    def _dedup_key(self) -> tuple[Any, ...]:
        return (
            self.device_scope,
            self.session_id,
            self.observed_unix,
            self.source,
            self.firmware_version,
            self.sigproc_version,
            self.acquisition_unix,
            self.session_expires_unix,
        )

    def to_dict(self) -> dict[str, Any]:
        return {
            "device_scope": self.device_scope,
            "session_id": self.session_id,
            "observed_unix": self.observed_unix,
            "acquisition_unix": self.acquisition_unix,
            "firmware_version": self.firmware_version,
            "sigproc_version": self.sigproc_version,
            "source": self.source,
            "session_expires_unix": self.session_expires_unix,
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> FirmwareProvenanceEntry:
        if not isinstance(raw, dict):
            raise ValueError("entry must be a JSON object")
        return cls(
            device_scope=raw["device_scope"],
            session_id=raw["session_id"],
            observed_unix=raw["observed_unix"],
            acquisition_unix=raw.get("acquisition_unix"),
            firmware_version=raw.get("firmware_version"),
            sigproc_version=raw.get("sigproc_version"),
            source=raw["source"],
            session_expires_unix=raw.get("session_expires_unix"),
        )


class FirmwareProvenanceLedger:
    """Append-only chronological provenance ledger (zero retroactive attribution)."""

    SCHEMA_VERSION = SCHEMA_VERSION

    def __init__(self, entries: list[FirmwareProvenanceEntry] | None = None) -> None:
        self._entries: list[FirmwareProvenanceEntry] = []
        self._seen: set[tuple[Any, ...]] = set()
        if entries:
            for entry in entries:
                self.record(entry)

    @property
    def entries(self) -> tuple[FirmwareProvenanceEntry, ...]:
        return tuple(self._entries)

    def record(self, entry: FirmwareProvenanceEntry) -> None:
        """Append ``entry`` preserving all distinct timestamps.

        Collapses ONLY exact duplicates (never distinct timestamps, so a late
        ``unknown_gap`` at ``t=200`` never erases an observation at ``t=300``).
        """
        key = entry._dedup_key()
        if key in self._seen:
            return
        self._seen.add(key)
        self._entries.append(entry)
        self._entries.sort(key=lambda e: (e.observed_unix, e.device_scope, e.session_id, e.source))

    def observe(
        self,
        *,
        device_scope: str,
        session_id: str,
        observed_unix: float,
        firmware_version: str,
        sigproc_version: str | None = None,
        source: str = "client_hello",
        acquisition_unix: float | None = None,
        session_expires_unix: float | None = None,
    ) -> FirmwareProvenanceEntry:
        if source not in OBSERVED_SOURCES:
            raise ValueError(f"observe requires an observed source, got {source!r}")
        entry = FirmwareProvenanceEntry(
            device_scope=device_scope,
            session_id=session_id,
            observed_unix=observed_unix,
            acquisition_unix=acquisition_unix,
            firmware_version=firmware_version,
            sigproc_version=sigproc_version,
            source=source,
            session_expires_unix=session_expires_unix,
        )
        self.record(entry)
        return entry

    def mark_unknown_gap(
        self,
        *,
        device_scope: str,
        session_id: str,
        observed_unix: float,
    ) -> FirmwareProvenanceEntry:
        entry = FirmwareProvenanceEntry(
            device_scope=device_scope,
            session_id=session_id,
            observed_unix=observed_unix,
            source="unknown_gap",
        )
        self.record(entry)
        return entry

    def resolve(
        self,
        acquisition_unix: float,
        *,
        device_scope: str,
        session_id: str | None = None,
    ) -> FirmwareProvenanceEntry | None:
        """Resolve active firmware for ``(device_scope, acquisition_unix)``.

        - Never retroactively attributes timestamps before the first observation.
        - Fails closed (returns ``None``) on ``unknown_gap`` or ``conflict``.
        - Fails closed on same-timestamp conflicting observed versions.
        - Fails closed when ``acquisition_unix > session_expires_unix``.
        - Isolates devices strictly by ``device_scope`` (and optionally ``session_id``).
        """
        ts = _valid_unix(acquisition_unix, "acquisition_unix")
        scope = _valid_nonempty_str(device_scope, "device_scope")
        sess = _valid_nonempty_str(session_id, "session_id") if session_id is not None else None

        latest_ts: float | None = None
        candidates: list[FirmwareProvenanceEntry] = []
        for entry in self._entries:
            if entry.device_scope != scope:
                continue
            if sess is not None and entry.session_id != sess:
                continue
            if entry.observed_unix > ts:
                break
            if latest_ts is None or entry.observed_unix > latest_ts:
                latest_ts = entry.observed_unix
                candidates = [entry]
            elif entry.observed_unix == latest_ts:
                candidates.append(entry)

        if not candidates:
            return None
        # Any unknown_gap or conflict marker at latest_ts fails closed.
        if any(e.source in MARKER_SOURCES for e in candidates):
            return None
        # Conflicting observed versions at the exact same timestamp fail closed.
        distinct_fw = {(e.firmware_version, e.sigproc_version) for e in candidates}
        if len(distinct_fw) > 1:
            return None
        chosen = candidates[-1]
        if chosen.session_expires_unix is not None and ts > chosen.session_expires_unix:
            return None
        return chosen

    def summary(self, max_entries: int = 64) -> dict[str, Any]:
        return {
            "schema": self.SCHEMA_VERSION,
            "retroactive_guessing": False,
            "entry_count": len(self._entries),
            "unknown_gap_count": sum(1 for e in self._entries if e.source == "unknown_gap"),
            "conflict_count": sum(1 for e in self._entries if e.source == "conflict"),
            "entries": [e.to_dict() for e in self._entries[-max_entries:]],
        }

    def to_dict(self) -> dict[str, Any]:
        return {
            "schema": self.SCHEMA_VERSION,
            "retroactive_guessing": False,
            "entries": [e.to_dict() for e in self._entries],
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> FirmwareProvenanceLedger:
        if not isinstance(raw, dict):
            raise ValueError("ledger payload must be a JSON object")
        if raw.get("schema") != cls.SCHEMA_VERSION:
            raise ValueError(f"unexpected provenance schema: {raw.get('schema')!r}")
        if raw.get("retroactive_guessing") is not False:
            raise ValueError("retroactive_guessing must be explicitly false")
        entries_raw = raw.get("entries")
        if not isinstance(entries_raw, list):
            raise ValueError("entries must be a list")
        return cls(entries=[FirmwareProvenanceEntry.from_dict(item) for item in entries_raw])
