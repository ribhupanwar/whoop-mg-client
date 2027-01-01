"""Raw reference spectral/fit linkage and R28 discovery counters.

No sensor identity, class label, physical scale or quality gate is inferred.
The caller must supply CRC-validated Format-1 inners. Occurrences include
wire duplicates; mirrors must be filtered at the caller.
"""
from collections import Counter


def count_v18_spectral_fit(inner: bytes, counts: Counter) -> None:
    """Count same-frame raw states, not causal/previous-cycle equivalence."""
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return
    fit = (inner[73] >> 2) & 3
    bit3 = (inner[25] >> 3) & 1
    code = inner[97]
    counts["spectral_fit_occurrences"] += 1
    counts[f"spectral_fit_state_{fit}"] += 1
    counts[f"spectral_fit_state_{fit}_b25_bit3_{bit3}"] += 1
    counts[f"spectral_fit_state_{fit}_b97_code_{code}"] += 1
    # Keep counterexamples; a reference OR-write is not a decoder gate.
    counts["spectral_fit_state2_without_b25_bit3"] += int(fit == 2 and not bit3)
    counts["spectral_fit_b25_bit3_without_state2"] += int(bit3 and fit != 2)


def count_r28_candidate(inner: bytes, counts: Counter) -> None:
    """Inventory revision-28 candidates, without assigning a body layout.

    Count historical/live data routes separately. A command/event with a
    second byte of 28 is not a sensor revision. Aligned inner length includes
    wire padding; even a CRC-valid candidate does not prove spectrum semantics.
    """
    if len(inner) < 4 or len(inner) > 65520 or len(inner) % 4 or inner[1] != 28:
        return
    route = {0x2F: "history", 0x2B: "live"}.get(inner[0])
    if route is None:
        return
    counts[f"r28_{route}_candidate_occurrences"] += 1
    counts[f"r28_{route}_candidate_inner_len_{len(inner)}"] += 1
