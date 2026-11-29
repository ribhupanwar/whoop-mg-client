import unittest
from whoop.research_stage_parity import compare_stage_epochs


class StageParityTests(unittest.TestCase):
    def test_perfect_four_class(self):
        labels = dict(zip((0, 30, 60, 90), ("wake", "light", "deep", "rem")))
        result = compare_stage_epochs(labels, labels)
        self.assertEqual(result.coverage, 1.0)
        self.assertEqual(result.accuracy, 1.0)
        self.assertEqual(result.macro_f1, 1.0)
        self.assertEqual(result.kappa, 1.0)

    def test_missing_epochs_do_not_become_light(self):
        result = compare_stage_epochs({0: "wake", 30: "deep"}, {0: "wake"})
        self.assertEqual(result.coverage, 0.5)
        self.assertEqual(result.paired_epochs, 1)
        self.assertEqual(result.confusion["deep"]["light"], 0)

    def test_no_overlap_is_not_zero_accuracy(self):
        result = compare_stage_epochs({0: "rem"}, {30: "light"})
        self.assertIsNone(result.accuracy)
        self.assertIsNone(result.kappa)

    def test_invalid_alignment_rejected(self):
        with self.assertRaises(ValueError):
            compare_stage_epochs({1: "wake"}, {})

    def test_confusion_counts(self):
        result = compare_stage_epochs({0: "deep", 30: "rem"}, {0: "light", 30: "rem"})
        self.assertEqual(result.confusion["deep"]["light"], 1)
        self.assertEqual(result.accuracy, 0.5)


if __name__ == "__main__":
    unittest.main()
