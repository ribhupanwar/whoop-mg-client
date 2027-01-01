"""Fail-closed RecGym acquisition from the UCI and author-linked public sources.

A successful HTTP transfer is not a valid dataset. UCI's previously observed
ZIP (SHA256 9713a9cac8c48afd45ccf756366196f9459ba00e8f251721ff09a9d403bf41de)
failed ZIP local-header validation. No header bypass, synthetic replacement,
credential use, or cross-dataset substitution is permitted. Record exact bytes
and run the complete parser before training. Bian & Lukowicz, CC BY 4.0.
"""
import argparse
import csv
import json
from pathlib import Path
import subprocess
from urllib.parse import unquote,urlsplit
import zipfile
import zlib

from tools import research_activity_recgym as benchmark

UCI_METADATA="https://archive.ics.uci.edu/api/dataset?id=1128"
UCI_PREFIX="https://archive.ics.uci.edu/static/public/1128/"
UCI_ZIP=UCI_PREFIX+"recgym%3A%2Bgym%2Bworkouts%2Brecognition%2Bdataset%2Bwith%2Bimu%2Band%2Bcapacitive%2Bsensor-7.zip"
AUTHOR_KAGGLE="https://www.kaggle.com/api/v1/datasets/download/zhaxidelebsz/10-gym-exercises-with-615-abstracted-features"
UCI_HOSTS={"archive.ics.uci.edu","www.archive.ics.uci.edu","uci-ics-mlr-prod.aws.uci.edu"}
# Actual author-linked archive observed in CI run 49713597610.
AUTHOR_IDENTITY=(116_851_172,"0abc140fd2e60ef0edb25a97656eb78a6fbe12c83318fa367646b1b0811e6f92")
MAX_ARCHIVE=200_000_000
MIN_DATA=50_000_000


def metadata_url(payload):
    if not isinstance(payload,dict) or payload.get("status")!=200:
        raise ValueError("invalid UCI metadata status")
    d=payload.get("data")
    if not isinstance(d,dict) or str(d.get("uci_id"))!="1128" or "recgym" not in str(d.get("name","")).casefold():
        raise ValueError("UCI metadata dataset identity mismatch")
    doi=d.get("dataset_doi")
    if doi and str(doi).casefold()!="10.24432/c5pw4k":
        raise ValueError("UCI metadata DOI mismatch")
    u=d.get("data_url")
    if not isinstance(u,str) or not u:raise ValueError("UCI has no standardized CSV URL")
    p=urlsplit(u)
    path=unquote(p.path)
    if (p.scheme!="https" or p.hostname not in UCI_HOSTS or p.username or p.password
        or p.port not in (None,443) or p.query or p.fragment
        or not path.startswith("/static/public/1128/") or not path.casefold().endswith(".csv")
        or ".." in path or "\\" in path):
        raise ValueError("UCI CSV URL outside pinned dataset scope")
    return u


def download(url,path,maximum,minimum,timeout):
    part=path.with_suffix(path.suffix+".part")
    part.unlink(missing_ok=True)
    try:
        r=subprocess.run(["curl","--fail","--location","--silent","--show-error",
                         "--proto","=https","--proto-redir","=https","--connect-timeout","20",
                         "--retry","1","--retry-delay","1","--max-time",str(timeout),
                         "--max-filesize",str(maximum),url,"-o",str(part)],
                         capture_output=True,text=True,timeout=timeout*2+45,check=False)
        if r.returncode:
            raise OSError(f"curl exit {r.returncode}: {r.stderr.strip()[-250:]}")
        if not minimum<=part.stat().st_size<=maximum:
            raise ValueError("download size outside expected range")
        part.replace(path)
    finally:
        part.unlink(missing_ok=True)


def write_manifest(path,manifest):
    temp=path.with_suffix(".tmp")
    temp.write_text(json.dumps(manifest,indent=2,allow_nan=False)+"\n",encoding="utf-8")
    temp.replace(path)


def acquire(directory,manifest_path,fetch=download,minimum=MIN_DATA,author_identity=AUTHOR_IDENTITY):
    directory.mkdir(parents=True,exist_ok=True)
    attempts=[]
    manifest={"dataset":"RecGym","doi":"10.24432/C5PW4K","license":"CC BY 4.0",
              "attempts":attempts,"selected":None}
    routes=[]
    meta=directory/"uci-metadata.json"
    try:
        fetch(UCI_METADATA,meta,1_000_000,1,45)
        uri=metadata_url(json.loads(meta.read_text(encoding="utf-8")))
        routes.append(("uci-metadata-csv",uri,"csv"))
        attempts.append({"route":"uci-metadata","status":"validated"})
    except (OSError,ValueError,subprocess.TimeoutExpired) as e:
        attempts.append({"route":"uci-metadata","status":"unavailable","error":str(e)[:300]})
    # Use the published file name and the official standard CSV path as
    # candidates; a path is considered verified only after the census/parser.
    routes.extend([("uci-original-csv",UCI_PREFIX+"RecGym.csv","csv"),
                   ("uci-standard-csv",UCI_PREFIX+"data.csv","csv"),
                   ("author-kaggle-zip",AUTHOR_KAGGLE,"zip"),
                   ("uci-original-zip",UCI_ZIP,"zip")])
    seen=set()
    for route,uri,kind in routes:
        if uri in seen:continue
        seen.add(uri)
        destination=directory/(route+"."+kind)
        item={"route":route,"url":uri,"format":kind}
        attempts.append(item)
        try:
            fetch(uri,destination,benchmark.MAX_CSV if kind=="csv" else MAX_ARCHIVE,minimum,240)
            item["downloadBytes"]=destination.stat().st_size
            item["downloadSha256"]=benchmark.sha_file(destination)
            if route=="author-kaggle-zip":
                if (item["downloadBytes"],item["downloadSha256"])!=author_identity:
                    raise ValueError("author archive byte identity changed")
                item["pinnedIdentityMatched"]=True
            if kind=="csv":
                streams,audit=benchmark.read_csv(destination)
            else:
                # Python zipfile must open the actual member and verify CRC
                # at EOF before any rows are admitted for training.
                streams,audit=benchmark.read_archive(destination)
            if audit["sourceSha256"]!=item["downloadSha256"]:
                raise ValueError("data bytes changed during validation")
        except (OSError,ValueError,zipfile.BadZipFile,NotImplementedError,RuntimeError,EOFError,csv.Error,zlib.error,subprocess.TimeoutExpired) as e:
            item.update(status="rejected",error=f"{type(e).__name__}: {e}"[:350])
            destination.unlink(missing_ok=True)
            write_manifest(manifest_path,manifest)
            continue
        item["status"]="validated"
        audit.update(sourceRoute=route,sourceURL=uri)
        manifest.update(selected=route,source=audit)
        write_manifest(manifest_path,manifest)
        return streams,audit
    write_manifest(manifest_path,manifest)
    raise ValueError("no structurally valid RecGym source; see acquisition manifest")


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory",type=Path)
    p.add_argument("report_directory",type=Path)
    a=p.parse_args()
    a.report_directory.mkdir(parents=True,exist_ok=True)
    manifest=a.report_directory/"recgym-acquisition.json"
    try:
        streams,source=acquire(a.directory,manifest)
    finally:
        if manifest.exists():print(manifest.read_text(encoding="utf-8"),flush=True)
    # Do not fall back on a training failure or select the source by accuracy.
    report=benchmark.evaluate_streams(streams,source)
    write_manifest(a.report_directory/"recgym.json",report)
    print(json.dumps(report,indent=2,allow_nan=False))


if __name__=="__main__":main()
