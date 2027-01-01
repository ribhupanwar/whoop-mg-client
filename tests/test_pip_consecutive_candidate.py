import hashlib
import struct
import unittest
from unittest.mock import patch

from whoop import research_pip_inference as inf
from whoop import research_pip_model as model


def tensors_with_zero_weights():
    return [([0.0] * layer.biases, [0] * layer.weights) for layer in model.LAYERS]


class ConsecutiveCandidateTests(unittest.TestCase):
    def test_post_call_buffers_follow_wrapper_transpose_and_decoder(self):
        tensors = tensors_with_zero_weights()
        tensors[3][0][:] = [float(i - 48) for i in range(96)]
        tensors[4][0][:] = [float(i - 3) for i in range(8)]
        tensors[5][0][0] = 0.5
        seed = ([7.0] * 96, [9.0] * 96)
        result, (a, b) = inf._infer_with_scratch([0.0] * 25, tensors, seed)
        self.assertEqual(result, [0.5] * 24)
        self.assertEqual(a, [float(max(i - 3, 0)) for i in range(8) for _ in range(12)])
        self.assertEqual(b, [float(t * 16 + c - 48) for c in range(16) for t in range(6)])
        self.assertEqual(seed, ([7.0] * 96, [9.0] * 96))
        self.assertEqual(inf._infer([0.0] * 25, tensors, seed), result)

    def test_prior_dense_state_can_change_next_candidate(self):
        tensors = tensors_with_zero_weights()
        # Seed B[0] from dense-2 bias; on the next call it reaches dense-1.
        tensors[3][0][0] = 0.25
        tensors[2][1][0] = 30000
        tensors[3][1][0] = 30000
        tensors[4][1][2] = 30000
        tensors[5][1][2] = 30000
        first, state = inf._infer_with_scratch([0.0] * 25, tensors)
        second, _ = inf._infer_with_scratch([0.0] * 25, tensors, state)
        self.assertGreater(second[0], first[0])
        report = inf._sequence_probes(tensors)
        rows = report["sequences"]["repeated_zero"]
        self.assertFalse(rows[0]["differs_from_per_call_zero"])
        self.assertTrue(rows[1]["differs_from_per_call_zero"])
        self.assertEqual(len(rows[1]["post_call_scratch_sha256"]), 2)
        self.assertFalse(report["physical_scratch_lifecycle_verified"])
        self.assertFalse(report["bit_exact_inference_verified"])

    def test_pinned_probe_reports_bounded_sequences_without_buffers(self):
        image = bytes(model.REFERENCE_SIZE)
        with patch.object(model, "REFERENCE_SHA256", hashlib.sha256(image).hexdigest()):
            report = inf.run_reference_probes(image)
        seq = report["consecutive_call_candidate"]
        self.assertEqual([len(x) for x in seq["sequences"].values()], [4, 4])
        digest = hashlib.sha256(bytes(384)).hexdigest()
        for rows in seq["sequences"].values():
            for row in rows:
                self.assertEqual(row["post_call_scratch_sha256"], [digest, digest])
                self.assertFalse(row["differs_from_per_call_zero"])
                self.assertNotIn("scratch_values", row)
        self.assertFalse(seq["physical_scratch_lifecycle_verified"])

    def test_bad_scratch_shape_and_nonfinite_seed_rejected(self):
        tensors = tensors_with_zero_weights()
        for seed in (([0.0] * 96,), ([0.0] * 95, [0.0] * 96),
                     ([float("nan")] + [0.0] * 95, [0.0] * 96)):
            with self.assertRaises(ValueError):
                inf._infer_with_scratch([0.0] * 25, tensors, seed)


if __name__ == "__main__":
    unittest.main()
