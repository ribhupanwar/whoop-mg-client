"""Synthetic observation-attribution regressions. Run as a module for unittest;
python -m tests.test_stress_observation_shadow --swift additionally compares
the identical fixture vectors with the standalone Swift executable (required there).
"""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from tools.stress_observation_shadow import compare

BASE = 1_700_049_600


def case(seconds, sleep=(), workout=(), start=BASE):
    def intervals(ws):
        return None if ws is None else [[start + a, start + b] for a, b in ws]
    return dict(minute_start=start, observation_unix=[start + s for s in seconds],
                sleep_windows=intervals(sleep), workout_windows=intervals(workout))


def vectors():
    yield case(range(1, 60), workout=[(1, 100)])
    yield case(range(1, 60), sleep=[(-100, 0)])
    yield case([0, 0, 4, 5, 12, 59], sleep=[(5, 12)], workout=[(12, 18)])
    yield case([], sleep=None)
    yield case([])
    yield case([59, 0, 11, 9], workout=None)
    for offset in range(60):
        yield case(range(60), sleep=[(-100, offset)], workout=[(offset, 59)])
        yield case(range(0, 60, 3), workout=[(offset, 65)])
        yield case(range(60), sleep=[(offset, 80)])


class StressObservationShadowTests(unittest.TestCase):
    def test_workout_starts_after_empty_first_second(self):
        v = compare(**case(range(1, 60), workout=[(1, 100)]))
        self.assertEqual((v["minute_start_assignment"]["workout"], v["observed_assignment"]["workout"]), (0, 59))
        self.assertEqual((v["context"], v["unobserved"]), ("workout", 1))

    def test_sleep_ends_before_first_observation(self):
        v = compare(**case(range(1, 60), sleep=[(-100, 0)]))
        self.assertEqual((v["minute_start_assignment"]["sleep"], v["observed_assignment"]["sleep"]), (59, 0))
        self.assertEqual(v["context"], "outside")

    def test_inclusive_edge_sweep_and_mutual_exclusivity(self):
        for edge in range(60):
            v = compare(**case(range(60), sleep=[(-10, edge)], workout=[(edge, 100)]))
            self.assertEqual(v["observed_assignment"], {"overlap": 1, "sleep": edge, "outside": 0, "workout": 59 - edge})
            self.assertEqual(v["context"], "mixed")
            self.assertIsNone(v["single_observed_context"])

    def test_aligned_and_disjoint_controls(self):
        for dates, label in [([(0, 59)], "sleep"), ([(-99, -1), (60, 700)], "outside")]:
            v = compare(**case(range(60), sleep=dates))
            self.assertEqual(v["observed_assignment"], v["minute_start_assignment"])
            self.assertEqual(v["observed_assignment"][label], 60)

    def test_repeated_overlap_sparse_and_permutation(self):
        a = case([40, 58, 40, 58], sleep=[(32, 59), (39, 58)], workout=[(0, 99)])
        v = compare(**a)
        self.assertEqual((v["context"], v["observed_assignment"]["overlap"], v["unobserved"]), ("overlap", 2, 58))
        self.assertIsNone(v["single_observed_context"])
        a["observation_unix"].reverse()
        self.assertEqual(v, compare(**a))

    def test_unknown_window_not_known_empty_and_no_evidence_not_zero_asleep(self):
        for a in (case([0], sleep=None), case([0], workout=None)):
            v = compare(**a)
            self.assertIsNone(v["single_observed_context"])
            self.assertIsNone(v["observed_assignment"])
            self.assertIsNone(v["minute_start_assignment"])
            self.assertEqual(v["context"], "unknown_windows")
        self.assertEqual(compare(**case([]))["context"], "no_observations")
        self.assertEqual(compare(**case([0]))["single_observed_context"], "outside")

    def test_invalid_snapshot_fails_closed(self):
        for a in (case([60]), case([-1]), case([0], workout=[(4, 2)]),
                  dict(case([]), minute_start=BASE + 1), dict(case([]), observation_unix=[True]),
                  dict(case([]), observation_unix=58), dict(case([]), sleep_windows=[[]]),
                  dict(case([]), workout_windows=[[False, BASE]])):
            with self.assertRaises(ValueError):
                compare(**a)


def run_swift_parity():
    script = Path(__file__).resolve().parents[1] / "tools" / "StressObservationShadow.swift"
    with tempfile.TemporaryDirectory() as tmp:
        exe = str(Path(tmp) / "shadow")
        subprocess.run(["swiftc", str(script), "-o", exe], check=True)
        cases = list(vectors())
        lines = "".join(json.dumps(a) + "\n" for a in cases)
        output = subprocess.run([exe], input=lines, text=True, capture_output=True, check=True)
        actual = [json.loads(line) for line in output.stdout.splitlines()]
        if actual != [compare(**a) for a in cases]:
            raise AssertionError("Swift/Python outputs differ")
        for a in (case([60]), case([0], workout=[(3, 2)]), dict(case([]), minute_start=BASE + 1)):
            invalid = subprocess.run([exe], input=json.dumps(a) + "\n", text=True, capture_output=True)
            if invalid.returncode == 0 or invalid.stdout.strip():
                raise AssertionError("Swift accepted invalid snapshot")
        print(f"{len(cases)} Swift/Python valid vectors match; 3 malformed snapshots rejected")


if __name__ == "__main__":
    if sys.argv[1:] == ["--swift"]:
        run_swift_parity()
    else:
        unittest.main()
