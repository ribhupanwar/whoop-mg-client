#!/usr/bin/env python3
"""CP74–76: STRAP's own motion admission and compact R22 summary audit.

Synthetic only: static mirror of the pinned Swift source selection/rest gate,
plus actual SQLite execution of the compact-summary DDL/upsert. No device,
network, vendor code, raw data, or changes to production. No Swift execution.
"""
import json
import math
from pathlib import Path
import sqlite3
import statistics
from dataclasses import dataclass, asdict

ROOT = Path(__file__).resolve().parents[2]


@dataclass(frozen=True)
class R22Summary:
    tag: int
    hasKnownLayout: bool
    hasConflictingFrames: bool
    tag6PeakJerkG: float | None = None
    accelCenteredRMSG: float | None = None


def audit(root=ROOT):
    swift = (root / "ios/Strap/Analysis/ContinuousActivityIntelligence.swift").read_text()
    dbsrc = (root / "ios/Strap/Band/HistoryDatabase.swift").read_text()
    provider = (root / "ios/Strap/Analysis/PhysiologicalFeatureProvider.swift").read_text()
    # Explicit source assumptions; fail rather than silently replay a changed implementation.
    for fragment in (
        "let tag6Rows = windowV18.compactMap { v22ByUnix[$0.unix] }",
        "else if !tag6Rows.isEmpty",
        "meanAccel = c.isEmpty ? 0 : Stats.mean(c)",
        "(meanAccel < 0.03 && stepSPM < 12.0)",
    ):
        assert fragment in swift, fragment
    assert "v22ByUnix: v22Snapshot.representatives" in provider
    assert "v22ByUnix: v22ByUnix," in provider

    def select(rows, eligible_only=False):
        if eligible_only:
            rows = [r for r in rows if r.tag == 6 and r.hasKnownLayout
                    and not r.hasConflictingFrames
                    and any(x is not None and math.isfinite(x) and x >= 0
                            for x in (r.tag6PeakJerkG, r.accelCenteredRMSG))]
        if rows:
            jerks = [x.tag6PeakJerkG for x in rows if x.tag6PeakJerkG is not None]
            centered = [x.accelCenteredRMSG for x in rows if x.accelCenteredRMSG is not None]
            accel = statistics.mean(jerks or centered) if (jerks or centered) else 0.0
            provenance = "r22_tag6_fallback"
        else:
            accel, provenance = 0.10, "v18_fallback"
        # Zero steps, HR 108, resting HR 62, no optical saturation. Only
        # the first low-motion rest gate is evaluated, not full scoring/FSM.
        return {
            "provenance": provenance,
            "meanAccel": accel,
            "forcedRestAtFirstGate": accel < 0.03,
        }

    fixtures = {
        "no_r22": [],
        "optical_tag5_only": [R22Summary(5, True, False)],
        "opaque_tag8_only": [R22Summary(8, False, False)],
        "conflict_without_qualified_motion": [R22Summary(6, False, True)],
        "qualified_tag6": [R22Summary(6, True, False, .10, .08)],
        "physically_measured_zero_tag6": [R22Summary(6, True, False, 0.0, 0.0)],
    }
    motion = {name: {"current": select(rows), "illustrative_admission": select(rows, True)}
              for name, rows in fixtures.items()}

    ddl = "CREATE TABLE IF NOT EXISTS firmware_second_summary (source TEXT NOT NULL, unix INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(source, unix)) WITHOUT ROWID"
    replace = "INSERT OR REPLACE INTO firmware_second_summary (source, unix, payload) VALUES (?, ?, ?)"
    assert ddl in dbsrc and replace in dbsrc
    good = {"tag": 6, "hasTag6Accel": True, "tag6PeakJerkG": .10,
            "tag6AxisZeroCrossings": [5, 3, 4]}
    optical = {"tag": 5, "hasTag6Accel": False}
    unknown = {"tag": 8, "hasTag6Accel": False, "isUnsupportedOpaqueTag8": True}

    def replay(order):
        with sqlite3.connect(":memory:") as db:
            db.execute(ddl)
            for value in order:
                db.execute(replace, ("synthetic", 1000, json.dumps(value).encode()))
            result = db.execute("SELECT payload FROM firmware_second_summary WHERE source=? AND unix=?",
                                ("synthetic", 1000)).fetchone()
            return json.loads(result[0])

    return {
        "motion_admission": motion,
        "sqlite_current": {
            "motion_then_optical": replay([good, optical]),
            "optical_then_motion": replay([optical, good]),
            "motion_then_unknown": replay([good, unknown]),
        },
        "scope": "Static selection mirror + SQLite SQL replay, not native runtime or actual wearer data. "
                 "Illustrative filter does not solve source coverage, units, replay identity/quality, "
                 "conflicting bytes, or validate final activity labels.",
    }


if __name__ == "__main__":
    print(json.dumps(audit(), indent=2))
