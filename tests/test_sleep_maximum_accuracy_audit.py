"""Regression tests for STRAP_SLEEP_MAXIMUM_ACCURACY_AUDIT.md.

Conventions
- Plain tests pin behaviour that is correct, or current behaviour the audit
  documents as a design choice. They make no claim that the behaviour is right.
- ``xfail(strict=True)`` tests pin confirmed defects. They fail today. When a
  defect is fixed with before/after replay evidence, the strict marker turns
  the pass into a failure, and the marker is removed in that same PR.
- Nothing here changes algorithm output, thresholds, or CI gates.

Status: written from source read at main 08b718e9. Not executed in CI or in the
authoring environment (no repository checkout). Run ``pytest tests/test_sleep_maximum_accuracy_audit.py``
before merging.
"""

import pytest

from whoop.health import (
    HR_DROP_BPM,
    HR_SLEEP_BASELINE_MULT,
    QUIESCENT_HR_SLEEP_MULT,
    SleepPeriod,
    sleep_debt,
)
from whoop.sleep_analysis import analyze_sleep, sleep_consistency
from whoop.sleep_stage import (
    DEEP_GATE_SLOPE,
    DEEP_GATE_THRESHOLD,
    STAGE_NAMES,
    TRANSITION,
    _percentile_rank,
)

# Arbitrary UTC anchor. Not from any real capture.
BASE = 1_700_000_000


def _night(day, bed_utc_hour, duration_h=8.0):
    """One night as (start_unix, end_unix), bed at ``bed_utc_hour`` UTC on ``day``."""
    start = BASE + day * 86400 + round(bed_utc_hour * 3600)
    return (start, start + round(duration_h * 3600) - 1)


def _period(hours, quiet=0.9):
    return SleepPeriod(
        start_unix=BASE,
        end_unix=BASE + round(hours * 3600) - 1,
        quiet_fraction=quiet,
        mean_hr=55.0,
        wake_events=0,
    )


# ---------------------------------------------------------------------------
# Confirmed defects (strict xfail)
# ---------------------------------------------------------------------------

@pytest.mark.xfail(
    strict=True,
    reason=(
        "Audit F-01: sleep_consistency compares UTC minute-of-day. An 8 h zone "
        "change with an identical local schedule drops consistency to 50 %."
    ),
)
def test_consistency_survives_timezone_travel_with_identical_local_schedule():
    # 23:00 local at UTC-5 is 04:00 UTC; 23:00 local at UTC+8 is 15:00 UTC.
    before = [_night(d, 4.0) for d in range(7)]
    after = [_night(d + 7, 15.0) for d in range(7)]
    pct, used = sleep_consistency(before + after)
    assert used == 14
    assert pct == 100.0


@pytest.mark.xfail(
    strict=True,
    reason=(
        "Audit F-05: analyze_sleep averages whichever components exist. "
        "Identical sleep scores 88.8 with 1 night of consistency history and "
        "92.5 with 3 identical nights."
    ),
)
def test_performance_does_not_change_when_optional_components_become_available():
    periods = [_period(7.0)]
    without = analyze_sleep([], periods, need_h=8.0, nights=[], sleep_baseline=None)
    nights = [_night(d, 4.0) for d in range(3)]
    with_history = analyze_sleep(
        [], periods, need_h=8.0, nights=nights, sleep_baseline=None
    )
    assert with_history.performance_pct == without.performance_pct


# ---------------------------------------------------------------------------
# Verified arithmetic and structure (must keep passing)
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("source", STAGE_NAMES)
def test_transition_rows_are_probability_distributions(source):
    row = TRANSITION[source]
    assert sum(row.values()) == pytest.approx(1.0, abs=1e-9)
    assert all(value >= 0.0 for value in row.values())


def test_awake_cannot_transition_directly_to_deep_or_rem():
    # Hard block: log(1e-9) = -20.7 inside Viterbi. Pinned so a matrix edit is deliberate.
    assert TRANSITION["awake"]["deep"] == 0.0
    assert TRANSITION["awake"]["rem"] == 0.0


def test_sleep_debt_floors_surplus_and_accumulates_shortfall():
    assert sleep_debt([6.0, 6.0, 6.0], 8.0) == pytest.approx(6.0)
    # A long night repays nothing beyond zero; the next short night starts at 2 h.
    assert sleep_debt([10.0, 6.0], 8.0) == pytest.approx(2.0)


# ---------------------------------------------------------------------------
# Current behaviour pinned as a documented design (review before changing)
# ---------------------------------------------------------------------------

def test_current_behaviour_dual_band_hr_relaxation_never_changes_the_gate():
    # Audit F-03: min(active - 5, active * 1.05 or 1.15) always equals active - 5
    # for active >= 0. The NOOP "dual-band" relaxation is inert in detect_sleep.
    for active in range(30, 221):
        primary = active - HR_DROP_BPM
        for mult in (HR_SLEEP_BASELINE_MULT, QUIESCENT_HR_SLEEP_MULT):
            assert min(primary, active * mult) == primary


def test_current_behaviour_quiet_wakefulness_scores_as_efficiency():
    # Audit F-04: "efficiency" is the quiet fraction. A quiet but awake period
    # reads as 100 %. This pins the present semantics, not a correct one.
    result = analyze_sleep(
        [], [_period(7.0, quiet=1.0)], need_h=8.0, nights=[], sleep_baseline=None
    )
    assert result.efficiency_pct == 100.0


def test_current_behaviour_missing_flatness_gets_median_rank_penalty():
    # Audit F-08: a missing 11-minute flatness value is ranked at 0.5, which the
    # deep gate turns into a 1.25 penalty. Pinned so any fix is a deliberate change.
    ranked = _percentile_rank([0.1, 0.2, 0.3, 0.4], None)
    assert ranked == 0.5
    penalty = DEEP_GATE_SLOPE * max(0.0, ranked - DEEP_GATE_THRESHOLD)
    assert penalty == pytest.approx(1.25)
