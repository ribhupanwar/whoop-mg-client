from types import SimpleNamespace
import unittest

from tools.sleep_phase3_ablation import (
    development_only, presets, sustained_activity_candidate, transition_summary,
)
from whoop.sleep_wake_shadow import WakeRow


def fixture(activity_at=1380, settle_at=None, state=None):
    result=[]
    for t in range(300,2700):
        active=t>=activity_at and (settle_at is None or t<settle_at)
        result.append(WakeRow(t,86 if active else 62,.055 if active else .007,True,state,True))
    return result


class SleepPhase3AblationTests(unittest.TestCase):
    def test_holdout_rows_never_enter_ablations(self):
        cohort=[{"partition":"development"},{"partition":"heldout"}]
        self.assertEqual(development_only(cohort),[cohort[0]])

    def test_only_named_option_changes_per_ablation(self):
        arms=presets()
        expected = {
            "no_quiet_wake": "quiet_wake_corroborated_v4",
            "no_state3_override": "state3_wake_override",
            "no_autonomic_ratio": "autonomic_ratio_weight",
            "no_missing_flatness_neutral": "missing_flatness_neutral",
            "no_strict_rr_continuity": "strict_rr_continuity",
        }
        self.assertEqual(set(arms), {"legacy", "v4", *expected})
        for name, option in expected.items():
            changed = {k for k in vars(arms[name]) if getattr(arms[name], k) != getattr(arms["v4"], k)}
            with self.subTest(name=name):
                self.assertEqual(changed, {option})


    def test_activity_counterfactual_does_not_read_coarse_flag(self):
        self.assertEqual(sustained_activity_candidate(fixture(state=2),100,1200),
                         (1380,"confirmed_activity_counterfactual"))
        self.assertEqual(sustained_activity_candidate(fixture(state=3),100,1200),
                         (1380,"confirmed_activity_counterfactual"))

    def test_transient_activity_and_incomplete_tail_are_not_extensions(self):
        for rows in (fixture(settle_at=1740),fixture()[:-750]):
            with self.subTest(rows=len(rows)):
                self.assertEqual(sustained_activity_candidate(rows,100,1200)[0],1200)

    def test_transition_support_does_not_bridge_missing_epochs(self):
        part=lambda s,e,k:SimpleNamespace(start_unix=s,end_unix=e,stage=k)
        result=transition_summary([part(1,30,"wake"),part(30,60,"light"),part(90,120,"wake")])
        self.assertEqual(result,dict(contiguous_changes=1,wake_light_edges=1))


if __name__=="__main__":
    unittest.main()
