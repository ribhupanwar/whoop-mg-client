import unittest

from whoop.records import decode_v18
from whoop.revision_verification import RevisionChain, _audit_sensor_availability
from tests.test_records import REAL_V18


class TestV18OxygenWriterPipeline(unittest.TestCase):
    def test_archive_reports_raw_occurrences_without_changing_candidate_count(self):
        chain = RevisionChain(revision=18, label="V18")
        for raw in (98, 98, 93, 2, 0x84, 0x0C, 0xC0, 0):
            inner = bytearray(REAL_V18)
            inner[74] = raw
            decoded = decode_v18(bytes(inner))
            self.assertIsNotNone(decoded)
            _audit_sensor_availability(chain, decoded)
        self.assertEqual(chain.sensor_samples["spo2_candidates_unvalidated"], 3)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_ambiguous98"], 2)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_numericCandidate"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_rangeDiagnostic"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_diagnosticMask"], 2)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_bit04"], 2)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_bit08"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_bit80"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_referenceInconsistent0408"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_opaque"], 1)
        self.assertEqual(chain.sensor_samples["r18_oxygen_writer_occurrences_unavailable"], 1)
