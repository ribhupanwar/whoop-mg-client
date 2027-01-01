"""Pin and recheck selected Android sensor routing references offline."""
import hashlib
import io
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
# DEX number, fill-array-data instruction, expected short-array elements.
ROUTES = ((9, 0x435988, (19, 22)), (9, 0x434e60, (25, 26)),
          (9, 0x435566, (7, 10, 11, 20, 21)))
# Selected exact resolved method, field or string references.
REFS = (
    (9, 0x435a18, 0x70, 'Lpv0/c;.<init>'),
    (9, 0x435a2c, 0x70, 'Lpv0/f;.<init>'),
    (9, 0x435a32, 0x6e, 'Lge2/a;.a'),
    (2, 0x228672, 0x6e, 'Lnv0/b;.b0'),
    (2, 0x22867a, 0x6e, 'Lgs2/a;.j'),
    (2, 0x228682, 0x6e, 'Lnv0/b;.X'),
    (2, 0x22868a, 0x6e, 'Lpv0/h;.g0'),
    (2, 0x228698, 0x76, 'Ltw0/a;.<init>'),
    (1, 0x5071b8, 0x1a, 'SELECT * FROM table_research_packets WHERE revision = ? ORDER BY timestamp ASC LIMIT ?'),
    (2, 0x22223a, 0x6e, 'Lnv0/b;.b0'),
    (2, 0x22224a, 0x6e, 'Lnv0/b;.X'),
    (2, 0x222252, 0x6e, 'Lnv0/b;.V'),
    (1, 0x2acef8, 0x54, 'Lnv0/b;.c'),
    (2, 0x22225c, 0x76, 'Ljw0/d;.<init>'),
    (1, 0x476548, 0x1a, 'SELECT * FROM sensor_data_packets WHERE packet_revision == ? ORDER BY timestamp ASC LIMIT ?'),
    (2, 0x227510, 0x77, 'Lxv0/a;.b'),
    (2, 0x227572, 0x6e, 'Lzr0/a;.a'),
    (2, 0x227e34, 0x78, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadResearchPackets'),
    (2, 0x22335c, 0x77, 'Lxv0/a;.b'),
    (2, 0x2233be, 0x6e, 'Lzr0/a;.a'),
    (2, 0x2239a6, 0x72, 'Lcom/whoop/pulseinformationpacket/network/PulseInformationMetricsApi;.uploadPipRawData'),
    (9, 0x435578, 0x62, 'Lyl0/t;.RAW_DATA_STREAM'),
    (6, 0x5f24be, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadRev2RawData'),
    (6, 0x5f18f6, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadDataSettings'),
    (1, 0x4e40ac, 0x6e, 'Lpv0/h;.f0'),
    (1, 0x4e40c8, 0x6e, 'Lvv0/c;.a'),
)
# Wrapper constructor const/16 and getter field checks, not inner payload lengths.
SIZES = ((5, 0x4a3358, 0x4a335c, 0x4a332c, 180),
         (1, 0x2aef60, 0x2aef64, 0x4e4064, 184))


def short_array(data, pc):
    if data[pc] != 0x26:
        raise ValueError('Expected fill-array-data')
    offset = pc + 2 * struct.unpack_from('<i', data, pc + 2)[0]
    if offset < 0 or offset + 8 > len(data):
        raise ValueError('Array target outside DEX')
    kind, width, count = struct.unpack_from('<HHI', data, offset)
    if kind != 0x300 or width != 2 or count > 64 or offset + 8 + 2 * count > len(data):
        raise ValueError('Invalid short array')
    return struct.unpack_from(f'<{count}H', data, offset + 8)


def resolve(data, pc, op):
    if data[pc] != op:
        raise ValueError(f'Opcode mismatch at {pc:#x}')
    idx = struct.unpack_from('<H', data, pc + 2)[0]
    def table(header, i, width):
        count, base = struct.unpack_from('<II', data, header)
        if i >= count or base + count * width > len(data):
            raise ValueError('Invalid DEX index')
        return base + i * width
    def string(i):
        p = struct.unpack_from('<I', data, table(56, i, 4))[0]
        for _ in range(5):
            byte = data[p]
            p += 1
            if not byte & 128:
                return data[p:data.index(0, p)].decode('utf-8')
        raise ValueError('Invalid string prefix')
    if op == 0x1a:
        return string(idx)
    owner, _, name = struct.unpack_from('<HHI', data, table(80 if op in (0x54, 0x62) else 88, idx, 8))
    return string(struct.unpack_from('<I', data, table(64, owner, 4))[0]) + '.' + string(name)


def verify(path):
    with open(path, 'rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != PIN:
            raise ValueError('Wrong APKM identity')
        f.seek(0)
        with zipfile.ZipFile(f) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as base:
            d = {n: base.read('classes.dex' if n == 1 else f'classes{n}.dex') for n in (1, 2, 5, 6, 9)}
    for n, pc, expected in ROUTES:
        if short_array(d[n], pc) != expected:
            raise ValueError(f'Route mismatch D{n} {pc:#x}')
    for n, pc, op, expected in REFS:
        if resolve(d[n], pc, op) != expected:
            raise ValueError(f'Reference mismatch D{n} {pc:#x}')
    for n, const, store, getter, size in SIZES:
        b = d[n]
        if (b[const] != 0x13 or struct.unpack_from('<h', b, const + 2)[0] != size
                or b[store] != 0x59 or b[getter] != 0x52
                or b[store + 2:store + 4] != b[getter + 2:getter + 4]):
            raise ValueError(f'Wrapper length mismatch D{n}')
    return len(ROUTES) + len(REFS) + len(SIZES)


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} semantic static checkpoints verified')
