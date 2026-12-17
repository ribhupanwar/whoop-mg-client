import hashlib
import struct
import unittest
from unittest.mock import patch

from whoop import research_pip_model as model


class PIPModelTests(unittest.TestCase):
    def test_geometry_and_contiguous_tensor_inventory(self):
        report = model._inspect_tables(bytes(model.REFERENCE_SIZE))
        self.assertEqual((report["weights"], report["biases"], report["tensor_bytes"]), (3168, 137, 6884))
        self.assertEqual([x["output_shape"] for x in report["layers"]],
                         [[8, 12], [16, 6], [8], [96], [8, 12], [1, 24]])
        self.assertEqual([x["relu"] for x in report["layers"]], [True, True, False, False, True, True])
        self.assertEqual(report["layers"][0]["weights_sha256"], hashlib.sha256(bytes(96)).hexdigest())
        self.assertFalse(report["bit_exact_inference_verified"])
        self.assertFalse(report["capture_firmware_equivalence_verified"])

    def test_reference_image_guard(self):
        image = bytes(model.REFERENCE_SIZE)
        with self.assertRaises(ValueError):
            model.inspect_reference_model(image)
        with patch.object(model, "REFERENCE_SHA256", hashlib.sha256(image).hexdigest()):
            report = model.inspect_reference_model(image)
            self.assertEqual(report["image_sha256"], hashlib.sha256(image).hexdigest())
        with self.assertRaises(ValueError):
            model.inspect_reference_model(b"")

    def test_truncation_and_nonfinite_bias_fail_closed(self):
        with self.assertRaises(ValueError):
            model._inspect_tables(b"")
        image = bytearray(model.REFERENCE_SIZE)
        struct.pack_into("<f", image, model.LAYERS[0].bias_address - model.STATIC_BASE, float("nan"))
        with self.assertRaises(ValueError):
            model._inspect_tables(bytes(image))

    def test_comparison_includes_unwritten_last_output_slot(self):
        self.assertAlmostEqual(model.reference_mse([0.0] * 24 + [1.0], [0.0] * 24), 0.04)
        self.assertAlmostEqual(model.reference_mse([1.0] * 25, [1.0] * 24), 0.04)
        self.assertEqual(model.reference_mse([0.0] * 25, [0.0] * 24), 0.0)

    def test_invalid_comparison_inputs(self):
        for a, b in (([0.0] * 24, [0.0] * 24), ([0.0] * 25, [0.0] * 25),
                     ([float("nan")] * 25, [0.0] * 24)):
            with self.assertRaises(ValueError):
                model.reference_mse(a, b)


if __name__ == "__main__":
    unittest.main()
