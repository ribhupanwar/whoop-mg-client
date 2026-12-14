import json
import math
from pathlib import Path
import unittest
from tools.activity_dsads_cardio_pilot import describe, expected_paths, evaluate, KNOWN


def segment(offset=0, outside=0):
    rows=[]
    for i in range(125):
        p=[outside]*45
        p[9:15]=[math.sin(i/6+j)+offset for j in range(6)]
        rows.append(','.join(map(str,p)))
    return '\n'.join(rows)


def fixtures():
    return [{"path":path,"git_blob_sha1":"a"*40,
             "features":[float({"cycling":0,"elliptical":20,"rowing":40}.get(label,100))]*32}
            for path,(_,_,_,label) in expected_paths().items()]


class CardioPilotTests(unittest.TestCase):
    def test_fixed_split(self):
        expected=expected_paths()
        self.assertEqual(len(expected),76)
        result=evaluate(fixtures())
        self.assertEqual((result['train'],result['calibration'],result['test']),(32,16,28))
        self.assertEqual((result['correct'],result['known'],result['unknown_rejected'],result['unknown']),(16,16,12,12))

    def test_six_axis_only_and_shape(self):
        a=describe(segment(outside=0))
        self.assertEqual(len(a),32)
        self.assertEqual(a,describe(segment(outside=999)))
        self.assertNotEqual(a,describe(segment(offset=1)))
        for text in (segment()+'\n'+','.join(['0']*45),segment().split('\n')[0],
                     segment().replace('0,','nan,',1).replace('1.0,','nan,',1)):
            if text.count('\n')!=124:
                with self.assertRaises(ValueError): describe(text)
        lines=segment().splitlines()
        fields=lines[0].split(','); fields[9]='nan'; lines[0]=','.join(fields)
        with self.assertRaises(ValueError): describe('\n'.join(lines))

    def test_missing_duplicate_invalid_manifest(self):
        rows=fixtures()
        for invalid in (rows[:-1],rows+[rows[0]], [{**rows[0],"features":[0]*31}]+rows[1:],
                        [{**rows[0],"git_blob_sha1":"bad"}]+rows[1:]):
            with self.assertRaises(ValueError): evaluate(invalid)

    def test_frozen_public_manifest_reproduces_pilot(self):
        path=Path(__file__).resolve().parents[1]/"tools/activity_dsads_cardio_pilot_manifest.json"
        doc=json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual(doc["domain"],"dsads-right-arm-25hz-five-second-hybrid-v1")
        rows=doc["rows"]
        self.assertEqual(len({r["git_blob_sha1"] for r in rows}),76)
        out=evaluate(rows)
        self.assertEqual((out["train"],out["calibration"],out["test"]),(32,16,28))
        self.assertEqual((out["forced_correct"],out["known"],out["correct"],out["accepted"]),
                         (15,16,9,10))
        self.assertEqual((out["unknown_rejected"],out["unknown"]),(12,12))
        self.assertEqual(out["confusion"]["elliptical"],{"unknown":4})
        self.assertEqual(out["confusion"]["cycling"],{"cycling":7,"elliptical":1})
        self.assertEqual(out["confusion"]["rowing"],{"unknown":2,"rowing":2})

    def test_calibration_failure_is_unknown(self):
        rows=fixtures()
        lookup=expected_paths()
        for row in rows:
            a,p,_,label=lookup[row['path']]
            if p in (5,6) and a==14:
                row['features']=[0.]*32
        result=evaluate(rows)
        self.assertNotIn('elliptical',result['calibrated_classes'])
        self.assertEqual(result['per_class']['elliptical']['accepted'],0)


if __name__=='__main__': unittest.main()
