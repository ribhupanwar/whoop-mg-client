"""Verify 42 pinned static DEX windows without redistributing executable bytes.
No vendor execution or network traffic. Not a complete call-graph verifier.
"""
import hashlib
import io
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
EXPECTED = 'bd0a9a07e7db31f44e3036c1f5b0aedb7ae9fb1feea014cd4fb694845966df12'
# DEX number, file offset, byte length; order is part of the fingerprint.
SPANS = (
    (1, 0x299bb2, 16),
    (1, 0x299c02, 6),
    (1, 0x299390, 6),
    (1, 0x2993ca, 6),
    (1, 0x2ace98, 10),
    (1, 0x2ad18c, 4),
    (1, 0x2ad5e4, 14),
    (1, 0x2ace24, 52),
    (1, 0x2acfcc, 18),
    (1, 0x2ad024, 18),
    (1, 0x29aabc, 16),
    (1, 0x29aaf0, 10),
    (1, 0x2ad080, 22),
    (1, 0x4e4110, 18),
    (2, 0x43b3ce, 8),
    (2, 0x43b41e, 14),
    (2, 0x43b448, 6),
    (2, 0x24e0ba, 8),
    (2, 0x24e30c, 44),
    (9, 0x434aa8, 24),
    (9, 0x434ae8, 6),
    (9, 0x434afa, 22),
    (9, 0x434b24, 6),
    (1, 0x57ad08, 20),
    (1, 0x57ad22, 20),
    (9, 0x459e30, 14),
    (9, 0x459edc, 48),
    (9, 0x434930, 16),
    (9, 0x434948, 6),
    (9, 0x459b54, 16),
    (9, 0x459b38, 14),
    (2, 0x24062a, 18),
    (2, 0x24065a, 14),
    (2, 0x240748, 6),
    (2, 0x2407aa, 6),
    (2, 0x22a96c, 6),
    (2, 0x22a390, 10),
    (2, 0x1ba73e, 20),
    (2, 0x1ba756, 10),
    (2, 0x1ba7e4, 8),
    (2, 0x1ba80c, 8),
    (2, 0x1ba832, 6),
)


def digest_windows(data_by_dex, spans):
    digest = hashlib.sha256()
    for dex, offset, size in spans:
        data = data_by_dex[dex]
        if offset < 0 or size <= 0 or offset + size > len(data):
            raise ValueError(f'Invalid DEX {dex} window at {offset:#x}')
        digest.update(struct.pack('<III', dex, offset, size))
        digest.update(data[offset:offset + size])
    return digest.hexdigest()


def verify(path):
    with open(path, 'rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != PIN:
            raise ValueError('APKM identity mismatch')
        source.seek(0)
        with zipfile.ZipFile(source) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as base:
            data = {dex: base.read('classes.dex' if dex == 1 else f'classes{dex}.dex')
                    for dex in sorted({row[0] for row in SPANS})}
    if any(not blob.startswith(b'dex\n') for blob in data.values()):
        raise ValueError('Invalid DEX header')
    if digest_windows(data, SPANS) != EXPECTED:
        raise ValueError('Instruction/data fingerprint mismatch')
    return len(SPANS)


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} pinned static windows verified')
