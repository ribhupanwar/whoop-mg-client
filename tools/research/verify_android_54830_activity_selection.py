"""Pinned offline regression for selected Android activity-result references.

Only instruction-window fingerprints are checked; this is not a complete
call graph, execution trace, or proof of inference location.
"""
import hashlib
import io
import struct
import sys
import zipfile

PIN = '7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0'
EXPECTED = 'e9054c895421fad11f1e36ce2bcabc62c8b3d26ea9fd551995a3db8d7194ca28'
# DEX number, then DEX-local offsets of independently inspected instructions.
POINTS = {
    1: (0x28b5e6, 0x28b62e, 0x28b636, 0x28b66e, 0x3c7c3c, 0x3c7c44,
        0x28b7a2, 0x28b7ea, 0x28b7f2, 0x28b82a, 0x3c7f14, 0x3c7f1c),
    2: (0x1b8e02, 0x1b8afe, 0x1b8b4e, 0x48a31c, 0x48a3be, 0x48a3ca,
        0x48a3da, 0x233918, 0x23393c, 0x1b8cae, 0x2919ba, 0x2919ca,
        0x291a58, 0x291a78, 0x291a88, 0x291a90, 0x291a98, 0x291afa,
        0x291b08, 0x18fde6, 0x18fdf2, 0x18fdfc, 0x18fe06),
    6: (0x278c4e, 0x278c5a, 0x279090, 0x27909c, 0x2790a6, 0x2790b0,
        0x2790ba, 0x2790c4, 0x2790ce, 0x2790d8, 0x2790e2, 0x279bda,
        0x279be6, 0x22a378, 0x22a38c, 0x2794ec),
    9: (0x4d06d2, 0x4d06d6, 0x4d06e0),
}


def fingerprint(data, points=POINTS):
    digest = hashlib.sha256()
    for n, offsets in points.items():
        blob = data[n]
        if not blob.startswith(b'dex\n'):
            raise ValueError('Invalid DEX header')
        for p in offsets:
            if p < 0 or p % 2 or p + 4 > len(blob):
                raise ValueError('Invalid instruction offset')
            op = blob[p]
            if op not in (0x1a, 0x1f, 0x54, 0x62, 0x6e, 0x70, 0x72, 0x76):
                raise ValueError(f'Unexpected opcode: {op:#x}')
            w = 6 if op in (0x6e, 0x70, 0x72, 0x76) else 4
            if p + w > len(blob):
                raise ValueError('Truncated instruction')
            digest.update(struct.pack('<III', n, p, w))
            digest.update(blob[p:p+w])
    return digest.hexdigest()


def verify(path):
    with open(path, 'rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != PIN:
            raise ValueError('APKM identity mismatch')
        f.seek(0)
        with zipfile.ZipFile(f) as outer, zipfile.ZipFile(io.BytesIO(outer.read('base.apk'))) as base:
            data = {n: base.read('classes.dex' if n == 1 else f'classes{n}.dex') for n in POINTS}
    if fingerprint(data) != EXPECTED:
        raise ValueError('Instruction fingerprint mismatch')
    return sum(map(len, POINTS.values()))


if __name__ == '__main__':
    print(f'{verify(sys.argv[1])} pinned instruction windows verified')
