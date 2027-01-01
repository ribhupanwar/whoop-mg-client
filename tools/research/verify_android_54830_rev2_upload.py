"""Pinned offline Rev2 storage/upload checkpoints; no vendor execution or requests."""
import hashlib
import io
import sqlite3
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
TABLES = ('table_rev2_raw_data', 'table_rev2_data_settings')


def schema(table):
    if table not in TABLES:
        raise ValueError('Unknown Rev2 table')
    subtype = '`subtype` INTEGER NOT NULL, ' if table == TABLES[1] else ''
    return (
        f'CREATE TABLE IF NOT EXISTS `{table}` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, '
        '`packet_time_stamp` INTEGER NOT NULL, `sequence_no` INTEGER NOT NULL, '
        f'`metadata` TEXT NOT NULL, {subtype}`received_packet_raw` BLOB NOT NULL)',
        f'CREATE UNIQUE INDEX IF NOT EXISTS `index_{table}_packet_time_stamp_sequence_no` '
        f'ON `{table}` (`packet_time_stamp`, `sequence_no`)',
    )


ANCHORS = (
    (3, 0x339eb2, 0x1a, schema(TABLES[0])[0]),
    (3, 0x339ebc, 0x1a, schema(TABLES[0])[1]),
    (3, 0x339ec6, 0x1a, schema(TABLES[1])[0]),
    (3, 0x339ed0, 0x1a, schema(TABLES[1])[1]),
    (5, 0x36b074, 0x1a, 'INSERT OR IGNORE INTO `table_rev2_data_settings` (`id`,`packet_time_stamp`,`sequence_no`,`metadata`,`subtype`,`received_packet_raw`) VALUES (nullif(?, 0),?,?,?,?,?)'),
    (5, 0x36b648, 0x1a, 'INSERT OR IGNORE INTO `table_rev2_raw_data` (`id`,`packet_time_stamp`,`sequence_no`,`metadata`,`received_packet_raw`) VALUES (nullif(?, 0),?,?,?,?)'),
    (5, 0x36b168, 0x1a, 'DELETE FROM `table_rev2_data_settings` WHERE `id` = ?'),
    (5, 0x36b728, 0x1a, 'DELETE FROM `table_rev2_raw_data` WHERE `id` = ?'),
    (5, 0x36b3b8, 0x1a, 'SELECT * FROM table_rev2_data_settings ORDER BY id ASC LIMIT ?'),
    (5, 0x36b95c, 0x1a, 'SELECT * FROM table_rev2_raw_data ORDER BY id ASC LIMIT ?'),
    (9, 0x43430a, 0x6e, 'Lyl0/e;.a0'),
    (9, 0x434312, 0x6e, 'Lgs2/a;.j'),
    (9, 0x43431a, 0x6e, 'Lyl0/e;.Z'),
    (9, 0x43433a, 0x6e, 'Lyl0/h;.b0'),
    (9, 0x434342, 0x6e, 'Lnv0/k;.a'),
    (9, 0x43434a, 0x6e, 'Lov0/b;.f'),
    (9, 0x43435a, 0x76, 'Liw0/a;.<init>'),
    (9, 0x4356c0, 0x6e, 'Lyl0/e;.a0'),
    (9, 0x4356c8, 0x6e, 'Lgs2/a;.j'),
    (9, 0x4356d0, 0x6e, 'Lyl0/e;.Z'),
    (9, 0x4356f0, 0x6e, 'Lnv0/k;.a'),
    (9, 0x4356f8, 0x6e, 'Lov0/b;.f'),
    (9, 0x435708, 0x76, 'Liw0/c;.<init>'),
    (5, 0x36b4a0, 0x72, 'Lwb/c;.getBlob'),
    (5, 0x36b4a8, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (5, 0x36ba3e, 0x72, 'Lwb/c;.getBlob'),
    (5, 0x36ba46, 0x71, 'Ljava/nio/ByteBuffer;.wrap'),
    (6, 0x5f2d62, 0x71, 'Lkotlin/jvm/internal/k;.f'),
    (6, 0x5f219a, 0x71, 'Lkotlin/jvm/internal/k;.f'),
    (6, 0x5f2812, 0x71, 'Ltz0/a;.a'),
    (6, 0x5f1c4a, 0x71, 'Ltz0/a;.a'),
    (6, 0x5f24be, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadRev2RawData'),
    (6, 0x5f18f6, 0x72, 'Lcom/whoop/researchPacket/api/ResearchMetricsApi;.uploadDataSettings'),
    (6, 0x5f2db8, 0x6e, 'Ljava/lang/Boolean;.booleanValue'),
    (6, 0x5f21f0, 0x6e, 'Ljava/lang/Boolean;.booleanValue'),
    (6, 0x5f2df4, 0x72, 'Lgw0/b;.a'),
    (6, 0x5f222c, 0x72, 'Lgw0/a;.a'),
    (3, 0x6339c2, 0x72, 'Lhw0/d;.a'),
    (3, 0x633696, 0x72, 'Lhw0/a;.a'),
)


def resolve(data, offset, opcode):
    if offset < 0 or offset + 4 > len(data) or data[offset] != opcode:
        raise ValueError(f'Unexpected opcode at {offset:#x}')
    def table(header, index, width):
        count, start = struct.unpack_from('<II', data, header)
        if index >= count or start + count * width > len(data):
            raise ValueError('Invalid DEX index')
        return start + index * width
    def string(index):
        p, = struct.unpack_from('<I', data, table(56, index, 4))
        for _ in range(5):
            byte = data[p]
            p += 1
            if byte < 128:
                return data[p:data.index(0, p)].decode('ascii')
        raise ValueError('Invalid DEX string')
    index, = struct.unpack_from('<H', data, offset + 2)
    if opcode == 0x1a:
        return string(index)
    owner, _, name = struct.unpack_from('<HHI', data, table(88, index, 8))
    owner_index, = struct.unpack_from('<I', data, table(64, owner, 4))
    return string(owner_index) + '.' + string(name)


def verify(path):
    with open(path, 'rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != PIN:
            raise ValueError('APKM identity mismatch')
        source.seek(0)
        with zipfile.ZipFile(source) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as base:
            for dex in sorted({n for n, _, _, _ in ANCHORS}):
                data = base.read(f'classes{dex}.dex')
                for _, offset, opcode, expected in (a for a in ANCHORS if a[0] == dex):
                    if resolve(data, offset, opcode) != expected:
                        raise ValueError(f'DEX {dex} reference mismatch at {offset:#x}')
                if dex == 6:
                    for branch in (0x5f2dc0, 0x5f21f8):
                        # if-nez v4 -> deletion route; false -> explicit return.
                        if data[branch:branch+4] != bytes.fromhex('39040800') or data[branch+14] != 0x11:
                            raise ValueError('Upload-success guard mismatch')
    return len(ANCHORS) + 2


def synthetic_duplicate_probe(table):
    """Demonstrate SQL uniqueness only, never physical or runtime data loss."""
    with sqlite3.connect(':memory:') as db:
        for statement in schema(table):
            db.execute(statement)
        columns = 'packet_time_stamp, sequence_no, metadata, received_packet_raw'
        values = (123, 7, 'first', b'one')
        second = (123, 7, 'second', b'two')
        if table == TABLES[1]:
            columns += ', subtype'
            values += (1,)
            second += (2,)
        placeholders = ','.join('?' for _ in values)
        insert = f'INSERT OR IGNORE INTO {table} ({columns}) VALUES ({placeholders})'
        db.execute(insert, values)
        db.execute(insert, second)
        return db.execute(f'SELECT metadata, received_packet_raw FROM {table} ORDER BY id').fetchall()


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} static references/branch guards verified')
    for name in TABLES:
        print(name, synthetic_duplicate_probe(name))
