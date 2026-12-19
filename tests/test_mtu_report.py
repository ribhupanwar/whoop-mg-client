import unittest
from whoop.windows_bridge import ATT_DEFAULT_MTU, mtu_report


class _Client:
    def __init__(self, mtu):
        self.mtu_size = mtu


class TestMtuReport(unittest.TestCase):
    def test_initial_is_att_default(self):
        report = mtu_report(_Client(247))
        self.assertEqual(report["initial_mtu"], ATT_DEFAULT_MTU)
        self.assertEqual(ATT_DEFAULT_MTU, 23)

    def test_negotiated_read_from_client(self):
        report = mtu_report(_Client(247))
        self.assertEqual(report["negotiated_mtu"], 247)

    def test_negotiated_not_hardcoded(self):
        # A different client value must be reflected, proving it is not fixed.
        self.assertEqual(mtu_report(_Client(185))["negotiated_mtu"], 185)

    def test_missing_mtu_is_none(self):
        report = mtu_report(object())
        self.assertIsNone(report["negotiated_mtu"])
        self.assertEqual(report["initial_mtu"], ATT_DEFAULT_MTU)


    def test_winrt_missing_session_reports_unknown_negotiated_mtu(self):
        class WinRTDisconnectedClient:
            @property
            def mtu_size(self):
                raise AssertionError("GATT session unavailable")

        report = mtu_report(WinRTDisconnectedClient())
        self.assertIsNone(report["negotiated_mtu"])
        self.assertEqual(report["initial_mtu"], ATT_DEFAULT_MTU)


if __name__ == "__main__":
    unittest.main()
