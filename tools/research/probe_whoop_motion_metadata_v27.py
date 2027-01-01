"""Pinned, read-only WHOOP motion metadata/branch probe; no model or code export.
Requires trace_whoop_motion_callers.py (V25) in the same directory.
"""
import argparse
from bisect import bisect_right
import hashlib
import json
import re
import struct
import unittest
import zipfile

from trace_whoop_motion_callers import SHA, SIZE, MAIN, layout

PROTOCOLS = (0x10aa27504, 0x10aa275b8)
ENTRIES = (0x106a423f8, 0x106a45734, 0x106a5aba4, 0x106a73c20,
           0x106ac03bc, 0x106ac05d0, 0x106ac1e4c, 0x106ac1ec0,
           0x106ac4e04, 0x106ac5288)
TABLES = (0x10b892cd0, 0x10b892cf8)
MAX_TYPES = 180
IDENT = re.compile(r'[A-Za-z_][A-Za-z0-9_.$]{0,159}\Z')
MOTION = re.compile(r'motion|imu|acceleromet|gyroscop|gravity|quaternion|sensorfusion', re.I)
FEATURE = re.compile(r'feature|signal|preprocess|resampl|orient|channel|sample|window|kernel|classifier|repdetector|gravity|quaternion|accel|gyro|angularvelocity', re.I)


class Image:
    def __init__(self, data):
        self.data = data
        self.text, self.starts = layout(data)
        self.segments, self.sections = [], {}
        count = struct.unpack_from('<I', data, 16)[0]
        pos = 32
        for _ in range(count):
            cmd, length = struct.unpack_from('<II', data, pos)
            if cmd == 0x19:
                va, vs, off, fs = struct.unpack_from('<QQQQ', data, pos+24)
                if fs > vs:
                    raise ValueError('invalid file-backed segment')
                if fs:
                    self.segments.append((va, va+fs, off))
                n = struct.unpack_from('<I', data, pos+64)[0]
                for i in range(n):
                    p = pos+72+80*i
                    name = data[p:p+16].split(b'\0')[0]
                    if name != b'__swift5_types':
                        continue
                    a, sz, o = struct.unpack_from('<QQI', data, p+32)
                    if name in self.sections or sz%4 or o<off or o+sz>off+fs or a<va or a+sz>va+fs:
                        raise ValueError('invalid Swift type section')
                    self.sections[name] = (a, sz)
            pos += length

    def read(self, va, size):
        if size < 0 or size > 65536:
            raise ValueError('read bound')
        m = [o+va-a for a,b,o in self.segments if a <= va and va+size <= b]
        if len(m) != 1:
            raise ValueError('unmapped/ambiguous virtual address')
        return self.data[m[0]:m[0]+size]

    def u32(self, va):
        return struct.unpack('<I', self.read(va,4))[0]

    def rel(self, va, indirectable=False):
        d = struct.unpack('<i', self.read(va,4))[0]
        if not d:
            return None
        if indirectable and d&1:
            raise ValueError('indirect relative pointer not resolved')
        return va+d

    def ident(self, va):
        if va is None:
            return None
        out = bytearray()
        for i in range(160):
            b = self.read(va+i,1)[0]
            if not b:
                s = out.decode('ascii')
                if not IDENT.fullmatch(s):
                    raise ValueError('non-identifier')
                return s
            out.append(b)
        raise ValueError('unterminated identifier')


def context_chain(im, va):
    names, seen = [], set()
    for _ in range(12):
        if va in seen:
            raise ValueError('context cycle')
        seen.add(va)
        kind = im.u32(va)&31
        if kind not in (0,3,16,17,18):
            raise ValueError('unsupported context kind')
        names.append(im.ident(im.rel(va+8)))
        va = im.rel(va+4, indirectable=True)
        if va is None:
            return list(reversed(names))
    raise ValueError('context depth exceeded')


def protocol(im, va):
    if im.u32(va)&31 != 3:
        raise ValueError('not a Swift protocol descriptor')
    sig, n = im.u32(va+12), im.u32(va+16)
    if sig>128 or n>128:
        raise ValueError('protocol count bound')
    start = va+24+12*sig
    return {'address': hex(va), 'context': context_chain(im,va),
            'signature_requirements': sig, 'requirements': [
                {'index': i, 'kind': im.u32(start+i*8)&15,
                 'instance_bit': bool(im.u32(start+i*8)&16),
                 'default_candidate': hex(im.rel(start+i*8+4)) if im.rel(start+i*8+4) is not None else None}
                for i in range(n)]}


def fields(im, desc):
    p = im.rel(desc+16)
    if p is None:
        return []
    _, stride, count = struct.unpack('<HHI', im.read(p+8,8))
    if not 12<=stride<=256 or count>512:
        raise ValueError('field descriptor bound')
    return [im.ident(im.rel(p+16+i*stride+8)) for i in range(count)]


def type_candidates(im):
    va, sz = im.sections[b'__swift5_types']
    if sz//4>100000:
        raise ValueError('type count bound')
    out, failures, matched = [], 0, 0
    for record in range(va,va+sz,4):
        try:
            d = im.rel(record)
            if d is None or im.u32(d)&31 not in (16,17,18):
                continue
            names = context_chain(im,d)
            f = fields(im,d)
            full = '.'.join(names)
            if not (MOTION.search(full) and FEATURE.search(full+' '+' '.join(x or '' for x in f)) or
                    FEATURE.search(names[-1]) and sum(bool(MOTION.search(x or '')) for x in f)>=2):
                continue
            matched += 1
            if len(out)<MAX_TYPES:
                out.append({'type': full, 'descriptor': hex(d), 'field_count': len(f),
                            'fields': f[:64], 'fields_capped': len(f)>64,
                            'accessor_candidate': hex(im.rel(d+12)) if im.rel(d+12) is not None else None})
        except (ValueError, UnicodeError, struct.error, TypeError):
            failures += 1
    return {'records': sz//4, 'unresolved_or_invalid': failures, 'matched': matched,
            'capped': matched>len(out), 'candidates': out}


def sign(x,n):
    return x-(1<<n) if x&(1<<(n-1)) else x


def span_summary(im, entry):
    j = bisect_right(im.starts,entry)-1
    if j<0 or im.starts[j]!=entry:
        raise ValueError('not an exact function start')
    upper = im.starts[j+1] if j+1<len(im.starts) else im.text[0]+im.text[2]
    if not 0<upper-entry<=65536 or (upper-entry)%4:
        raise ValueError('span exceeds bounded aligned size')
    words = [w for w, in struct.iter_unpack('<I',im.read(entry,upper-entry))]
    calls, indirect, tables = [], [], []
    for i,w in enumerate(words):
        pc = entry+4*i
        if w&0x7c000000 == 0x14000000:
            calls.append({'site':hex(pc),'kind':'BL' if w&0x80000000 else 'B',
                          'target':hex(pc+4*sign(w&0x3ffffff,26))})
        if w&0xfffffc1f in (0xd63f0000,0xd61f0000):
            indirect.append({'site':hex(pc),'kind':'BLR' if w&0xfffffc1f==0xd63f0000 else 'BR',
                             'register':(w>>5)&31})
        if i+1<len(words) and w&0x9f000000==0x90000000:
            a = words[i+1]
            reg = w&31
            if a&0xff800000==0x91000000 and (a>>5)&31==reg and reg!=31:
                page = (pc&~4095) + (sign(((w>>5)&0x7ffff)<<2 | ((w>>29)&3),21)<<12)
                target = page+(((a>>10)&4095)<<(12 if a&(1<<22) else 0))
                if target in TABLES:
                    tables.append({'site':hex(pc),'table':hex(target),'result_register':a&31})
    return {'entry':hex(entry),'upper':hex(upper),'instruction_positions':len(words),
            'direct_count':len(calls),'direct':calls[:128], 'direct_capped':len(calls)>128,
            'indirect_count':len(indirect),'indirect':indirect[:128], 'indirect_capped':len(indirect)>128,
            'known_table_address_pairs':tables[:64], 'table_pairs_capped':len(tables)>64}


def audit(data):
    im = Image(data)
    result = {'program_sha256':SHA, 'function_starts':len(im.starts), 'protocols':[], 'spans':[]}
    for va in PROTOCOLS:
        try:
            result['protocols'].append(protocol(im,va))
        except (ValueError,UnicodeError,struct.error) as e:
            result['protocols'].append({'address':hex(va),'status':'unsupported','reason':str(e)})
    for va in ENTRIES:
        try:
            result['spans'].append(span_summary(im,va))
        except ValueError as e:
            result['spans'].append({'entry':hex(va),'status':'unsupported','reason':str(e)})
    result['type_candidates'] = type_candidates(im)
    result['channel_semantics_verified'] = False
    result['note'] = 'Static metadata and instruction encodings only; no execution, reachability or named witness-slot assignment established.'
    return result


class Checks(unittest.TestCase):
    def test_sign(self):
        self.assertEqual(sign(0x3ffffff,26),-1)
        self.assertEqual(sign(0x100,26),256)

    def test_span(self):
        class Fake:
            starts=[0x1000,0x1010]
            text=(0x1000,0,16)
            def read(self,va,n):
                return struct.pack('<4I',0x94000002,0xd63f0100,0xd61f0200,0x17fffffd)
        s=span_summary(Fake(),0x1000)
        self.assertEqual([x['target'] for x in s['direct']],['0x1008','0x1000'])
        self.assertEqual([x['register'] for x in s['indirect']],[8,16])
        with self.assertRaises(ValueError): span_summary(Fake(),0x1004)

    def test_table_pair(self):
        entry=0x106a4268c; target=TABLES[0]; page=(target&~4095)-(entry&~4095)
        imm=(page>>12)&0x1fffff
        adrp=0x90000000 | ((imm&3)<<29) | ((imm>>2)<<5) | 8
        add=0x91000000 | ((target&4095)<<10) | (8<<5) | 9
        class Fake:
            starts=[entry,entry+8]; text=(entry,0,8)
            def read(self,va,n): return struct.pack('<II',adrp,add)
        self.assertEqual(span_summary(Fake(),entry)['known_table_address_pairs'],
                         [{'site':hex(entry),'table':hex(target),'result_register':9}])

    def test_fields(self):
        b=bytearray(128)
        struct.pack_into('<i',b,16,16)
        struct.pack_into('<HHI',b,40,0,12,1)
        struct.pack_into('<i',b,56,24)
        b[80:86]=b'gyroX\0'
        im=Image.__new__(Image); im.data=b; im.segments=[(0x1000,0x1080,0)]
        self.assertEqual(fields(im,0x1000),['gyroX'])

    def test_relative_protocol(self):
        b=bytearray(128)
        struct.pack_into('<IiIIII',b,0,3,0,56,0,1,0)
        struct.pack_into('<Ii',b,24,0x11,0)
        b[64:73]=b'TestProto'
        im=Image.__new__(Image); im.data=b; im.segments=[(0x1000,0x1080,0)]
        p=protocol(im,0x1000)
        self.assertEqual(p['context'],['TestProto'])
        self.assertEqual(p['requirements'][0]['kind'],1)
        self.assertTrue(p['requirements'][0]['instance_bit'])
        with self.assertRaises(ValueError): im.read(0x107f,4)

    def test_context_indirect(self):
        im=Image.__new__(Image); im.data=struct.pack('<Ii',0,5); im.segments=[(0x1000,0x1008,0)]
        with self.assertRaises(ValueError): im.rel(0x1004,True)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('ipa',nargs='?'); p.add_argument('--self-test',action='store_true')
    a=p.parse_args()
    if a.self_test:
        r=unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(Checks))
        if not r.wasSuccessful(): raise SystemExit(1)
    if not a.ipa:
        if not a.self_test: p.error('supply IPA or --self-test')
        return
    with zipfile.ZipFile(a.ipa) as z:
        if z.namelist().count(MAIN)!=1 or z.getinfo(MAIN).file_size!=SIZE:
            raise ValueError('unexpected executable')
        with z.open(MAIN) as f: data=f.read(SIZE+1)
    if len(data)!=SIZE or hashlib.sha256(data).hexdigest()!=SHA:
        raise ValueError('pinned executable SHA mismatch')
    print(json.dumps(audit(data),indent=2))


if __name__=='__main__': main()
