import hashlib
import json
from pathlib import Path
import tempfile
import unittest
import zipfile
try:
    from tools import research_activity_recgym_acquire as acquire
    from tools import research_activity_recgym as base
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    acquire=None


@unittest.skipIf(acquire is None,"scientific dependencies installed in replay CI")
class RecGymAcquireTests(unittest.TestCase):
    def test_metadata_identity_and_url_scope(self):
        u=acquire.UCI_PREFIX+"data.csv"
        payload={"status":200,"data":{"uci_id":1128,"name":"RecGym",
                                    "dataset_doi":"10.24432/C5PW4K","data_url":u}}
        self.assertEqual(acquire.metadata_url(payload),u)
        for uri in ("https://evil.test/1128/data.csv","https://archive.ics.uci.edu/static/public/99/data.csv",
                    "http://archive.ics.uci.edu/static/public/1128/data.csv",
                    "https://archive.ics.uci.edu/static/public/1128/../99/data.csv"):
            with self.assertRaises(ValueError):
                acquire.metadata_url({**payload,"data":{**payload["data"],"data_url":uri}})
        with self.assertRaises(ValueError):acquire.metadata_url({**payload,"data":{**payload["data"],"uci_id":7}})

    @staticmethod
    def csv_bytes():
        lines=["Subject,Session,Position,Workout,A_x,A_y,A_z,G_x,G_y,G_z,C_1\n"]
        for person in range(1,11):
            for day in range(1,6):
                for pos in ("wrist","pocket","leg"):
                    for label in base.LABELS:
                        lines.append(f"{person},{day},{pos},{label},.1,.2,.3,.4,.5,.6,.7\n")
        return "".join(lines).encode()

    def test_bad_csv_to_valid_author_archive(self):
        raw=self.csv_bytes()
        # Build a deterministic archive first, then pass its test-only identity.
        from io import BytesIO
        b=BytesIO()
        with zipfile.ZipFile(b,"w",compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr("RecGym.csv",raw)
        archive=b.getvalue()
        identity=(len(archive),hashlib.sha256(archive).hexdigest())
        def fetch(url,path,maximum,minimum,timeout):
            if url==acquire.UCI_METADATA:raise OSError("unavailable")
            if url==acquire.AUTHOR_KAGGLE:
                path.write_bytes(archive)
            else:path.write_text("not a dataset")
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);manifest=root/"manifest.json"
            rows,audit=acquire.acquire(root/"data",manifest,fetch,1,identity)
            self.assertEqual(len(rows),50)
            self.assertEqual(audit["sourceRoute"],"author-kaggle-zip")
            m=json.loads(manifest.read_text())
            self.assertEqual(m["selected"],"author-kaggle-zip")
            self.assertTrue(m["attempts"][-1]["pinnedIdentityMatched"])
            self.assertEqual(audit["sourcePositionLabels"]["leg"],50*len(base.LABELS))
            self.assertEqual(audit["positions"]["calf"],50*len(base.LABELS))
            self.assertEqual(audit["wristRows"],50*len(base.LABELS))
            self.assertEqual([i["status"] for i in m["attempts"]],["unavailable","rejected","rejected","validated"])

    def test_valid_direct_csv_has_exact_digest(self):
        raw=self.csv_bytes()
        def fetch(url,path,maximum,minimum,timeout):
            if url==acquire.UCI_METADATA:
                path.write_text(json.dumps({"status":200,"data":{"uci_id":1128,"name":"RecGym",
                   "data_url":acquire.UCI_PREFIX+"data.csv"}}))
            else:path.write_bytes(raw)
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            _,audit=acquire.acquire(root/"data",root/"manifest.json",fetch,1)
            self.assertEqual(audit["sourceSha256"],hashlib.sha256(raw).hexdigest())
            self.assertEqual(audit["sourceRoute"],"uci-metadata-csv")
            self.assertEqual(audit["sourceFormat"],"csv")

    def test_author_archive_wrong_digest_rejected(self):
        def fetch(url,path,maximum,minimum,timeout):
            if url==acquire.AUTHOR_KAGGLE:
                with zipfile.ZipFile(path,"w") as z:z.writestr("RecGym.csv",self.csv_bytes())
            else:path.write_bytes(b"invalid")
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);m=root/"manifest.json"
            with self.assertRaisesRegex(ValueError,"no structurally valid"):
                acquire.acquire(root/"data",m,fetch,1)
            q=json.loads(m.read_text())
            attempt=next(i for i in q["attempts"] if i.get("route")=="author-kaggle-zip")
            self.assertIn("author archive byte identity changed",attempt["error"])
            self.assertIsNone(q["selected"])

    def test_all_corrupt_sources_fail_with_manifest(self):
        def fetch(url,path,maximum,minimum,timeout):
            path.write_bytes(b"invalid")
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);m=root/"manifest.json"
            with self.assertRaisesRegex(ValueError,"no structurally valid"):acquire.acquire(root/"data",m,fetch,1)
            q=json.loads(m.read_text())
            self.assertIsNone(q["selected"])
            self.assertEqual(len(q["attempts"]),5)
            self.assertTrue(all(i["status"]!="validated" for i in q["attempts"]))


if __name__=="__main__":unittest.main()
