"""Bounded, offline activity-pipeline index of the pinned WHOOP 5.83.0 IPA.

Only metadata and address candidates are reported. No extraction of model
weights, decryption, execution of app code, network traffic or device writes.
String/metadata/instruction matches are not proof of a classifier call chain.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import zipfile

BINARY = "Payload/Whoop.app/Whoop"
SIZE = 218610240
SHA256 = "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e"
UUID = "7d27f95d22943589ad243d802639e394"
MODEL_ROOT = "Payload/Whoop.app/MotionTracking_V2DetectionCoreML.bundle/"
TERMS = (
    "autoActivityRecs", "autoActivity", "saveWADActivity", "startGhostActivity",
    "activityRecommendation", "activityDetection", "activityClassification",
    "workoutDetection", "workoutClassification", "workoutClassifier",
    "workoutRecommendation", "activityClassifier", "repDetector",
    "motionTracking", "strengthTrainer", "predictionFromFeatures",
    "predictedActivity", "class_names", "centroid",
)
LIMIT = 128
STRING_SECTIONS = {"__cstring", "__objc_methname", "__objc_classname", "__swift5_reflstr"}
IDENTIFIER = re.compile(r"[A-Za-z_$][A-Za-z0-9_.$]{0,191}\Z")


def u32(data, pos):
    return struct.unpack_from("<I", data, pos)[0]


def i32(data, pos):
    return struct.unpack_from("<i", data, pos)[0]


class Image:
    def __init__(self, data):
        self.data = data
        if len(data) < 32 or u32(data, 0) != 0xFEEDFACF or u32(data, 4) != 0x0100000C:
            raise ValueError("Expected little-endian ARM64 Mach-O")
        ncmd, command_bytes = struct.unpack_from("<II", data, 16)
        if ncmd > 4096 or 32 + command_bytes > len(data):
            raise ValueError("Invalid load commands")
        self.sections = []
        self.uuid = None
        self.cryptid = None
        pos = 32
        for _ in range(ncmd):
            if pos + 8 > 32 + command_bytes:
                raise ValueError("Truncated load command")
            cmd, size = struct.unpack_from("<II", data, pos)
            end = pos + size
            if size < 8 or end > 32 + command_bytes:
                raise ValueError("Invalid command size")
            if cmd == 0x1B and size >= 24:
                self.uuid = data[pos+8:pos+24].hex()
            elif cmd == 0x2C and size >= 24:
                self.cryptid = u32(data, pos+16)
            elif cmd == 0x19:
                if size < 72:
                    raise ValueError("Truncated segment")
                nsects = u32(data, pos+64)
                if 72 + nsects*80 > size:
                    raise ValueError("Truncated sections")
                for k in range(nsects):
                    p = pos + 72 + 80*k
                    name = data[p:p+16].split(b"\0", 1)[0].decode("ascii")
                    seg = data[p+16:p+32].split(b"\0", 1)[0].decode("ascii")
                    va, length, off = struct.unpack_from("<QQI", data, p+32)
                    flags = u32(data, p+64)
                    # Ignore zerofill/TLS zerofill; never map their VAs to file bytes.
                    if flags & 0xFF in (1, 0x0C, 0x12) or not length:
                        continue
                    if off + length > len(data):
                        raise ValueError("Section exceeds binary")
                    self.sections.append((seg, name, va, length, off))
            pos = end
        if pos != 32 + command_bytes:
            raise ValueError("Load command count/size mismatch")

    def locate(self, va, length=1):
        for _, _, start, size, offset in self.sections:
            if start <= va and va + length <= start + size:
                return offset + va-start
        return None

    def identifier(self, va):
        p = self.locate(va)
        if p is None:
            return None
        end = self.data.find(b"\0", p, min(len(self.data), p+192))
        if end < 0 or self.locate(va, end-p+1) is None:
            return None
        raw = self.data[p:end]
        try:
            name = raw.decode("ascii")
        except UnicodeDecodeError:
            return None
        return name if IDENTIFIER.fullmatch(name) else None

    def relative(self, va):
        p = self.locate(va, 4)
        if p is None:
            return None
        rel = i32(self.data, p)
        return va + rel if rel else None


def matches(name):
    low = name.lower()
    return [t for t in TERMS if t.lower() in low]


def string_index(image):
    groups = {t: {"total": 0, "candidates": []} for t in TERMS}
    for seg, sec, va, size, off in image.sections:
        if sec not in STRING_SECTIONS:
            continue
        raw = image.data[off:off+size]
        low = raw.lower()
        for term in TERMS:
            needle = term.lower().encode("ascii")
            position = 0
            seen = set()
            while True:
                p = low.find(needle, position)
                if p < 0:
                    break
                position = p + len(needle)
                # Use the actual NUL-terminated string start, not a substring VA.
                start = raw.rfind(b"\0", 0, p) + 1
                end = raw.find(b"\0", p)
                if start in seen or end < 0 or end-start > 512:
                    continue
                if any(ch < 32 or ch > 126 for ch in raw[start:end]):
                    continue
                seen.add(start)
                row = groups[term]
                row["total"] += 1
                if len(row["candidates"]) < LIMIT:
                    # Never emit the complete string (may include a URL/path).
                    row["candidates"].append({"section": seg+"."+sec,
                        "string_va": hex(va+start), "token_va": hex(va+p),
                        "string_length": end-start, "exact": end-start == len(needle)})
    for row in groups.values():
        row["truncated"] = row["total"] > LIMIT
    return groups


OWNER_FIELDS = {
    "autoactivityrecs", "savewadactivity", "startghostactivity",
    "auto_detect_sleep", "auto_detect_workout", "auto_classify_workout",
    "autodetectworkout", "autoclassifyworkout", "predictedactivity",
    "activityclassification", "workoutclassification", "activityrecommendation",
    "activityclassifier", "repdetector", "engineeventrouter",
    "strengthworkouteventhandler", "engineeventhandler",
}



def parent_context_index(image, desc, limit=12):
    """Resolve direct named context parents, not chained-fixup pointers.

    A qualified name is useful for distinguishing generated response models
    from actual local inference types. An unresolved/indirect parent must
    not be guessed from the nearest module name.
    """
    chain, seen = [], {desc}
    current = desc
    for _ in range(limit):
        p = image.locate(current + 4, 4)
        if p is None:
            return {"parents": chain, "status": "unmapped_parent_field"}
        rel = i32(image.data, p)
        if rel == 0:
            return {"parents": chain, "status": "complete" if chain and chain[-1]["kind"] == 0 else "no_module"}
        if rel & 1:
            return {"parents": chain, "status": "indirect_parent_unresolved"}
        parent = current + 4 + rel
        if parent in seen:
            return {"parents": chain, "status": "parent_cycle"}
        q = image.locate(parent, 12)
        if q is None:
            return {"parents": chain, "status": "unmapped_parent"}
        kind = u32(image.data, q) & 31
        # Module, protocol, class, struct and enum share this name slot.
        # Extensions/anonymous contexts have different layouts.
        if kind not in (0, 3, 16, 17, 18):
            return {"parents": chain, "status": "unsupported_parent_kind"}
        name_va = image.relative(parent + 8)
        name = image.identifier(name_va) if name_va is not None else None
        if not name:
            return {"parents": chain, "status": "unresolved_parent_name"}
        chain.append({"name": name, "kind": kind, "descriptor_va": hex(parent)})
        seen.add(parent)
        current = parent
        if kind == 0:
            # A Swift module context must terminate the chain.
            if i32(image.data, q + 4) != 0:
                return {"parents": chain, "status": "nonterminal_module"}
            return {"parents": chain, "status": "complete"}
    return {"parents": chain, "status": "parent_depth_limit"}


def type_index(image):
    rows, owner_rows = [], []
    records = unresolved = matched = owners_matched = field_records_examined = 0
    field_scan_incomplete = 0
    for _, sec, va, size, off in image.sections:
        if sec not in ("__swift5_types", "__swift5_types2"):
            continue
        for p in range(off, off + size-3, 4):
            records += 1
            rel = i32(image.data, p)
            if not rel or rel & 3:
                unresolved += 1
                continue
            desc = va + p-off + rel
            q = image.locate(desc, 20)
            if q is None:
                unresolved += 1
                continue
            kind = u32(image.data, q) & 31
            if kind not in (16, 17, 18):
                continue
            name_va = image.relative(desc+8)
            name = image.identifier(name_va) if name_va is not None else None
            if not name:
                unresolved += 1
                continue
            name_match = bool(matches(name))
            fields = image.relative(desc+16)
            field_names, selected = [], []
            field_total = None
            if fields is not None:
                f = image.locate(fields, 16)
                if f is None:
                    field_scan_incomplete += 1
                else:
                    stride = struct.unpack_from("<H", image.data, f+10)[0]
                    field_total = u32(image.data, f+12)
                    if not 12 <= stride <= 128 or field_total > 4096:
                        field_scan_incomplete += 1
                    elif image.locate(fields, 16 + field_total*stride) is None:
                        field_scan_incomplete += 1
                    else:
                        # All field records, including owners whose names do
                        # not match TERMS. A reflection field is not a method.
                        for n in range(field_total):
                            rec = fields + 16 + n*stride
                            field_records_examined += 1
                            target = image.relative(rec+8)
                            field = image.identifier(target) if target is not None else None
                            if field is None:
                                continue
                            if len(field_names) < 64:
                                field_names.append(field)
                            if field.lower() in OWNER_FIELDS:
                                if len(selected) < LIMIT:
                                    selected.append({"field": field,
                                                     "field_record_va": hex(rec),
                                                     "name_reference_va": hex(rec+8),
                                                     "name_va": hex(target)})
            if not name_match and not selected:
                continue
            accessor = image.relative(desc+12)
            executable = accessor is not None and any(
                sec2 == "__text" and start <= accessor < start + length
                for _, sec2, start, length, _ in image.sections)
            context = parent_context_index(image, desc)
            qualified = (".".join([p["name"] for p in reversed(context["parents"])] + [name])
                         if context["status"] == "complete" else None)
            row = {"type_name": name, "kind": kind, "descriptor_va": hex(desc),
                   "parent_context": context, "qualified_type_name": qualified,
                   "accessor_candidate_va": hex(accessor) if executable else None,
                   "field_descriptor_va": hex(fields) if fields is not None else None,
                   "field_count": field_total, "field_identifiers": field_names}
            if name_match:
                matched += 1
                if len(rows) < LIMIT:
                    rows.append(row)
            if selected:
                owners_matched += 1
                if len(owner_rows) < LIMIT:
                    owner_rows.append({**row, "matched_fields": selected})
    return {"records_examined": records, "unresolved_records": unresolved,
            "matched": matched, "truncated": matched > LIMIT, "candidates": rows,
            "field_records_examined": field_records_examined,
            "field_descriptors_incomplete": field_scan_incomplete,
            "field_owners_matched": owners_matched,
            "field_owners_truncated": owners_matched > LIMIT,
            "field_owner_candidates": owner_rows}


def adr_target(word, pc):
    if word & 0x9F000000 not in (0x10000000, 0x90000000):
        return None
    imm = ((word >> 5) & 0x7FFFF) << 2 | ((word >> 29) & 3)
    if imm & (1 << 20):
        imm -= 1 << 21
    return ((pc & ~0xFFF) + (imm << 12)) if word & 0x80000000 else pc + imm


def adjacent_reference_index(image, target_vas):
    """ADR and adjacent ADRP+ADD candidates only; not general disassembly."""
    counts = {}
    rows = {}
    pages = {v & ~0xFFF for v in target_vas}
    for _, sec, va, size, off in image.sections:
        if sec != "__text":
            continue
        for i, (word,) in enumerate(struct.iter_unpack("<I", memoryview(image.data)[off:off+(size//4)*4])):
            pc = va + i*4
            target = adr_target(word, pc)
            if target is None:
                continue
            kind = "ADR"
            if word & 0x80000000:
                if target not in pages or i*4+8 > size:
                    continue
                nxt = u32(image.data, off+i*4+4)
                if nxt & 0xFF800000 != 0x91000000 or (nxt >> 5) & 31 != word & 31:
                    continue
                target += ((nxt >> 10) & 0xFFF) << (12 if nxt & (1 << 22) else 0)
                kind = "ADRP_ADD_adjacent"
            if target not in target_vas:
                continue
            counts[target] = counts.get(target, 0) + 1
            candidates = rows.setdefault(target, [])
            if len(candidates) < LIMIT:
                candidates.append({"instruction_va": hex(pc), "kind": kind})
    return {hex(t): {"total": counts.get(t, 0), "truncated": counts.get(t, 0) > LIMIT,
                    "candidates": rows.get(t, [])} for t in sorted(target_vas)}


def model_inventory(z):
    rows = []
    for info in z.infolist():
        if info.filename.startswith(MODEL_ROOT) and not info.is_dir():
            name = info.filename[len(MODEL_ROOT):]
            rows.append({"name": name, "bytes": info.file_size})
    return rows


def audit(path, field_owners_only=False):
    with zipfile.ZipFile(path) as z:
        info = z.getinfo(BINARY)
        if info.file_size != SIZE:
            raise ValueError("Not the pinned 5.83.0 executable size")
        data = z.read(info)
        digest = hashlib.sha256(data).hexdigest()
        if digest != SHA256:
            raise ValueError("Not the pinned 5.83.0 executable hash")
        image = Image(data)
        if image.uuid != UUID or image.cryptid != 0:
            raise ValueError("Unexpected UUID or executable encryption state")
        models = model_inventory(z)
    types = type_index(image)
    if field_owners_only:
        return {"format": "STRAP_IPA_ACTIVITY_FIELD_OWNERS_V2",
                "program_sha256": digest, "binary_uuid": image.uuid,
                "swift_types": {k: v for k, v in types.items() if k != "candidates"},
                "call_chain_verified": False,
                "general_classifier_location_verified": False}
    strings = string_index(image)
    targets = {int(row["string_va"], 16) for group in strings.values()
               for row in group["candidates"]}
    return {"format": "STRAP_IPA_ACTIVITY_INDEX_V3", "program_sha256": digest,
            "binary_uuid": image.uuid, "binary_bytes": len(data), "cryptid": image.cryptid,
            "model_assets": models, "strings": strings, "swift_types": types,
            "direct_reference_candidates": adjacent_reference_index(image, targets),
            "call_chain_verified": False, "general_classifier_location_verified": False,
            "notes": "Bounded static candidates only. No model weights read or exported."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--field-owners-only", action="store_true",
                        help="Skip repeat instruction census; resolve reflection field owners only")
    args = parser.parse_args()
    print(json.dumps(audit(args.ipa, field_owners_only=args.field_owners_only), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
