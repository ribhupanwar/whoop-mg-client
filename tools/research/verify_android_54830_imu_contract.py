"""Offline Android R21 contract checks and a research-only paired IMU view."""
import hashlib
import io
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
ACCEL_FULL_SCALE = (0, 2, 4, 8, 16)
GYRO_FULL_SCALE = (0, 125, 250, 500, 1000, 2000)
ACCEL_OFFSETS = (20, 220, 420)
GYRO_OFFSETS = (632, 832, 1032)
# Actual const/16 instructions in the R21 wrapper constructor.
OFFSETS = ((0x4a3550, 14), (0x4a3570, 16), (0x4a3590, 18),
           (0x4a35b0, 622), (0x4a35d0, 624), (0x4a35f6, 20),
           (0x4a3610, 220), (0x4a3628, 420), (0x4a3646, 632),
           (0x4a3660, 832), (0x4a3678, 1032), (0x4a3688, 1244))
# DEX-local reference checkpoints, not a whole-program call graph.
REFS = (
    (1, 0x2aeac8, 0x70, 'Lov0/b;.d'),
    (1, 0x2aead0, 0x6e, 'Lvv0/c;.a'),
    (1, 0x2b163a, 0x70, 'Ljava/util/zip/CRC32;.<init>'),
    (1, 0x299a70, 0x6e, 'Lov0/b;.i'),
    (1, 0x2af0bc, 0x70, 'Lpv0/e;.<init>'),
    (2, 0x23e512, 0x71, 'Lhl0/b;.a'),
    (2, 0x23e51a, 0x72, 'Lgm0/a$b;.d0'),
    (2, 0x2291be, 0x6e, 'Lpv0/h;.i0'),
    (9, 0x1c3124, 0x6e, 'Lpv0/h;.i0'),
    (9, 0x435a32, 0x6e, 'Lge2/a;.a'),
    (2, 0x2282ee, 0x72, 'Ljava/util/List;.add'),
    (5, 0x362e04, 0x76, 'Lhl0/a;.<init>'),
    (5, 0x3631d8, 0x1a, 'ImuData(timeStamp='),
    (5, 0x3631e8, 0x1a, ', samplingFrequency='),
    (5, 0x363218, 0x1a, ', numberOfAccelReadings='),
    (5, 0x363228, 0x1a, ', accelX='),
    (5, 0x363238, 0x1a, ', accelY='),
    (5, 0x36323c, 0x1a, ', accelZ='),
    (5, 0x363246, 0x1a, ', numberOfGyroReadings='),
    (5, 0x363256, 0x1a, ', gyroX='),
    (5, 0x363266, 0x1a, ', gyroY='),
    (5, 0x36326a, 0x1a, ', gyroZ='),
    (5, 0x363274, 0x1a, ', accelRange='),
    (5, 0x363278, 0x1a, ', gyroRange='),
    (8, 0x43fb00, 0x1a, 'StrapImuScale(accelFullScaleG='),
    (8, 0x43fb04, 0x1a, ', gyroFullScaleDps='),
    (8, 0x43f65a, 0x6e, 'Lq52/f$a;.a'),
    (8, 0x43f66a, 0x6e, 'Lq52/l;.a'),
    (8, 0x43f6a8, 0x6e, 'Lq52/k;.a'),
    (8, 0x440168, 0x6e, 'Lq52/f;.a'),
    (8, 0x4401ae, 0x6e, 'Lq52/f;.f'),
    (8, 0x440132, 0x6e, 'Lq52/o;.a'),
    (8, 0x440150, 0x6e, 'Lq52/o;.b'),
    (8, 0x44073a, 0x71, 'Ljava/time/Instant;.ofEpochSecond'),
    (11, 0xb7e6c, 0x6e, 'Ljava/nio/ShortBuffer;.get'),
)


def resolve(data, pc, op):
    if data[pc] != op:
        raise ValueError(f'Wrong opcode at {pc:#x}')
    idx = struct.unpack_from('<H', data, pc + 2)[0]
    def table(header, index, width):
        count, base = struct.unpack_from('<II', data, header)
        if index >= count or base + count * width > len(data):
            raise ValueError('Invalid DEX table')
        return base + width * index
    def string(index):
        pos = struct.unpack_from('<I', data, table(56, index, 4))[0]
        for _ in range(5):
            byte = data[pos]
            pos += 1
            if byte < 128:
                return data[pos:data.index(0, pos)].decode('utf-8')
        raise ValueError('Invalid DEX string prefix')
    if op == 0x1a:
        return string(idx)
    owner, _, name = struct.unpack_from('<HHI', data, table(88, idx, 8))
    return string(struct.unpack_from('<I', data, table(64, owner, 4))[0]) + '.' + string(name)


def verify(path):
    with open(path, 'rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != PIN:
            raise ValueError('Wrong APKM identity')
        source.seek(0)
        with zipfile.ZipFile(source) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as apk:
            data = {n: apk.read('classes.dex' if n == 1 else f'classes{n}.dex') for n in (1, 2, 5, 8, 9, 11)}
    for n, pc, op, expected in REFS:
        if resolve(data[n], pc, op) != expected:
            raise ValueError(f'Reference mismatch D{n} {pc:#x}')
    for pc, value in OFFSETS:
        if data[5][pc] != 0x13 or struct.unpack_from('<h', data[5], pc + 2)[0] != value:
            raise ValueError(f'R21 offset mismatch {pc:#x}')
    # Exact executable const-wide encodings; no proprietary weights copied.
    accel = tuple(struct.unpack_from('<d', bytes(6) + data[8][pc+2:pc+4])[0]
                  for pc in (0x43fb7c, 0x43fb88, 0x43fb94, 0x43fba0))
    gyro = tuple(struct.unpack_from('<d', data[8], pc+2)[0]
                 for pc in (0x43fbc0, 0x43fbd2, 0x43fbe4, 0x43fbf6, 0x43fc08))
    if accel != ACCEL_FULL_SCALE[1:] or gyro != GYRO_FULL_SCALE[1:]:
        raise ValueError('Scale table mismatch')
    for pc in (0x43fa60, 0x43fab0):
        if data[8][pc] != 0x19 or struct.unpack_from('<d', bytes(6) + data[8][pc+2:pc+4])[0] != 32768:
            raise ValueError('Normalization divisor mismatch')
    return len(REFS) + len(OFFSETS) + len(accel) + len(gyro) + 2


def paired_r21(inner, expected_rate=100):
    """Strict research view: both axes required; no production or CRC policy change.

    Accepts decoded inner bytes only. Caller must validate frame/CRC separately.
    Range codes use the pinned Android table; other firmware calibration is unproven.
    """
    if len(inner) != 1232 or inner[1] != 21 or inner[0] not in (0x2b, 0x2f):
        raise ValueError('Not a qualified R21 inner payload')
    rate, na = struct.unpack_from('<HH', inner, 14)
    ng, = struct.unpack_from('<H', inner, 622)
    ar, gr = inner[18], inner[624]
    if rate <= 0 or rate != expected_rate or not 0 < na == ng <= 100:
        raise ValueError('Unqualified paired count or rate')
    if not 0 < ar < len(ACCEL_FULL_SCALE) or not 0 < gr < len(GYRO_FULL_SCALE):
        raise ValueError('Unknown sensor range')
    def axes(offsets, fullscale):
        return tuple(tuple(struct.unpack_from('<h', inner, base + 2*i)[0] * fullscale / 32768
                           for base in offsets) for i in range(na))
    return rate, axes(ACCEL_OFFSETS, ACCEL_FULL_SCALE[ar]), axes(GYRO_OFFSETS, GYRO_FULL_SCALE[gr])


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} semantic checkpoints verified')
