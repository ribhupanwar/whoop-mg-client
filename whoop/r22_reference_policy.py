"""Read-only projection of named feature values onto a firmware reference.

The 50.42.1.0 named policy projection is retained for compatibility. The
50.41.1.0 named preparation and publication mappings are instruction verified.
Neither proves runtime state, physical emission, or other-version behavior.
Never use this report to send a setting or select a production decoder.
"""
from __future__ import annotations

from collections.abc import Mapping

from .research_r22_config import NAMED_FIELDS, project_preparation_flags, project_publication_context

REFERENCE_POLICY_FIRMWARE = "50.42.1.0"
PREPARATION_REFERENCE_FIRMWARE = "50.41.1.0"
PREPARATION_REFERENCE_IMAGE = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
MASTER_KEY = "enable_r22_packets"
PIP_KEY = "disable_pip_r26_packets"
V8_KEY = "enable_r22_v8_packets"
PREFERENCE_ORDER = (9, 6, 5, 4, 3, 2)


def _qualified_value(readings: Mapping[str, object], key: str) -> int | None:
    reading = readings.get(key)
    if not isinstance(reading, Mapping) or reading.get("status") != "readback":
        return None
    value = reading.get("stored_policy")
    # bool is an int subclass but is not a verified numeric readback.
    if type(value) is not int or value not in (0, 1, 2):
        return None
    return value


def interpret_reference_r22_policy(readings: Mapping[str, object]) -> dict:
    """Report conditional reference preferences from qualified GET results.

    Missing higher-priority preferences leave selection unresolved. Missing
    lower-priority preferences cannot change a known earlier selection.
    A reported zero may be a storage fallback, not a proven stored setting.
    No reference preference implies a fresh or available sensor record.
    """
    master = _qualified_value(readings, MASTER_KEY)
    pip = _qualified_value(readings, PIP_KEY)
    v8 = _qualified_value(readings, V8_KEY)
    preferences = {version: _qualified_value(readings, f"enable_r22_v{version}_packets")
                   for version in PREFERENCE_ORDER}
    selected = None
    for version in PREFERENCE_ORDER:
        value = preferences[version]
        if value is None:
            break
        if value == 1:
            selected = version
            break
    else:
        selected = 1

    master_permits = None if master is None else master == 1
    if master_permits is None:
        status = "master_unknown"
    elif not master_permits:
        status = "reference_master_not_permitting"
    elif selected is None:
        status = "higher_priority_unresolved"
    else:
        status = "reference_preference_selected"

    gated = selected if master_permits is True else None
    return {
        "reference_policy_firmware": REFERENCE_POLICY_FIRMWARE,
        "preparation_reference_firmware": PREPARATION_REFERENCE_FIRMWARE,
        "preparation_reference_image_sha256": PREPARATION_REFERENCE_IMAGE,
        "runtime_policy_verified": False,
        "effective_emission_verified": False,
        "reference_master_permits_preparation": master_permits,
        "reference_preference_if_master_permits": selected,
        "reference_master_gated_preference": gated,
        "reference_selection_status": status,
        "reference_fallback_tag_if_preparation_condition_fails": {3: 2, 5: 4, 9: 4}.get(gated),
        # Legacy 50.42 permission excludes the independent prepared-record gate.
        "reference_r26_publication_permission": None if pip is None else pip != 1,
        "reference_5041_preparation_projection": project_preparation_flags({
            key: _qualified_value(readings, key) for key, _, _ in NAMED_FIELDS
        }),
        "reference_5041_publication_projection": project_publication_context({
            MASTER_KEY: master, PIP_KEY: pip,
        }),
        "v8_readback_raw": v8,
        "v8_selector_semantics_verified": False,
        "zero_may_be_storage_fallback_keys": [key for key in (
            MASTER_KEY, *(f"enable_r22_v{version}_packets" for version in PREFERENCE_ORDER), V8_KEY, PIP_KEY
        ) if _qualified_value(readings, key) == 0],
    }
