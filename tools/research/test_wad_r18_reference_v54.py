import io
import json
import sqlite3
import unittest
from contextlib import closing
import wad_r18_reference_v54 as r

class Tests(unittest.TestCase):
    def test_reference_groups_and_timezone(self):
        text=','.join(r.COLUMNS)+'\n2026-12-12 05:30:00,2026-12-12 05:30:02,UTC+05:30,Running\n2026-12-12 05:30:02,2026-12-12 05:30:05,UTC+05:30,Unknown Label\n'
        a=r.references(io.StringIO(text))
        self.assertEqual(a[0],(1797033600,1797033602,'running'))
        self.assertEqual(a[1][2],'other_or_unmapped')
        with self.assertRaises(ValueError):r.references(io.StringIO(text+text.splitlines()[1]+'\n'))
    def test_evidence_strict_fields(self):
        h={'version':18,'unix':100,'subsecQ15':0,'recordIndex':1}
        row={'header':h,'activityClass':0,'heartRate':80,'dynamicAccelG':0.2,'stepCounter':0,'stepCadence':0}
        self.assertEqual(r.row_evidence(100,json.dumps(row)),('unknown',True,True,False,True,True))
        for value,name in [(1,'walk'),(2,'run'),(255,'unavailable'),(7,'other_raw'),(True,'missing_or_invalid'),(None,'missing_or_invalid')]:
            row['activityClass']=value
            self.assertEqual(r.row_evidence(100,json.dumps(row))[0],name)
        row['heartRate']=True
        self.assertFalse(r.row_evidence(100,json.dumps(row))[1])
        self.assertIsNone(r.row_evidence(101,json.dumps(row)))
        self.assertIsNone(r.row_evidence(100,'bad json'))
    def test_real_sqlite_and_readonly(self):
        with closing(sqlite3.connect(':memory:')) as db:
            db.execute('CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB)')
            for t,c in [(100,1),(101,2),(103,0),(105,255)]:
                v={'header':{'version':18,'unix':t,'subsecQ15':0,'recordIndex':t},'activityClass':c,'heartRate':80,'dynamicAccelG':0.1}
                db.execute('INSERT INTO history_sample VALUES (?,?)',(t,json.dumps(v)))
            db.execute('INSERT INTO history_sample VALUES (?,?)',(104,'bad'))
            result=r.evaluate(db,[(100,105,'running'),(105,107,'cycling'),(110,111,'walking')])
            a=result['groups']['running'];b=result['groups']['cycling'];c=result['groups']['walking']
            self.assertEqual((a['stored_rows'],a['qualified_r18_rows'],a['gait_walk'],a['gait_run'],a['gait_unknown'],a['longest_consecutive_joint_integer_seconds']),(4,3,1,1,1,2))
            self.assertEqual(b['gait_unavailable'],1)
            self.assertEqual(c['stored_rows'],0)
            self.assertEqual(db.execute('PRAGMA query_only').fetchone()[0],1)
            with self.assertRaises(sqlite3.Error):db.execute('DELETE FROM history_sample')
    def test_missing_schema(self):
        with closing(sqlite3.connect(':memory:')) as db:
            with self.assertRaisesRegex(ValueError,'history_sample absent'):
                r.evaluate(db,[(100,101,'running')])

if __name__=='__main__':unittest.main()
