import unittest
from whoop.accuracy.firmware_motion_predictor import update, feature_vector, PredictionUpdate


class MotionPredictorTests(unittest.TestCase):
    def test_single_nonzero_gradient(self):
        # Explicit design matrix gives A^T e = [2, 0, ...], (A^T A)[0,0] = 5.
        result = update([1.0] + [0.0] * 14, [0.0] * 15, [2.0] + [0.0] * 24)
        self.assertIsNotNone(result)
        self.assertAlmostEqual(result.coefficients[0], 0.4, places=6)
        self.assertEqual(result.coefficients[1:], (0.0,) * 14)
        self.assertEqual(result.residual_energy, 4.0)
        self.assertEqual(result.iterations, 1)
        self.assertEqual(result.history, (0.0,) * 15)

    def test_perfect_prediction_and_history(self):
        result = update([2.0] * 15, [1.0] + [0.0] * 14, [2.0] * 25)
        self.assertEqual(result.coefficients, (1.0,) + (0.0,) * 14)
        self.assertEqual(result.history, (2.0,) * 15)
        self.assertEqual(result.residual_energy, 0.0)
        self.assertEqual(result.iterations, 0)

    def test_nontrivial_solver_bounded_and_improves_residual(self):
        h = [float((i * 3) % 11 - 5) for i in range(15)]
        y = [float((i * 7) % 19 - 9) for i in range(25)]
        result = update(h, [0.0] * 15, y)
        self.assertEqual(result.iterations, 5)
        self.assertEqual(result.history, tuple(y[-15:]))
        x = h + y
        post = sum((v - sum(a * b for a, b in zip(x[i:i+15], result.coefficients))) ** 2
                   for i, v in enumerate(y))
        self.assertLess(post, result.residual_energy)

    def test_invalid_and_feature_order(self):
        self.assertIsNone(update([0.0]*14, [0.0]*15, [0.0]*25))
        self.assertIsNone(update([0.0]*15, [float('nan')]*15, [0.0]*25))
        self.assertIsNone(update([3.4e38]*15, [3.4e38]*15, [3.4e38]*25))
        axes = [PredictionUpdate(tuple(float(i) for i in range(start, start+15)), (0.0,)*15,
                                 float(start+1), 0) for start in (0, 15, 30)]
        self.assertEqual(feature_vector(axes, [5.0, 6.0, 7.0]),
                         tuple(float(i) for i in range(45)) + (5.0, 6.0, 7.0, 1.0, 16.0, 31.0))
        self.assertIsNone(feature_vector(axes, [0.0, -1.0, 0.0]))


if __name__ == '__main__':
    unittest.main()
