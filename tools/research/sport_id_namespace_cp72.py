#!/usr/bin/env python3
"""CP72: inspect STRAP's own presentation registry against the public V59 taxonomy.

Static source-contract check, NOT a Swift runtime test, classifier or vendor code.
Run from a repository checkout:
    python tools/research/sport_id_namespace_cp72.py
No network or device access; no records or production files modified.
"""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]


def check(root=ROOT):
    swift = (root / "ios/Shared/ActivityKind.swift").read_text()
    taxonomy = json.loads((root / "tools/research/whoop_auto_sport_taxonomy_v59.json").read_text())
    registry_text = swift.split("static let importedSports:", 1)[1].split("static func importedKind", 1)[0]
    rows = [(int(n), name, kind) for n, name, kind in
            re.findall(r'\((-?\d+),\s*"([^"]+)",\s*\.([A-Za-z0-9_]+)\)', registry_text)]
    label_text = swift.split("var label:", 1)[1].split("var icon:", 1)[0]
    labels = [(name, kind) for kind, name in
              re.findall(r'case \.([A-Za-z0-9_]+): return "([^"]+)"', label_text)]
    assert rows and labels and len({n for n, _, _ in rows}) == len(rows)
    mapper = swift.split("static func importedKind", 1)[1].split("static func detectedIcon", 1)[0]
    # Fail rather than silently mirror a changed implementation.
    for fragment in ('name == "track and field"', 'name == "hurling camogie"',
                     'importedSports.first { normalized($0.name) == name }?.kind',
                     'ActivityKind.allCases.first { normalized($0.label) == name }',
                     'return nameKind ?? legacyKind', 'return nameKind ?? .other'):
        assert fragment in mapper, "Static mapper changed: " + fragment

    def normalize(name):
        return name.replace("_", " ").strip().lower()

    by_id = {n: kind for n, _, kind in rows}

    def imported_kind(n, name):
        value = normalize(name)
        candidate = {"track and field": "trackAndField", "hurling camogie": "hurlingCamogie"}.get(value)
        if candidate is None:
            candidate = next((k for _, text, k in rows if normalize(text) == value), None)
        if candidate is None:
            candidate = next((k for text, k in labels if normalize(text) == value), None)
        if n is None:
            return candidate or "other"
        return (candidate or by_id[n]) if n in by_id else "other"

    examples = taxonomy["documented_auto_examples"]
    name_tests = [(entry["documented_activity"], entry["strap_presentation_kind"]) for entry in examples]
    probes = [(form, expected, imported_kind(None, form))
              for name, expected in name_tests
              for form in (name, name.lower().replace(" ", "_"))]
    negatives = [{"firmware_gait_value": n, "firmware_semantics": semantic,
                  "incorrectly_cast_as_legacy_name": imported_kind(n, "")}
                 for n, semantic in [(0, "unknown"), (1, "walk"), (2, "run"), (255, "sentinel")]]
    return {
        "registry_rows": len(rows), "display_labels": len(labels),
        "registry_name_only_matches": sum(imported_kind(None, name) == kind for _, name, kind in rows),
        "public_name_only_pass": sum(expected == got for _, expected, got in probes),
        "public_name_only_total": len(probes),
        "public_name_only_failures": [x for x in probes if x[1] != x[2]],
        "counterfactual_namespace_mix": negatives,
        "missing_name_legacy_zero": imported_kind(0, ""),
        "known_named_cycling_without_id": imported_kind(None, "cycling"),
        "generic_legacy_with_named_cycling": imported_kind(-1, "cycling"),
        "scope": "Static mirror of current presentation mapper; no physical or native execution. "
                 "Firmware codes are not actually passed to that mapper in this audit."
    }


if __name__ == "__main__":
    print(json.dumps(check(), indent=2))
