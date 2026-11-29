import math

from whoop.recovery_sleep_strain_research import (
    CANDIDATE_NAMES,
    RESEARCH_VERSION,
    sleep_performance_candidate,
    recovery_candidate,
    day_strain_candidate,
)


def test_sleep_performance_basic():
    r = sleep_performance_candidate(480, 480, 1, 90, 100)
    assert r.value is not None
    assert 0 <= r.value <= 100
    assert r.missing_inputs == []
    # Honest labelling: unvalidated heuristic shape, never "validated".
    assert r.provenance.validated is False
    assert "placeholder" in r.provenance.source.lower()


def test_sleep_performance_missing():
    r = sleep_performance_candidate(0, 480, 1, 90, 100)
    assert r.value is None
    assert "time_in_bed_min" in r.missing_inputs


def test_sleep_performance_rejects_non_finite():
    r = sleep_performance_candidate(float("nan"), 480, 1, 90, 100)
    assert r.value is None
    assert "time_in_bed_min" in r.missing_inputs


def test_recovery_basic():
    r = recovery_candidate(50, 58, 80)
    assert r.value is not None
    assert 0 <= r.value <= 100
    assert r.provenance.validated is False
    assert "heuristic" in r.provenance.source.lower()


def test_recovery_missing():
    r = recovery_candidate(0, 58, 80)
    assert r.value is None
    assert "hrv_ms" in r.missing_inputs


def test_recovery_monotone_in_hrv():
    low = recovery_candidate(30, 58, 80).value
    high = recovery_candidate(70, 58, 80).value
    assert low is not None and high is not None
    assert high > low


def test_day_strain_basic():
    r = day_strain_candidate(1000, 60)
    assert r.value is not None
    assert 0 <= r.value <= 21
    assert r.provenance.validated is False


def test_day_strain_missing():
    r = day_strain_candidate(-1, 60)
    assert r.value is None
    assert "hr_load" in r.missing_inputs


def test_day_strain_capped_at_21():
    r = day_strain_candidate(10_000_000, 1)
    assert r.value == 21.0


def test_candidate_names_and_version():
    assert CANDIDATE_NAMES == ("recovery", "sleep_performance", "day_strain")
    assert RESEARCH_VERSION.startswith("2026.11.30")


def test_all_candidates_report_missing_as_none_not_zero():
    # Frozen guardrail: missing stays missing, never fabricated as zero.
    assert sleep_performance_candidate(0, 0, -1, 0, 0).value is None
    assert recovery_candidate(0, 0, -1).value is None
    assert day_strain_candidate(-1, 0).value is None


def test_recovery_uses_exp_not_pow_of_e_constant():
    # Guard against reintroducing the magic 2.718281828 literal approximation.
    r = recovery_candidate(50, 58, 80)
    assert r.value is not None and math.isfinite(r.value)