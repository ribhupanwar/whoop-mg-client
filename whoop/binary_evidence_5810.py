"""Exact inline labels from the original encrypted executable; not wire semantics."""
from dataclasses import dataclass
from types import MappingProxyType

SOURCE_SHA256 = "f241025f5fef08612f1dc21a05c0b7d6ba1680f6f272bdcc592f2f07148886b8"

@dataclass(frozen=True)
class BinaryLabel:
    label: str
    file_offset: int

EVENT_LABELS = MappingProxyType({
    1: BinaryLabel("Error", 0xb55ff50),
    2: BinaryLabel("Console Event", 0xb55ff68),
    3: BinaryLabel("Battery Level", 0xb55ff80),
    4: BinaryLabel("System Control", 0xb55ff98),
    5: BinaryLabel("External 5V ON", 0xb55ffb0),
    6: BinaryLabel("External 5V OFF", 0xb55ffc8),
    7: BinaryLabel("Charging ON", 0xb55ffe0),
    8: BinaryLabel("Charging OFF", 0xb55fff8),
    9: BinaryLabel("Wrist ON", 0xb560010),
    10: BinaryLabel("Wrist OFF", 0xb560028),
    11: BinaryLabel("BLE CONNECTED", 0xb560040),
    13: BinaryLabel("RTC LOST", 0xb560070),
    15: BinaryLabel("Boot Event", 0xb5600a0),
    16: BinaryLabel("Set RTC", 0xb5600b8),
    18: BinaryLabel("Pairing Mode", 0xb5600e8),
    23: BinaryLabel("BLE Bonded", 0xb560160),
    26: BinaryLabel("Trim all data", 0xb5601a8),
    30: BinaryLabel("Boot Report", 0xb560208),
    35: BinaryLabel("IMU Reset", 0xb560280),
    36: BinaryLabel("AFE Reset", 0xb560298),
    39: BinaryLabel("Shipmode Boot", 0xb5602e0),
    43: BinaryLabel("BLE Reset", 0xb560340),
    44: BinaryLabel("BLE System ON", 0xb560358),
    48: BinaryLabel("Reboot CMD", 0xb5603b8),
    49: BinaryLabel("Power Cycle CMD", 0xb5603d0),
    56: BinaryLabel("Strap Alarm Set", 0xb560478),
    61: BinaryLabel("Version Info", 0xb5604f0),
    101: BinaryLabel("Capsense Reset", 0xb560640),
    103: BinaryLabel("Wrist On Event", 0xb560670),
    104: BinaryLabel("Wrist Off Event", 0xb560688),
    105: BinaryLabel("Max Capacity", 0xb5606a0),
    106: BinaryLabel("IMU Cal Data", 0xb5606b8),
    109: BinaryLabel("BPK Info", 0xb560700),
    113: BinaryLabel("ECG Enabled", 0xb560760),
    114: BinaryLabel("ECG Disabled", 0xb560778),
    115: BinaryLabel("Gyro Enabled", 0xb560790),
    116: BinaryLabel("Gyro Disabled", 0xb5607a8),
    117: BinaryLabel("Charging Mode", 0xb5607c0),
})
COMMAND_LABELS = MappingProxyType({
    1: BinaryLabel("Link Valid", 0xb560858),
    10: BinaryLabel("Set Clock", 0xb5608e8),
    11: BinaryLabel("Get Clock", 0xb560900),
    25: BinaryLabel("Force Trim", 0xb560990),
    29: BinaryLabel("Reboot Strap", 0xb5609a8),
    34: BinaryLabel("Get Data Range", 0xb5609d8),
    35: BinaryLabel("Hello Packet", 0xb5609f0),
    36: BinaryLabel("Start FW Load", 0xb560a08),
    37: BinaryLabel("Load FW Data", 0xb560a20),
    63: BinaryLabel("Set RT Raw", 0xb560a80),
    66: BinaryLabel("Set Alarm Time", 0xb560a98),
    67: BinaryLabel("Get Alarm Time", 0xb560ab0),
    68: BinaryLabel("Run Alarm", 0xb560ac8),
    69: BinaryLabel("Disable Alarm", 0xb560ae0),
    83: BinaryLabel("Verify FW Image", 0xb560af8),
    96: BinaryLabel("Enter HF Hist", 0xb560b10),
    97: BinaryLabel("Exit HF Hist", 0xb560b28),
    102: BinaryLabel("Enable BLE UART", 0xb560b40),
    106: BinaryLabel("Set RT IMU", 0xb560b70),
    109: BinaryLabel("ECG Control", 0xb560b88),
    116: BinaryLabel("Next DevConfig", 0xb560bd0),
    117: BinaryLabel("Start FF Xchg", 0xb560be8),
    120: BinaryLabel("FF Value Set", 0xb560c30),
    126: BinaryLabel("RT ECG Raw", 0xb560c78),
    142: BinaryLabel("Start FW Update", 0xb560c90),
    143: BinaryLabel("Load Firmware", 0xb560ca8),
    145: BinaryLabel("Get Hello", 0xb560cd8),
    146: BinaryLabel("Set Clock", 0xb560cf0),
    147: BinaryLabel("Get Clock", 0xb560d08),
    150: BinaryLabel("Toggle Gyro", 0xb560d50),
    159: BinaryLabel("Lock Strap", 0xb560de0),
})

def event_label(event_id: int) -> BinaryLabel | None:
    return EVENT_LABELS.get(event_id)

def command_label(command_id: int) -> BinaryLabel | None:
    """Diagnostic lookup only; must never be used to send a command."""
    return COMMAND_LABELS.get(command_id)
