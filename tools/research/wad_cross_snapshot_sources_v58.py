"""Read-only cross-snapshot capture association census; never assign ownership."""
import argparse
from collections import Counter
from contextlib import ExitStack, closing
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sqlite3
import tempfile
import zipfile

CONFIDENCE = {'explicit_runtime', 'verified_registry', 'owner_confirmed_same_band'}
FORMATS = {'.jsonl', '.strapcap'}
LIMIT = 512 * 1024**2


def require(ok, message):
    if not ok:
        raise ValueError(message)


def valid_source(value):
    return isinstance(value, str) and 0 < len(value.encode('utf-8')) <= 128 and '\0' not in value


def inventory(db):
    db.execute('PRAGMA query_only=ON')
    present = db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='capture_inventory'").fetchone()
    if not present:
        return None
    out = {}
    for name, source, confidence, size in db.execute('SELECT filename,source,source_confidence,file_size FROM capture_inventory'):
        require(len(out) < 100000 and name not in out, 'inventory bound or duplicate')
        out[name] = (source, confidence, size)
    return out


def members(archive):
    out = {}
    for item in archive.infolist():
        name = PurePosixPath(item.filename)
        if item.filename.startswith('captures/') and name.suffix.lower() in FORMATS and not item.is_dir():
            out.setdefault(name.name, []).append(item)
    require(sum(map(len, out.values())) <= 10000, 'capture member bound')
    return out


def digest(archive, item):
    require(0 < item.file_size <= LIMIT and not item.flag_bits & 1, 'capture size or encryption')
    h = hashlib.sha256()
    size = 0
    with archive.open(item) as f:
        for block in iter(lambda: f.read(1024**2), b''):
            size += len(block)
            require(size <= item.file_size, 'capture size exceeded')
            h.update(block)
    require(size == item.file_size, 'capture size mismatch')
    return h.digest()


def compare(target, references):
    za, ta = target
    require(ta is not None, 'target capture inventory unavailable')
    tm = members(za)
    donors = [(z, rows, members(z)) for z, rows in references if rows is not None]
    counts = Counter()
    for name, entries in tm.items():
        if len(entries) != 1:
            counts['ambiguous_target_basename'] += len(entries)
            continue
        item = entries[0]
        if not item.file_size:
            counts['empty_target_file'] += 1
            continue
        row = ta.get(name)
        source = row[0] if row else None
        if source is not None and source != '' and not valid_source(source):
            counts['invalid_target_source'] += 1
            continue
        candidates = set()
        same_content = set()
        target_hash = None
        for z, rows, dm in donors:
            old = dm.get(name, [])
            donor = rows.get(name)
            if len(old) != 1 or donor is None or old[0].file_size != item.file_size:
                continue
            ds, confidence, size = donor
            if not valid_source(ds):
                continue
            if target_hash is None:
                target_hash = digest(za, item)
            if digest(z, old[0]) != target_hash:
                continue
            same_content.add(ds)
            if confidence in CONFIDENCE and type(size) is int and size == old[0].file_size:
                candidates.add(ds)
        if len(same_content) > 1 or (source and same_content - {source}):
            result = 'contradictory_recorded_sources'
        elif source:
            result = 'existing_source_corroborated' if source in candidates else 'existing_source_not_corroborated'
        elif len(candidates) == 1:
            result = 'unattributed_exact_content_candidate'
        elif same_content:
            result = 'same_content_unqualified_donor'
        else:
            result = 'no_qualified_cross_snapshot_evidence'
        counts[result] += 1
    return {'target_member_count': sum(map(len, tm.values())), 'reference_inventories_available': len(donors),
            'reference_inventories_unavailable': len(references)-len(donors), 'file_dispositions': dict(counts),
            'scope': 'Exact SHA256 and equal size of uniquely named capture members; recorded labels only. No source assignment, authenticated physical ownership, replay, or recovered-record count.'}


def load_inventory(archive):
    from tools.research.wad_reference_archive_v47 import member, copy_member, DB_LIMIT, RESERVE
    with tempfile.TemporaryDirectory(prefix='strap_cross_snapshot_') as temp:
        info = member(archive, 'history.sqlite', DB_LIMIT)
        require(not any(x.filename in ('history.sqlite-wal','history.sqlite-shm','history.sqlite-journal') for x in archive.infolist()), 'SQLite sidecar present')
        require(shutil.disk_usage(temp).free >= info.file_size + RESERVE, 'temporary space insufficient')
        target = Path(temp) / 'history.sqlite'
        copy_member(archive, info, target)
        with closing(sqlite3.connect(target.resolve().as_uri()+'?mode=ro', uri=True)) as db:
            return inventory(db)


def self_test():
    import io
    def fixture(entries, rows):
        data = io.BytesIO()
        with zipfile.ZipFile(data, 'w') as z:
            for name, body in entries:
                z.writestr('captures/'+name, body)
        return zipfile.ZipFile(data), rows
    row = ('source-a','explicit_runtime',3)
    with ExitStack() as stack:
        a = fixture([(x+'.jsonl',b'abc') for x in 'abcdef'], {'e.jsonl':row,'f.jsonl':row})
        b = fixture([('a.jsonl',b'abc'),('b.jsonl',b'abd'),('c.jsonl',b'abc'),('d.jsonl',b'abc'),('e.jsonl',b'abc'),('f.jsonl',b'abc')], {x+'.jsonl':row for x in 'abcef'}|{'d.jsonl':('source-a','verified_registry',2),'f.jsonl':('source-b','explicit_runtime',3)})
        c = fixture([('c.jsonl',b'abc')], {'c.jsonl':('source-b','verified_registry',3)})
        for z,_ in (a,b,c): stack.callback(z.close)
        result = compare(a,[b,c])['file_dispositions']
        assert result == {'unattributed_exact_content_candidate':1,'no_qualified_cross_snapshot_evidence':1,'contradictory_recorded_sources':2,'same_content_unqualified_donor':1,'existing_source_corroborated':1},result
        assert compare(a,[(b[0],None)])['reference_inventories_unavailable']==1
    with closing(sqlite3.connect(':memory:')) as db:
        assert inventory(db) is None
    with closing(sqlite3.connect(':memory:')) as db:
        db.executescript("CREATE TABLE capture_inventory(filename TEXT,source TEXT,source_confidence TEXT,file_size INTEGER); INSERT INTO capture_inventory VALUES('a.jsonl','source-a','explicit_runtime',3);")
        assert inventory(db)=={'a.jsonl':row}
        try: db.execute('DELETE FROM capture_inventory')
        except sqlite3.OperationalError: pass
        else: raise AssertionError('read-only protection failed')
    return {'fixture_groups_passed':4,'disposition_cases_verified':6}


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('archives',nargs='*',type=Path)
    p.add_argument('--self-test',action='store_true')
    a=p.parse_args()
    if a.self_test:
        print(json.dumps(self_test())); return
    if not 2 <= len(a.archives) <= 4: p.error('target archive followed by one to three reference archives required')
    try:
        paths=[x.resolve(strict=True) for x in a.archives]
        require(len(set(paths))==len(paths),'duplicate input archive')
        with ExitStack() as stack:
            inputs=[]
            for path in paths:
                archive=stack.enter_context(zipfile.ZipFile(path))
                inputs.append((archive,load_inventory(archive)))
            report={'format':'STRAP_CROSS_SNAPSHOT_SOURCES_V58',**compare(inputs[0],inputs[1:])}
        print(json.dumps(report,indent=2,sort_keys=True))
    except (OSError,ValueError,RuntimeError,sqlite3.Error,zipfile.BadZipFile):
        p.exit(1,'Cross-snapshot census failed; no aggregate emitted. Check local archive/schema.\n')


if __name__=='__main__':
    main()
