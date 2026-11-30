import unittest

from whoop.sleep_ai_max import STAGES, evaluate, fit, parse_rows, predict


def rows(nights=4):
    # Synthetic separability fixture, not physiological validation.
    for n in range(nights):
        for i in range(40):
            s = i // 10
            yield dict(night=str(n), epoch_unix=100000+n*86400+i*30,
                       reference_stage=STAGES[s], baseline_stage="light",
                       hr=(95, 70, 50, 80)[s], motion=(1, .2, .01, .03)[s],
                       rmssd=(10, 35, 65, 90)[s])


class SleepAiMaxTests(unittest.TestCase):
    def test_fit_and_held_out_comparison(self):
        data = parse_rows(rows())
        model = fit(data[:3], iterations=80)
        report = evaluate(data[3:], model)
        self.assertGreater(report["candidate"]["accuracy"],
                           report["baseline"]["accuracy"])
        self.assertEqual(report["coverage"], 1)
        self.assertEqual(report["candidate"]["epochs"], 40)

    def test_missing_hr_abstains(self):
        data = parse_rows(rows())
        model = fit(data[:3], iterations=10)
        data[3][5][3][0] = None
        self.assertIsNone(predict(data[3], model)[5])
        self.assertEqual(evaluate(data[3:], model)["candidate"]["epochs"], 39)

    def test_duplicate_rejected(self):
        source = list(rows())
        with self.assertRaises(ValueError):
            parse_rows(source + [source[0]])

    def test_warmup(self):
        with self.assertRaises(ValueError):
            fit(parse_rows(rows(2)))

    def test_nonfinite_rejected(self):
        source = list(rows())
        source[0]["hr"] = "nan"
        with self.assertRaises(ValueError):
            parse_rows(source)
