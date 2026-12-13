import hashlib
import struct
import unittest
from unittest.mock import patch

from whoop import research_pip_inference as inf
from whoop import research_pip_model as model


class PIPInferenceTests(unittest.TestCase):
    def test_encoder_boundary_counts(self):
        self.assertEqual(inf.encoder_schedule(24, 8), tuple((i * 2, 6) for i in range(10)) + ((20, 4), (22, 0)))
        self.assertEqual(inf.encoder_schedule(12, 16), ((0, 6), (2, 6), (4, 6), (6, 6), (8, 4), (10, 6)))
        with self.assertRaises(ValueError):
            inf.encoder_schedule(24, 16)

    def test_decoder_boundary_index_pairs(self):
        # Independent translation of 0x7cfd0's odd/even helper bounds.
        for width in (6, 12):
            for t in range(2 * width):
                q = t + 3
                start = max(0, t - 3)
                bound = q if t < 3 else 6
                end = min(2 * width, q) - start
                count = (end + 1) // 2 + int(end == 6 and start % 2 == 1)
                if start % 2:
                    expected = tuple((start // 2 + j, bound - 2 * j) for j in range(1, count))
                else:
                    expected = tuple((start // 2 + j, bound - 1 - 2 * j) for j in range(count))
                self.assertEqual(inf.decoder_schedule(width, t), expected)

    def test_explicit_adjacent_scratch_read(self):
        layer = model.LAYERS[1]
        storage = [0.0] * 192
        weights = [0] * layer.weights
        # Last input channel, output zero: final dot reads destination
        # position zero via input index 96 (kernel index 2).
        weights[7 * 6 + 2] = 2
        inf._encoder(layer, [3.0] * 16, weights, storage, 0, 96)
        self.assertEqual(storage[96], 3.0)
        self.assertEqual(storage[101], inf._muladd(6.0, inf._scale(layer), 3.0))
        with self.assertRaises(ValueError):
            inf._encoder(layer, [0.0] * 16, weights, [0.0] * 96, 0, 96 + 100)

    def test_synthetic_local_image_probes(self):
        image = bytearray(model.REFERENCE_SIZE)
        # Zero weights, final bias 0.5: every output must be exactly 0.5.
        struct.pack_into("<f", image, model.LAYERS[-1].bias_address - model.STATIC_BASE, 0.5)
        digest = hashlib.sha256(image).hexdigest()
        with patch.object(model, "REFERENCE_SHA256", digest):
            report = inf.run_reference_probes(bytes(image))
        expected = hashlib.sha256(struct.pack("<24f", *([0.5] * 24))).hexdigest()
        self.assertEqual(report["probes"]["zero"]["output_sha256"], expected)
        self.assertAlmostEqual(report["probes"]["zero"]["mathematical_mse"], 0.24)
        self.assertFalse(report["bit_exact_inference_verified"])
        self.assertFalse(report["physical_assessment_code_verified"])
        with self.assertRaises(ValueError):
            inf.run_reference_probes(bytes(image))

    def test_dense_weight_order_and_decoder_weight_order(self):
        layer = model.LAYERS[2]
        weights = [0] * layer.weights
        weights[96 + 7] = -3
        values = [0.0] * 96
        values[7] = 2.0
        self.assertEqual(inf._dense(layer, [0.0] * 8, weights, values)[1], inf._f32(-6 * inf._scale(layer)))
        layer = model.LAYERS[4]
        weights = [0] * layer.weights
        weights[(2 * 8 + 3) * 6 + 2] = 4
        values = [0.0] * 96
        values[2 * 6] = 2.0
        result = inf._decoder(layer, [0.0] * 8, weights, values)
        self.assertEqual(result[3 * 12], inf._f32(8 * inf._scale(layer)))
        self.assertEqual(sum(x != 0 for x in result), 1)


if __name__ == "__main__":
    unittest.main()
