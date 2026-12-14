"""Private owner-local ZIP-to-V45 reference coverage runner (research only)."""
import argparse
import errno
import json
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import zipfile

CSV_LIMIT = 2 * 1024**2
DB_LIMIT = 16 * 1024**3
RESERVE = 64 * 1024**2
SCRIPT = Path(__file__).with_name("wad_reference_coverage_v45.cjs")


class CoverageFailure(ValueError):
    """Only locally defined, safe diagnostic messages."""


def require(ok, message):
    if not ok:
        raise CoverageFailure(message)


def member(archive, name, limit):
    matches = [x for x in archive.infolist() if x.filename == name]
    require(len(matches) == 1, "required archive member missing or duplicated")
    info = matches[0]
    mode = stat.S_IFMT(info.external_attr >> 16)
    require(not info.is_dir() and mode in (0, stat.S_IFREG), "invalid member type")
    require(not info.flag_bits & 1 and 0 < info.file_size <= limit, "invalid member size or encryption")
    return info


def copy_member(archive, info, destination):
    # Fixed destination names only; never use extract() or archive-supplied paths.
    count = 0
    with archive.open(info, "r") as src, destination.open("xb") as dst:
        while True:
            data = src.read(1024**2)
            if not data:
                break
            count += len(data)
            require(count <= info.file_size, "member exceeded declared size")
            dst.write(data)
    require(count == info.file_size, "member size mismatch")


def prepare(whoop, diagnostic, directory):
    with zipfile.ZipFile(whoop) as wz, zipfile.ZipFile(diagnostic) as dz:
        c = member(wz, "workouts.csv", CSV_LIMIT)
        d = member(dz, "history.sqlite", DB_LIMIT)
        # A DB-only copy cannot establish committed state if sidecars are present.
        require(not any(x.filename in ("history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal")
                        for x in dz.infolist()), "archive contains SQLite sidecars; provide consistent snapshot")
        require(shutil.disk_usage(directory).free >= c.file_size + d.file_size + RESERVE,
                "insufficient temporary disk space")
        csv, db = directory / "workouts.csv", directory / "history.sqlite"
        copy_member(wz, c, csv)
        copy_member(dz, d, db)
        with db.open("rb") as f:
            require(f.read(16) == b"SQLite format 3\x00", "invalid SQLite header")
        return csv, db


NODE_ERRORS = {
    "required archive schema missing; no conflict-safe qualification": "missing required history/revision/conflict table",
    "configured workout columns missing or ambiguous": "workout CSV column mismatch",
    "overlapping or duplicate vendor intervals": "overlapping or duplicate workout intervals",
    "invalid stored motion key": "invalid stored motion key",
    "source count/schema bound": "invalid motion source schema or count",
    "archive row cap exceeded": "archive row cap exceeded",
    "too many records per second": "motion rows per second exceed limit",
    "unexpected HR row order/range": "unexpected HR row order or range",
    "unexpected motion row order": "unexpected motion row order",
    "invalid temporal aggregate": "invalid temporal aggregate",
    "inconsistent temporal aggregate": "inconsistent temporal aggregate",
    "interval rows exceed span rows": "interval rows exceed span rows",
    "database disk image is malformed": "SQLite database is malformed",
    "file is not a database": "invalid SQLite database",
    "disk I/O error": "SQLite disk I/O failure",
    "database is locked": "SQLite database locked",
    "attempt to write a readonly database": "SQLite rejected a write",
    "no such module: node:sqlite": "Node SQLite module unavailable",
}


def evaluator_error(stderr, stage):
    # Never include raw stderr, database row text, paths, or arbitrary exceptions.
    prefix = "Coverage audit failed; no metrics published: "
    reasons = {NODE_ERRORS[line[len(prefix):]] for line in stderr.splitlines()
               if line.startswith(prefix) and line[len(prefix):] in NODE_ERRORS}
    reason = next(iter(reasons)) if len(reasons) == 1 else "unclassified evaluator failure"
    return CoverageFailure(f"{stage}: {reason}")


def invoke(args, expected):
    # The checked-in evaluator emits only aggregate JSON. Never forward stderr,
    # private paths, row text or a partial failed report to shared diagnostics.
    stage = "self-test" if args[-1] == "--self-test" else "archive evaluation"
    try:
        result = subprocess.run(args, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=900)
    except subprocess.TimeoutExpired:
        raise CoverageFailure(f"{stage}: evaluator timeout") from None
    if result.returncode != 0:
        raise evaluator_error(result.stderr, stage)
    try:
        obj = json.loads(result.stdout)
    except (ValueError, UnicodeError):
        raise CoverageFailure(f"{stage}: invalid evaluator JSON") from None
    require(isinstance(obj, dict) and expected(obj), f"{stage}: unexpected evaluator output")
    return obj


def run(whoop, diagnostic, temp_dir=None, columns=None):
    test = invoke(["node", str(SCRIPT), "--self-test"],
                  lambda x: x.get("sqlite_fixture") == "passed" and x.get("fixture_groups_passed", 0) >= 14)
    with tempfile.TemporaryDirectory(prefix="strap_wad_private_", dir=temp_dir) as temp:
        csv, db = prepare(whoop, diagnostic, Path(temp))
        args = ["node", str(SCRIPT), str(csv), str(db)] + list(columns or ())
        result = invoke(args, lambda x: x.get("format") == "STRAP_WAD_REFERENCE_COVERAGE_V45")
    return {"format": "STRAP_WAD_ARCHIVE_COVERAGE_V47", "local_evaluator_self_test": test,
            "coverage": result, "scope": "Temporary private copies only; source archives unchanged. No classifier replay or device attribution."}


def failure_reason(exc):
    if isinstance(exc, CoverageFailure):
        return str(exc)
    if isinstance(exc, zipfile.BadZipFile):
        return "ZIP archive integrity or CRC check failed"
    if isinstance(exc, FileNotFoundError):
        return "required local file or runtime missing"
    if isinstance(exc, PermissionError):
        return "local file permission denied"
    if isinstance(exc, OSError):
        if exc.errno == errno.ENOSPC or getattr(exc, "winerror", None) == 112:
            return "insufficient temporary disk space"
        return "local file I/O failure"
    return "unclassified local failure"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("whoop_zip", type=Path)
    p.add_argument("diagnostic_zip", type=Path)
    p.add_argument("--temp-dir", type=Path)
    p.add_argument("--columns", nargs=3, metavar=("START", "END", "ZONE"))
    a = p.parse_args()
    try:
        result = run(a.whoop_zip, a.diagnostic_zip, a.temp_dir, a.columns)
    except (OSError, ValueError, zipfile.BadZipFile, RuntimeError, subprocess.SubprocessError) as exc:
        p.exit(1, f"Coverage audit failed: {failure_reason(exc)}. No aggregate report emitted.\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
