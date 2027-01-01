"""50.41 processed-stream eight-position averaging, not raw R21 inference."""
from dataclasses import dataclass
import math
import struct

QUANTIZED_MODEL_SHAPE = (45, 15, 10, 10, 1)


def _f32(x: float) -> float:
    return struct.unpack('<f', struct.pack('<f', x))[0]


@dataclass
class DescriptorReference:
    pending_count: int = 0
    pending_sum: float = 0.0

    def reset(self) -> None:
        self.pending_count = 0
        self.pending_sum = 0.0

    def append(self, values: list[float]) -> list[float] | None:
        """Exactly 100 finite positions; caller owns continuity and reset."""
        if len(values) != 100 or not all(math.isfinite(v) for v in values):
            return None
        count, total = self.pending_count, self.pending_sum
        output = []
        try:
            for value in values:
                total = _f32(total + _f32(value))
                if not math.isfinite(total):
                    return None
                count += 1
                if count == 8:
                    output.append(_f32(total / 8))
                    count, total = 0, 0.0
        except OverflowError:
            return None
        self.pending_count, self.pending_sum = count, total
        return output
