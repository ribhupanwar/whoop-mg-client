import unittest
from activity_wire_census_v32 import census, report


def event(code):
    return ('fd4b0004_evt', bytes((48, 0)) + code.to_bytes(2, 'little'))


class Checks(unittest.TestCase):
    def test_raw_event_counts(self):
        result = census([event(9), event(124), event(124), ('fd4b0005_data', b'\x2b\x15')], [124, 9, 124])
        self.assertEqual(result['frames'], 4)
        self.assertEqual(result['packet_types'], {'43': 1, '48': 3})
        self.assertEqual(result['events'], [{'id': 9, 'count': 1, 'known_name': 'WRIST_ON'},
                                            {'id': 124, 'count': 2, 'known_name': None}])
        self.assertTrue(result['event_decoder_count_matched'])
        self.assertEqual(result['sport_producer_status'], 'not_established_by_census')

    def test_full_u16_event_and_packet_counts(self):
        result = census([event(0x109), ('fd4b0005_data', b'\x33'), ('fd4b0005_data', b'\x34')])
        self.assertEqual(result['events'][0]['id'], 265)
        self.assertIsNone(result['events'][0]['known_name'])
        self.assertEqual((result['type51'], result['type52']), (1, 1))
        self.assertFalse(result['event_decoder_count_matched'])

    def test_malformed(self):
        for inner in (b'', b'\x30', b'\x30\x00\x09'):
            with self.assertRaises(ValueError):
                census([('fd4b0004_evt', inner)])

    def test_decoder_disagreement(self):
        for ids in ([], [9,9], [14]):
            with self.assertRaises(ValueError):
                census([event(9)], ids)

    def test_empty_and_report_wrapper(self):
        self.assertEqual(census([], [])['frames'], 0)
        rows = [{'type': 'decoded', 'kind': 'event', 'event_id': 9},
                {'type': 'decoded', 'kind': 'command_ack'}]
        seen = []
        def reassemble(data):
            seen.extend(data)
            return [event(9)]
        self.assertEqual(report(iter(rows), reassemble)['events'][0]['count'], 1)
        self.assertEqual(seen, rows)


if __name__ == '__main__':
    unittest.main()
