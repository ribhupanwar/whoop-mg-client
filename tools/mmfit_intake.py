"""Reproducible MM-Fit research intake. No video, other wrists or final sessions.

Data and citation: https://mmfit.github.io/ (Strömbäck et al., IMWUT 2020).
Member hashes are local pins from the first verified CRC reads, not author hashes.
"""
import argparse
import hashlib
import tempfile
import time
import urllib.request
import zipfile
from pathlib import Path

# KDMStromback/mm-fit, EDA.ipynb at e4b6b7e1fff68e3d93130ed087d23593c9016c94.
PEOPLE = (2, 0, 1, 0, 1, 2, 0, 1, 0, 1, 0, 1, 3, 4, 0, 1, 5, 6, 7, 8, 9)
TRAIN, CAL, FINAL = {0, 1, 5, 6}, {7, 8}, {2, 3, 4, 9}
MISSING_HR = {3, 10, 11, 14, 18, 19}
URL = "https://s3.eu-west-2.amazonaws.com/vradu.uk/mm-fit.zip"
SIZE, DIRECTORY_SIZE = 1742309258, 33606
DIRECTORY_SHA = "35783410d0590850ec5e1caa20a57808b7af8d77839861d4cee9fa43a09d9383"
ETAG = '"c72b4cb675f8947c448aa57622f86af3-102"'
MANIFEST = Path(__file__).with_name("mmfit_right_wrist.sha256")


def development():
    if TRAIN & CAL or (TRAIN | CAL) & FINAL or TRAIN | CAL | FINAL != set(PEOPLE):
        raise ValueError("participant split")
    return {f"w{i:02}": p for i, p in enumerate(PEOPLE) if p in TRAIN | CAL}


def manifest():
    expected = set()
    for w in development():
        suffixes = ["labels.csv", "sw_r_acc.npy", "sw_r_gyr.npy"]
        if int(w[1:]) not in MISSING_HR:
            suffixes.append("sw_r_hr.npy")
        expected.update(f"{w}/{w}_{suffix}" for suffix in suffixes)
    entries = [line.split() for line in MANIFEST.read_text().splitlines()]
    pins = {name: digest for digest, name in entries}
    if set(pins) != expected or len(entries) != len(expected):
        raise ValueError("unexpected, duplicate or missing source file")
    return pins


def verified(data, digest):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("source SHA-256 mismatch")
    return data


def read_range(start, end):
    request = urllib.request.Request(URL, headers={
        "Range": f"bytes={start}-{end-1}", "If-Match": ETAG,
    })
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=90) as response:
                if (response.status != 206 or response.headers["ETag"] != ETAG
                        or response.headers["Content-Range"] != f"bytes {start}-{end-1}/{SIZE}"):
                    raise ValueError("MM-Fit archive or range changed")
                block = response.read(end - start + 1)
                if len(block) != end - start:
                    raise OSError("short or overlong range")
                return block
        except OSError:
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)


def acquire(root, fetch=read_range):
    """Read ZIP directory metadata and allowlisted compressed member ranges only."""
    pins = manifest()
    offset = SIZE - DIRECTORY_SIZE
    directory = verified(fetch(offset, SIZE), DIRECTORY_SHA)
    # The sparse file preserves the original offsets for ZIP's CRC and header checks.
    with tempfile.TemporaryFile() as cache:
        cache.seek(offset)
        cache.write(directory)
        cache.flush()
        with zipfile.ZipFile(cache) as archive:
            files = sorted(archive.infolist(), key=lambda f: f.header_offset)
            ends = dict(zip((f.filename for f in files),
                            [f.header_offset for f in files[1:]] + [offset]))
            for name, digest in pins.items():
                path = root / name
                if path.exists():
                    verified(path.read_bytes(), digest)
                    continue
                member = archive.getinfo("mm-fit/" + name)
                start, end = member.header_offset, ends[member.filename]
                if not (0 < end - start < 20_000_000 and 0 < member.file_size < 20_000_000):
                    raise ValueError("member size")
                cache.seek(start)
                cache.write(fetch(start, end))
                cache.flush()
                data = verified(archive.read(member), digest)
                path.parent.mkdir(parents=True, exist_ok=True)
                with path.open("xb") as output:
                    output.write(data)
    return len(pins)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="scratch directory outside the repository")
    print("Verified MM-Fit files:", acquire(parser.parse_args().root))
