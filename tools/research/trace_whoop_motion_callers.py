"""Read-only caller census for the pinned WHOOP 5.83.0 ARM64 executable.
Reports addresses and branch counts only, never code, weights or account data.
Direct B/BL encodings are static candidates, not a complete call graph.
"""
import argparse
from bisect import bisect_right
import hashlib
import json
import struct
import zipfile

SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
SIZE = 218610240
MAIN = 'Payload/Whoop.app/Whoop'
SEEDS = (0x106ac03bc, 0x106ac05d0, 0x106ac1e4c, 0x106ac1ec0,
         0x106ac4e04, 0x106ac5288)
MAX_TARGETS = 96
MAX_CALLERS = 64


def function_starts(data, base, text_lo, text_hi):
    starts, value, shift, current = [], 0, 0, base
    for byte in data:
        value |= (byte & 127) << shift
        if byte & 128:
            shift += 7
            if shift >= 64:
                raise ValueError('invalid function-start ULEB128')
            continue
        if value == 0:
            if shift:
                raise ValueError('noncanonical function-start terminator')
            return starts
        current += value
        if not text_lo <= current < text_hi or current % 4:
            raise ValueError('function start outside aligned text')
        starts.append(current)
        value, shift = 0, 0
    raise ValueError('missing function-start terminator')


def layout(binary):
    if len(binary) < 32 or struct.unpack_from('<II', binary) != (0xfeedfacf, 0x0100000c):
        raise ValueError('expected little-endian ARM64 Mach-O')
    count, size = struct.unpack_from('<II', binary, 16)
    if count > 4096 or 32 + size > len(binary):
        raise ValueError('invalid command table')
    pos, base, text, funcs = 32, None, None, None
    for _ in range(count):
        if pos + 8 > 32 + size:
            raise ValueError('truncated load command')
        cmd, length = struct.unpack_from('<II', binary, pos)
        if length < 8 or pos + length > 32 + size:
            raise ValueError('bad load command length')
        if cmd == 0x19:
            if length < 72:
                raise ValueError('truncated segment')
            name = binary[pos+8:pos+24].split(b'\0')[0]
            vm, vs, fo, fs = struct.unpack_from('<QQQQ', binary, pos+24)
            nsects = struct.unpack_from('<I', binary, pos+64)[0]
            if 72 + nsects*80 > length or fo+fs > len(binary):
                raise ValueError('invalid segment')
            if name == b'__TEXT':
                if base is not None:
                    raise ValueError('duplicate text segment')
                base = vm
                for j in range(nsects):
                    at = pos+72+j*80
                    if binary[at:at+16].split(b'\0')[0] != b'__text':
                        continue
                    va, sz, off = struct.unpack_from('<QQI', binary, at+32)
                    if text is not None or not sz or sz%4 or va%4 or off%4 or off<fo or off+sz>fo+fs or va<vm or va+sz>vm+vs:
                        raise ValueError('invalid text section')
                    text = (va, off, sz)
        elif cmd == 0x26:
            if length < 16 or funcs is not None:
                raise ValueError('invalid function-start command')
            off, sz = struct.unpack_from('<II', binary, pos+8)
            if not sz or off+sz > len(binary):
                raise ValueError('invalid function-start bounds')
            funcs = (off, sz)
        pos += length
    if pos != 32+size or base is None or text is None or funcs is None:
        raise ValueError('missing or invalid required commands')
    va, off, sz = text
    foff, fsz = funcs
    starts = function_starts(memoryview(binary)[foff:foff+fsz], base, va, va+sz)
    if not starts:
        raise ValueError('empty function starts')
    return text, starts


def direct_branches(text_bytes, va, starts, targets):
    if len(text_bytes)%4:
        raise ValueError('unaligned text length')
    if len(targets)>MAX_TARGETS or not set(targets).issubset(starts):
        raise ValueError('targets must be bounded exact function starts')
    result = {t: {'total': 0, 'hits': []} for t in sorted(targets)}
    for i, (word,) in enumerate(struct.iter_unpack('<I', text_bytes)):
        if word & 0x7c000000 != 0x14000000:
            continue
        pc = va + 4*i
        delta = word & 0x03ffffff
        if delta & 0x02000000:
            delta -= 0x04000000
        dst = pc + delta*4
        row = result.get(dst)
        if row is None:
            continue
        row['total'] += 1
        if len(row['hits']) >= MAX_CALLERS:
            continue
        j = bisect_right(starts, pc)-1
        entry = starts[j] if j>=0 else None
        upper = starts[j+1] if j>=0 and j+1<len(starts) else va+len(text_bytes)
        row['hits'].append({'site': pc, 'kind': 'BL' if word & 0x80000000 else 'B',
                            'entry_candidate': entry, 'span_upper_bound': upper if entry is not None else None})
    return result


def walk(text_bytes, va, starts, seeds, depth):
    if not 1 <= depth <= 3:
        raise ValueError('depth must be 1..3')
    frontier, visited, layers, omitted = set(seeds), set(), [], 0
    for _ in range(depth):
        if not frontier:
            break
        rows = direct_branches(text_bytes, va, starts, frontier)
        layers.append(rows)
        visited.update(frontier)
        # An incomplete target's retained sample must not silently become a
        # supposedly exhaustive upstream frontier. Exclude capped targets.
        upstream = {h['entry_candidate'] for t, row in rows.items() if row['total']<=MAX_CALLERS
                    for h in row['hits'] if h['entry_candidate'] is not None and h['entry_candidate']!=t}
        frontier = upstream - visited
        if len(frontier)>MAX_TARGETS:
            omitted += len(frontier)
            break
    return {'layers': layers, 'unexpanded_frontier': sorted(frontier),
            'frontier_limit_omitted': omitted,
            'scope': 'direct branch encoding candidates only; indirect dispatch, inline code and unindexed code may be missed',
            'channel_semantics_verified': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa')
    parser.add_argument('--depth', type=int, choices=(1, 2, 3), default=2)
    args = parser.parse_args()
    with zipfile.ZipFile(args.ipa) as archive:
        if archive.namelist().count(MAIN)!=1 or archive.getinfo(MAIN).file_size!=SIZE:
            raise ValueError('unexpected main executable')
        with archive.open(MAIN) as member:
            binary = member.read(SIZE+1)
    if len(binary)!=SIZE or hashlib.sha256(binary).hexdigest()!=SHA:
        raise ValueError('pinned executable SHA mismatch')
    (va, off, sz), starts = layout(binary)
    result = walk(memoryview(binary)[off:off+sz], va, starts, SEEDS, args.depth)
    print(json.dumps({'program_sha256': SHA, 'function_start_count': len(starts),
                      'seed_entries': SEEDS, **result}, indent=2))


if __name__ == '__main__':
    main()
