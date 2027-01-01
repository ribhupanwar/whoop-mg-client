"""Offline checkpoint verifier for the pinned Android 5.483.0 APKM.
Checks known static instruction references; does not execute vendor code or
observe network requests. All addresses are file offsets in the named DEX.
"""
import hashlib
import io
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
# DEX number, file offset, opcode, expected resolved identifier.
ANCHORS = (
    (2, 0x43b41e, 0x6e, 'Lpv0/h;.g0'),
    (2, 0x43b426, 0x76, 'Lfw0/a;.<init>'),
    (2, 0x43b448, 0x72, 'Lcom/whoop/data/local/room/dao/persistent/RawDataDao;.insertList'),
    (1, 0x2aeff4, 0x6e, 'Lnv0/k;.a'),
    (1, 0x2aeffc, 0x6e, 'Lov0/b;.f'),
    (1, 0x2ae94c, 0x6e, 'Lnv0/i;.g'),
    (1, 0x2ae8be, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (1, 0x2ae8c6, 0x6e, 'Ljava/nio/ByteBuffer;.put'),
    (1, 0x3e5e28, 0x1a, 'SELECT * FROM table_raw_data WHERE raw_data_version = ? ORDER BY timestamp ASC LIMIT ?'),
    (1, 0x3e6068, 0x1a, 'payload'),
    (1, 0x3e60e2, 0x72, 'Lwb/c;.getBlob'),
    (1, 0x3e60ea, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (4, 0x5c930e, 0x6e, 'Lfw0/a;.g'),
    (4, 0x5c931e, 0x71, 'Ltz0/a;.a'),
    (4, 0x5c9120, 0x70, 'Ljava/util/zip/GZIPOutputStream;.<init>'),
    (4, 0x5c913c, 0x1a, 'application/octet-stream'),
    (4, 0x5c9154, 0x6e, 'Ljava/util/zip/GZIPOutputStream;.finish'),
    (4, 0x5c91bc, 0x6e, 'Ljava/nio/ByteBuffer;.array'),
    (4, 0x5c91c4, 0x6e, 'Ljava/io/OutputStream;.write'),
    (4, 0x5c91ca, 0x6e, 'Ljava/nio/Buffer;.limit'),
    (4, 0x5c9208, 0x71, 'Lyi3/a1;.c'),
    (1, 0x51a3e4, 0x1a, 'Content-Encoding'),
    (1, 0x51a3e8, 0x1a, 'gzip'),
    (1, 0x51a3fe, 0x1a, 'X-WHOOP-HW-VERSION'),
    (1, 0x51a414, 0x1a, 'X-WHOOP-FW-Version'),
    (1, 0x51a42a, 0x1a, 'X-WHOOP-DSP-Version'),
    (1, 0x51a440, 0x1a, 'X-WHOOP-Strap-Id'),
    (1, 0x51a45e, 0x1a, 'X-WHOOP-Binary-Version'),
    (1, 0x51a47c, 0x1a, 'X-WHOOP-Binary-Flags'),
    (1, 0x51a492, 0x1a, 'X-WHOOP-Raw-Binary-Version'),
    (6, 0x5b0f66, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadR20RawData'),
    (6, 0x5b0fa4, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadR21RawData'),
    (6, 0x5b0fd6, 0x72, 'Lcom/whoop/dataSyncService/retrofit/DataSyncApi;.uploadRawData'),
    (2, 0x240714, 0x71, 'Ljava/lang/System;.arraycopy'),
    (2, 0x24072e, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (2, 0x240748, 0x76, 'Lpw0/a;.<init>'),
    (1, 0x4c8388, 0x1a, 'SELECT version_id FROM table_metrics_data WHERE packet_revision == ? ORDER BY timestamp ASC LIMIT 1'),
    (1, 0x4c8678, 0x1a, 'SELECT * FROM table_metrics_data WHERE packet_revision == ? AND version_id == ? ORDER BY timestamp ASC LIMIT ?'),
    (1, 0x4c8840, 0x72, 'Lwb/c;.getBlob'),
    (1, 0x4c8848, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (1, 0x2b1956, 0x72, 'Lnw0/a;.a'),
    (1, 0x2b195e, 0x74, 'Ljava/nio/ByteBuffer;.array'),
    (1, 0x2b1a3a, 0x6e, 'Ljava/io/OutputStream;.write'),
    (2, 0x240224, 0x77, 'Lxv0/a;.b'),
    (2, 0x22a24c, 0x1a, 'application/octet-stream'),
    (2, 0x22a298, 0x6e, 'Lzr0/a;.a'),
    (2, 0x22a966, 0x1a, 'gzip'),
    (2, 0x22a96c, 0x78, 'Lcom/whoop/sensorDataUpload/retrofit/SensorDataApi;.uploadMetricsData'),
)


def resolve(data, offset, opcode):
    if data[:4] != b'dex\n' or data[offset] != opcode:
        raise ValueError(f'Unexpected DEX or opcode at {offset:#x}')
    index = struct.unpack_from('<H', data, offset + 2)[0]
    def table(header, idx, width):
        count, start = struct.unpack_from('<II', data, header)
        if idx >= count or start + count * width > len(data):
            raise ValueError('Invalid DEX table index')
        return start + idx * width
    def string(idx):
        pos = struct.unpack_from('<I', data, table(0x38, idx, 4))[0]
        for _ in range(5):
            byte = data[pos]
            pos += 1
            if not byte & 128:
                return data[pos:data.index(0, pos)].decode('utf-8')
        raise ValueError('Invalid string length')
    if opcode == 0x1a:
        return string(index)
    owner, _, name = struct.unpack_from('<HHI', data, table(0x58, index, 8))
    type_name = struct.unpack_from('<I', data, table(0x40, owner, 4))[0]
    return string(type_name) + '.' + string(name)


def verify(path):
    with open(path, 'rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != PIN:
            raise ValueError('APKM identity mismatch')
        f.seek(0)
        with zipfile.ZipFile(f) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as apk:
            for dex in sorted({row[0] for row in ANCHORS}):
                data = apk.read('classes.dex' if dex == 1 else f'classes{dex}.dex')
                for _, offset, opcode, expected in (row for row in ANCHORS if row[0] == dex):
                    actual = resolve(data, offset, opcode)
                    if actual != expected:
                        raise ValueError(f'classes{dex} {offset:#x}: {actual!r} != {expected!r}')
    return len(ANCHORS)


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} static checkpoints verified')
