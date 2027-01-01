"""Versioned multipart classic-ZIP backup archive (``strap-multipart-backup-v1``).

Removes both the 4 GiB classic ZIP physical-size ceiling and the 65,534-entry
limit by splitting arbitrarily large chunk/file inventories (e.g., 29–50+ GiB)
into standard classic-ZIP parts (default max ``2 GiB`` / ``32,000`` entries per
part), sealed by an atomic ``multipart-manifest.json``.

Every part uses plain classic ZIP (no ZIP64 required), making archives directly
compatible with Google Drive, Dropbox, iCloud Drive, macOS Archive Utility,
Windows Explorer, and iOS ZIPFoundation. Shared schema with
``ios/Strap/Analysis/MultipartBackupArchive.swift``.
"""

from __future__ import annotations

import hashlib
import json
import os
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any

FORMAT_VERSION = "strap-multipart-backup-v1"
MANIFEST_NAME = "multipart-manifest.json"
DEFAULT_MAX_PART_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB (safely under 4 GiB classic ZIP cap)
DEFAULT_MAX_PART_ENTRIES = 32_000  # safely under 65,534 classic ZIP entry cap


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(256 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def _is_safe_relpath(relpath: str) -> bool:
    if not relpath or relpath.startswith("/") or "\\" in relpath or "\x00" in relpath:
        return False
    parts = PurePosixPath(relpath).parts
    return bool(parts) and all(p not in ("", ".", "..") for p in parts)


def _atomic_write_json(path: Path, obj: dict[str, Any]) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    data = json.dumps(obj, indent=2, sort_keys=True).encode("utf-8")
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def plan_parts(
    entries: list[tuple[str, int]],
    *,
    max_part_bytes: int = DEFAULT_MAX_PART_BYTES,
    max_part_entries: int = DEFAULT_MAX_PART_ENTRIES,
) -> list[list[tuple[str, int]]]:
    """Deterministically partition ``(relpath, byte_size)`` entries into classic-ZIP parts."""
    if max_part_bytes <= 0 or max_part_entries <= 0:
        raise ValueError("part limits must be positive")
    parts: list[list[tuple[str, int]]] = []
    cur: list[tuple[str, int]] = []
    cur_bytes = 0
    seen: set[str] = set()
    for relpath, size in sorted(entries, key=lambda item: item[0]):
        if not _is_safe_relpath(relpath):
            raise ValueError(f"unsafe relative path: {relpath!r}")
        if relpath in seen:
            raise ValueError(f"duplicate entry path: {relpath!r}")
        if size < 0 or size > max_part_bytes:
            raise ValueError(f"entry {relpath!r} ({size} B) exceeds max_part_bytes ({max_part_bytes} B)")
        seen.add(relpath)
        if cur and (len(cur) >= max_part_entries or cur_bytes + size > max_part_bytes):
            parts.append(cur)
            cur = []
            cur_bytes = 0
        cur.append((relpath, size))
        cur_bytes += size
    if cur:
        parts.append(cur)
    return parts


def create_multipart_archive(
    source_dir: str | Path,
    out_dir: str | Path,
    *,
    snapshot_id: str,
    max_part_bytes: int = DEFAULT_MAX_PART_BYTES,
    max_part_entries: int = DEFAULT_MAX_PART_ENTRIES,
) -> dict[str, Any]:
    """Package all regular files in ``source_dir`` into verified classic-ZIP parts."""
    src = Path(source_dir).resolve()
    dst = Path(out_dir).resolve()
    dst.mkdir(parents=True, exist_ok=True)

    discovered: list[tuple[str, int]] = []
    for root, _, files in os.walk(src):
        for fn in files:
            fp = Path(root) / fn
            if fp.is_symlink() or not fp.is_file():
                continue
            rel = fp.relative_to(src).as_posix()
            discovered.append((rel, fp.stat().st_size))

    planned = plan_parts(discovered, max_part_bytes=max_part_bytes, max_part_entries=max_part_entries)
    parts_meta: list[dict[str, Any]] = []
    total_entries = 0
    total_bytes = 0

    for idx, part_entries in enumerate(planned, start=1):
        part_name = f"part_{idx:04d}.zip"
        part_path = dst / part_name
        tmp_path = part_path.with_suffix(".zip.tmp")
        entry_digests: dict[str, dict[str, Any]] = {}
        part_logical_bytes = 0
        try:
            with zipfile.ZipFile(tmp_path, mode="w", compression=zipfile.ZIP_STORED, allowZip64=False) as zf:
                for rel, size in part_entries:
                    fp = src / rel
                    digest = _sha256_file(fp)
                    zf.write(fp, arcname=rel)
                    entry_digests[rel] = {"bytes": size, "sha256": digest}
                    part_logical_bytes += size
            os.replace(tmp_path, part_path)
        except Exception:
            if tmp_path.exists():
                tmp_path.unlink()
            raise

        part_bytes = part_path.stat().st_size
        part_sha = _sha256_file(part_path)
        parts_meta.append(
            {
                "part_index": idx,
                "filename": part_name,
                "entry_count": len(part_entries),
                "logical_bytes": part_logical_bytes,
                "part_bytes": part_bytes,
                "part_sha256": part_sha,
                "entries": entry_digests,
            }
        )
        total_entries += len(part_entries)
        total_bytes += part_logical_bytes

    manifest: dict[str, Any] = {
        "format_version": FORMAT_VERSION,
        "snapshot_id": snapshot_id,
        "part_count": len(parts_meta),
        "total_entries": total_entries,
        "total_logical_bytes": total_bytes,
        "max_part_bytes": max_part_bytes,
        "max_part_entries": max_part_entries,
        "parts": parts_meta,
    }
    _atomic_write_json(dst / MANIFEST_NAME, manifest)
    return manifest


def verify_multipart_archive(archive_dir: str | Path) -> dict[str, Any]:
    """Verify manifest completeness, part SHA-256s, and every entry's byte count & SHA-256."""
    root = Path(archive_dir).resolve()
    mpath = root / MANIFEST_NAME
    if not mpath.exists():
        return {"ok": False, "error": "manifest_missing"}
    manifest = json.loads(mpath.read_text(encoding="utf-8"))
    if manifest.get("format_version") != FORMAT_VERSION:
        return {"ok": False, "error": f"unsupported_format:{manifest.get('format_version')}"}
    parts = manifest.get("parts")
    if not isinstance(parts, list) or len(parts) != manifest.get("part_count"):
        return {"ok": False, "error": "part_count_mismatch"}

    verified_entries = 0
    seen_entries: set[str] = set()
    seen_filenames: set[str] = set()
    for expected_index, pm in enumerate(parts, start=1):
        if pm.get("part_index") != expected_index:
            return {"ok": False, "error": f"part_order_mismatch:expected_{expected_index}_got_{pm.get('part_index')}"}
        pname = pm["filename"]
        if not _is_safe_relpath(pname):
            return {"ok": False, "error": f"unsafe_part_name:{pname}"}
        if pname in seen_filenames:
            return {"ok": False, "error": f"duplicate_part_filename:{pname}"}
        seen_filenames.add(pname)
        ppath = root / pname
        if not ppath.exists():
            return {"ok": False, "error": f"missing_part:{pname}"}
        if ppath.stat().st_size != pm["part_bytes"]:
            return {"ok": False, "error": f"part_size_mismatch:{pname}"}
        if _sha256_file(ppath) != pm["part_sha256"]:
            return {"ok": False, "error": f"part_sha256_mismatch:{pname}"}
        expected_entries = pm["entries"]
        if pm.get("entry_count") != len(expected_entries):
            return {"ok": False, "error": f"part_entry_count_mismatch:{pname}"}
        with zipfile.ZipFile(ppath, mode="r") as zf:
            names = zf.namelist()
            if set(names) != set(expected_entries.keys()) or len(names) != len(expected_entries):
                return {"ok": False, "error": f"entry_inventory_mismatch:{pname}"}
            for name in names:
                if not _is_safe_relpath(name) or name in seen_entries:
                    return {"ok": False, "error": f"unsafe_or_duplicate_entry:{name}"}
                seen_entries.add(name)
                meta = expected_entries[name]
                h = hashlib.sha256()
                nbytes = 0
                with zf.open(name, "r") as stream:
                    for block in iter(lambda: stream.read(256 * 1024), b""):
                        h.update(block)
                        nbytes += len(block)
                if nbytes != meta["bytes"] or h.hexdigest() != meta["sha256"]:
                    return {"ok": False, "error": f"entry_digest_mismatch:{name}"}
                verified_entries += 1

    if verified_entries != manifest.get("total_entries"):
        return {"ok": False, "error": "total_entry_count_mismatch"}
    return {
        "ok": True,
        "snapshot_id": manifest.get("snapshot_id"),
        "parts_verified": len(parts),
        "entries_verified": verified_entries,
    }


def restore_multipart_archive(
    archive_dir: str | Path,
    dest_dir: str | Path,
    *,
    overwrite: bool = False,
) -> dict[str, Any]:
    """Verify and atomically restore all parts into ``dest_dir``."""
    dst = Path(dest_dir).resolve()
    if dst.exists() and not overwrite:
        raise FileExistsError(f"destination already exists: {dst}")

    check = verify_multipart_archive(archive_dir)
    if not check.get("ok"):
        raise ValueError(f"multipart archive verification failed: {check.get('error')}")

    root = Path(archive_dir).resolve()
    manifest = json.loads((root / MANIFEST_NAME).read_text(encoding="utf-8"))
    staging = dst.with_name(dst.name + ".restore.tmp")
    if staging.exists():
        import shutil
        shutil.rmtree(staging)
    staging.mkdir(parents=True, exist_ok=True)
    restored = 0
    try:
        for pm in manifest["parts"]:
            with zipfile.ZipFile(root / pm["filename"], mode="r") as zf:
                for name, meta in pm["entries"].items():
                    if not _is_safe_relpath(name):
                        raise ValueError(f"unsafe entry path: {name!r}")
                    target = staging / name
                    target.parent.mkdir(parents=True, exist_ok=True)
                    h = hashlib.sha256()
                    nbytes = 0
                    with zf.open(name, "r") as fin, open(target, "wb") as fout:
                        for block in iter(lambda: fin.read(256 * 1024), b""):
                            fout.write(block)
                            h.update(block)
                            nbytes += len(block)
                    if nbytes != meta["bytes"] or h.hexdigest() != meta["sha256"]:
                        raise ValueError(f"restore digest mismatch: {name}")
                    restored += 1
        if dst.exists():
            import shutil
            shutil.rmtree(dst)
        os.replace(staging, dst)
    except Exception:
        import shutil
        if staging.exists():
            shutil.rmtree(staging)
        raise
    return {"ok": True, "dest_dir": str(dst), "restored_entries": restored, "parts": manifest["part_count"]}
