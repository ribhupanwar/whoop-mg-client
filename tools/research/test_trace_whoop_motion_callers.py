import struct
import unittest
from trace_whoop_motion_callers import direct_branches, function_starts, layout, walk


def branch(pc, target, call=True):
    return (0x94000000 if call else 0x14000000) | (((target-pc)//4)&0x03ffffff)


def fixture():
    # Three linked function ranges, forward and backward calls, unrelated NOP.
    return struct.pack('<12I', branch(0x1000,0x1010), 0xd503201f, 0xd503201f, 0xd503201f,
                       branch(0x1010,0x1020,False), 0xd503201f, 0xd503201f, 0xd503201f,
                       branch(0x1020,0x1000), 0xd503201f, 0xd503201f, 0xd503201f)


class TraceTests(unittest.TestCase):
    def test_starts(self):
        self.assertEqual(function_starts(bytes([16,16,16,0]),0xff0,0x1000,0x1030),[0x1000,0x1010,0x1020])

    def test_invalid_starts(self):
        for data in (bytes([1,0]),bytes([16]),bytes([0x80]*10),bytes([64,0])):
            with self.subTest(data=data), self.assertRaises(ValueError):
                function_starts(data,0xff0,0x1000,0x1030)

    def test_branches(self):
        rows = direct_branches(fixture(),0x1000,[0x1000,0x1010,0x1020],{0x1000,0x1020})
        self.assertEqual(rows[0x1000]['hits'][0]['entry_candidate'],0x1020)
        self.assertEqual(rows[0x1020]['hits'][0]['kind'],'B')
        self.assertEqual(rows[0x1020]['total'],1)

    def test_walk_cycle(self):
        r=walk(fixture(),0x1000,[0x1000,0x1010,0x1020],{0x1020},3)
        self.assertEqual([list(x) for x in r['layers']],[[0x1020],[0x1010],[0x1000]])
        self.assertEqual(r['unexpanded_frontier'],[])
        self.assertFalse(r['channel_semantics_verified'])

    def test_target_and_depth(self):
        for seed, depth in (({0x1004},1),({0x1000},4)):
            with self.assertRaises(ValueError):
                walk(fixture(),0x1000,[0x1000],seed,depth)

    def test_cap(self):
        words=[branch(0x1000+4*i,0x1200) for i in range(70)] + [0xd503201f]*59
        b=struct.pack('<129I',*words)
        r=walk(b,0x1000,[0x1000,0x1200],{0x1200},2)
        self.assertEqual(r['layers'][0][0x1200]['total'],70)
        self.assertEqual(len(r['layers'][0][0x1200]['hits']),64)
        self.assertEqual(len(r['layers']),1)

    def test_macho_layout(self):
        b=bytearray(512)
        struct.pack_into('<IIIIIIII',b,0,0xfeedfacf,0x0100000c,0,2,2,168,0,0)
        struct.pack_into('<II16sQQQQiiII',b,32,0x19,152,b'__TEXT',0xff0,512,0,512,7,5,1,0)
        struct.pack_into('<16s16sQQIIIIIIII',b,104,b'__text',b'__TEXT',0x1000,48,256,2,0,0,0,0,0,0)
        struct.pack_into('<IIII',b,184,0x26,16,400,4)
        b[256:304]=fixture();b[400:404]=bytes([16,16,16,0])
        self.assertEqual(layout(b),((0x1000,256,48),[0x1000,0x1010,0x1020]))
        struct.pack_into('<I',b,104+48,511)
        with self.assertRaises(ValueError): layout(b)


if __name__=='__main__': unittest.main()
