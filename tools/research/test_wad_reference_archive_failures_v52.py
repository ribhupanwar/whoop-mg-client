import errno
import json
import subprocess
import unittest
from unittest.mock import patch
import zipfile
import wad_reference_archive_v47 as r

class FailureTests(unittest.TestCase):
    def test_known_node_error(self):
        e=r.evaluator_error('Warning: private path\nCoverage audit failed; no metrics published: required archive schema missing; no conflict-safe qualification\n','archive evaluation')
        self.assertEqual(str(e),'archive evaluation: missing required history/revision/conflict table')
    def test_unknown_private_error_not_emitted(self):
        e=r.evaluator_error('Coverage audit failed; no metrics published: PRIVATE_PATH\n','self-test')
        self.assertEqual(str(e),'self-test: unclassified evaluator failure')
    def test_multiple_known_reasons_ambiguous(self):
        e=r.evaluator_error('Coverage audit failed; no metrics published: database is locked\nCoverage audit failed; no metrics published: disk I/O error\n','archive evaluation')
        self.assertEqual(str(e),'archive evaluation: unclassified evaluator failure')
    def test_invoke_rejects_failed_partial_output(self):
        p=subprocess.CompletedProcess([],1,'{"format":"ok"}','Coverage audit failed; no metrics published: database is locked\n')
        with patch.object(r.subprocess,'run',return_value=p):
            with self.assertRaisesRegex(r.CoverageFailure,'archive evaluation: SQLite database locked'):
                r.invoke(['node','x','private.csv'],lambda x: True)
    def test_success_and_invalid_json(self):
        for data in ['{"ok":true}','private path']:
            p=subprocess.CompletedProcess([],0,data,'')
            with patch.object(r.subprocess,'run',return_value=p):
                if data.startswith('{'):
                    self.assertEqual(r.invoke(['node','x','--self-test'],lambda x:x['ok']),{'ok':True})
                else:
                    with self.assertRaisesRegex(r.CoverageFailure,'self-test: invalid evaluator JSON'):
                        r.invoke(['node','x','--self-test'],lambda x:True)
    def test_timeout(self):
        with patch.object(r.subprocess,'run',side_effect=subprocess.TimeoutExpired(['PRIVATE'],900)):
            with self.assertRaisesRegex(r.CoverageFailure,'self-test: evaluator timeout'):
                r.invoke(['node','x','--self-test'],lambda x:True)
    def test_local_failures_are_safe(self):
        examples=[(zipfile.BadZipFile('PRIVATE'),'ZIP archive integrity or CRC check failed'),(FileNotFoundError('PRIVATE'),'required local file or runtime missing'),(PermissionError('PRIVATE'),'local file permission denied'),(OSError(errno.ENOSPC,'PRIVATE'),'insufficient temporary disk space'),(ValueError('PRIVATE'),'unclassified local failure')]
        for exc,msg in examples:self.assertEqual(r.failure_reason(exc),msg)
    def test_existing_guards_still_fail_closed(self):
        with self.assertRaises(ValueError):r.require(False,'invalid SQLite header')
        self.assertEqual(r.failure_reason(r.CoverageFailure('invalid SQLite header')),'invalid SQLite header')

if __name__=='__main__':unittest.main()
