import unittest

from whoop.sleep_ai_max import STAGES, PROFILE_FEATURES
from whoop.sleep_ai_profile import load_rows, summarize, transform, compare
from whoop.sleep_epoch_export import prepare, rr_rmssd


def fixture(nights=7):
    for n in range(nights):
        for i in range(40):
            stage = i//10
            yield dict(night=str(n), epoch_unix=100020+n*86400+i*30,
                       reference_stage=STAGES[stage], baseline_stage="light",
                       hr=(90,70,55,80)[stage]+n, rmssd=(20,40,60,30)[stage],
                       motion=(.3,.05,.01,.02)[stage], skin_temp_c=32+n*.1,
                       skin_temp_valid="1", profile_eligible="1")


class ProfileTests(unittest.TestCase):
    def test_prior_only_and_warmup(self):
        nights, eligible=load_rows(fixture())
        p=[(n[-1][0],summarize(n)) for n in nights[:3]]
        a=transform(nights[3],p)
        self.assertEqual(len(a[0][3]),len(PROFILE_FEATURES))
        self.assertIsNotNone(a[0][3][9]) # HR recent deviation
        self.assertIsNone(transform(nights[3],p[:2])[0][3][9])
        self.assertEqual(a,transform(nights[3],p+[(nights[4][-1][0],summarize(nights[4]))]))
        self.assertEqual(len(eligible),7)

    def test_unqualified_temperature_and_profile_excluded(self):
        raw=list(fixture())
        for r in raw:
            r["skin_temp_valid"]="0"
            r["profile_eligible"]="0"
        nights, eligible=load_rows(raw)
        self.assertFalse(eligible)
        self.assertIsNone(nights[0][0][3][7])

    def test_same_heldout_coverage(self):
        nights, eligible=load_rows(fixture())
        report=compare(nights,eligible,test_nights=2,iterations=12)
        self.assertEqual(report["eligible_profile_nights"],5)
        self.assertEqual(report["original_ai"]["coverage"],report["personalized_ai"]["coverage"])
        self.assertEqual(report["original_ai"]["candidate"]["epochs"],80)

    def test_sparse_night_not_folded(self):
        nights, _=load_rows(fixture())
        self.assertIsNone(summarize(nights[0][::2]))


class EpochExportTests(unittest.TestCase):
    def capture(self):
        return [dict(unix=str(1200+i),wearing="1",heart_rate_bpm="60",
                     rr_ms=str(980 if i%2 else 1020),dynamic_accel_g=".01",
                     skin_temp_c="33",band_state="2",estimated_stage="deep") for i in range(30)]

    def test_reference_not_invented(self):
        rows=list(prepare(self.capture(),"night"))
        self.assertEqual(rows[0]["baseline_stage"],"deep")
        self.assertEqual(rows[0]["reference_stage"],"")
        self.assertEqual(rows[0]["skin_temp_valid"],"0")
        self.assertEqual(rows[0]["profile_eligible"],"0")
        self.assertEqual(list(prepare(self.capture(),"night",{1200:"rem"}))[0]["reference_stage"],"rem")

    def test_duplicate_and_gap(self):
        raw=self.capture()
        with self.assertRaises(ValueError):
            list(prepare(raw+[raw[0]],"night"))
        self.assertIsNone(rr_rmssd([(int(r["unix"]),r) for r in raw[::2]]))
