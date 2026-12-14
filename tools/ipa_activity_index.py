"""Bounded, offline activity-pipeline index of the pinned WHOOP 5.83.0 IPA.

Only metadata and address candidates are reported. No extraction of model
weights, decryption, execution of app code, network traffic or device writes.
String/metadata/instruction matches are not proof of a classifier call chain.
"""
import argparse
from bisect import bisect_right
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
        self.text_base = None
        self.function_starts_region = None
        self.symtab = None
        self.indirect_table = None
        self.indirect_pointer_sections = []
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
            elif cmd == 0x2:
                if size != 24 or self.symtab is not None:
                    raise ValueError("Invalid symbol-table command")
                self.symtab = struct.unpack_from("<IIII", data, pos+8)
            elif cmd == 0xB:
                if size != 80 or self.indirect_table is not None:
                    raise ValueError("Invalid dynamic symbol-table command")
                self.indirect_table = struct.unpack_from("<II", data, pos+56)
            elif cmd == 0x26:
                if size != 16 or self.function_starts_region is not None:
                    raise ValueError("Invalid function-starts command")
                start, length = struct.unpack_from("<II", data, pos+8)
                if start + length > len(data):
                    raise ValueError("Function-starts data exceeds binary")
                self.function_starts_region = (start, length)
            elif cmd == 0x19:
                if size < 72:
                    raise ValueError("Truncated segment")
                if data[pos+8:pos+24].split(b"\0", 1)[0] == b"__TEXT":
                    if self.text_base is not None:
                        raise ValueError("Duplicate __TEXT segment")
                    self.text_base = struct.unpack_from("<Q", data, pos+24)[0]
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
                    if flags & 0xFF in (0x6, 0x7):
                        self.indirect_pointer_sections.append((va, length, u32(data, p+68)))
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



# Exact normalized metadata fields, not a guessed vendor API contract.
# Generic confidence/status fields alone must not pull unrelated models
# (e.g. sleep, AI coaching or image classification) into the sport census.
SPORT_FIELDS = {
    "sport", "sportid", "sportname", "sporttype", "sporttypeid",
    "activitytype", "activitytypeid", "activitytypename", "workouttype",
    "workouttypeid", "workouttypename", "sportcategory",
}
# Classification evidence is narrower than a detected-session flag.
# A workout score is usually strain; never interpret it as model confidence.
SPORT_PREDICTION_FIELDS = {
    "activityclassification", "workoutclassification", "sportclassification",
    "predictedactivity", "predictedactivities", "predictedsport",
    "predictedsports", "suggestedsport", "suggestedsports",
    "suggestedactivitytypes", "predictedactivitytypes", "predictedworkouttype",
    "activitypredictions", "sportpredictions", "workoutpredictions",
    "activityclassifications", "sportclassifications",
}
SPORT_CLASSIFICATION_STATE_FIELDS = {
    "autoclassifiedworkout", "autoclassifiedactivity", "autoclassifiedsport",
    "isautoclassified", "autoclassified", "classificationconfidence",
    "classificationstatus", "classificationmethod",
}
SPORT_DETECTION_FIELDS = {
    "isautodetected", "autodetected", "autodetectedactivity",
    "detectedactivity", "detectedactivities", "detectedworkout",
    "detectedworkouts", "detectedactivitymetadata",
}
SPORT_PREFERENCE_FIELDS = {
    "autoclassifyworkout", "autodetectworkout", "autodetectsleep",
}
SESSION_FIELDS = {
    "start", "end", "starttime", "endtime", "startsat", "endsat",
    "startdate", "enddate", "activityid", "workoutid", "activityidentifier",
    "workoutidentifier", "scorestate", "source", "duration", "during",
    "activityidv2", "createdat", "updatedat",
}
GENERIC_RESULT_FIELDS = {
    "confidence", "probability", "classification", "classificationresult",
    "predictions", "candidates", "scores", "score", "status",
    "detected", "autodetected", "autoclassified", "classificationmethod",
}
SPORT_RESULT_TYPE_TERMS = (
    "workoutclassification", "activityclassification",
    "activitydetection", "workoutdetection", "workoutprediction",
    "activityprediction", "detectedactivity", "autodetectedactivity",
    "activityentity", "workoutentity", "workoutresponse",
)
SPORT_RESULT_GROUPS = ("sport_prediction_metadata", "sport_classification_state_metadata",
                       "sport_detection_metadata", "sport_preference_metadata",
                       "sport_session_metadata", "sport_label_metadata", "named_type_only")
SPORT_GROUP_LIMIT = 64


def normalized_field(name):
    return name.lower().replace("_", "")


def sport_result_group(type_name, field_names):
    """Rank structural search leads, never assert a producer or wire schema."""
    fields = {normalized_field(n) for n in field_names}
    name = normalized_field(type_name)
    labels = bool(fields & SPORT_FIELDS)
    # Do not match the substring "sport" inside an unrelated Transport type.
    named = (name.startswith("sport") or "Sport" in type_name or
             any(t in name for t in SPORT_RESULT_TYPE_TERMS))
    # Explicit prediction fields are search leads even when the envelope has
    # an unrelated name. State/confidence fields require sport context.
    if fields & SPORT_PREDICTION_FIELDS:
        return "sport_prediction_metadata"
    if fields & SPORT_PREFERENCE_FIELDS:
        return "sport_preference_metadata"
    if (labels or named) and fields & SPORT_CLASSIFICATION_STATE_FIELDS:
        return "sport_classification_state_metadata"
    # A UI icon name alone (e.g. autoDetectedActivity) is not a result.
    if (labels or named) and fields & SPORT_DETECTION_FIELDS:
        return "sport_detection_metadata"
    if labels and fields & SESSION_FIELDS:
        return "sport_session_metadata"
    if labels:
        return "sport_label_metadata"
    if named:
        return "named_type_only"
    return None


def type_index(image, sport_results=False):
    rows, owner_rows = [], []
    records = unresolved = matched = owners_matched = field_records_examined = 0
    field_scan_incomplete = 0
    field_names_unresolved = 0
    sport_groups = {g: {"total": 0, "candidates": []} for g in SPORT_RESULT_GROUPS}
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
            field_names, selected, sport_fields = [], [], []
            all_field_names = []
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
                                field_names_unresolved += 1
                                continue
                            if sport_results:
                                all_field_names.append(field)
                                if normalized_field(field) in (SPORT_FIELDS | SPORT_PREDICTION_FIELDS | SPORT_CLASSIFICATION_STATE_FIELDS | SPORT_DETECTION_FIELDS | SPORT_PREFERENCE_FIELDS | SESSION_FIELDS | GENERIC_RESULT_FIELDS):
                                    if len(sport_fields) < LIMIT:
                                        sport_fields.append({"field": field, "field_record_va": hex(rec),
                                            "name_reference_va": hex(rec+8), "name_va": hex(target)})
                            if len(field_names) < 64:
                                field_names.append(field)
                            if field.lower() in OWNER_FIELDS:
                                if len(selected) < LIMIT:
                                    selected.append({"field": field,
                                                     "field_record_va": hex(rec),
                                                     "name_reference_va": hex(rec+8),
                                                     "name_va": hex(target)})
            sport_group = sport_result_group(name, all_field_names) if sport_results else None
            if not name_match and not selected and sport_group is None:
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
            if sport_group is not None:
                group = sport_groups[sport_group]
                group["total"] += 1
                if len(group["candidates"]) < SPORT_GROUP_LIMIT:
                    group["candidates"].append({**row, "matched_fields": sport_fields,
                        "field_identifiers_truncated": len(all_field_names) > len(field_names)})
            if name_match:
                matched += 1
                if len(rows) < LIMIT:
                    rows.append(row)
            if selected:
                owners_matched += 1
                if len(owner_rows) < LIMIT:
                    owner_rows.append({**row, "matched_fields": selected})
    for group in sport_groups.values():
        group["truncated"] = group["total"] > SPORT_GROUP_LIMIT
    return {"records_examined": records, "unresolved_records": unresolved,
            "matched": matched, "truncated": matched > LIMIT, "candidates": rows,
            "field_records_examined": field_records_examined,
            "field_descriptors_incomplete": field_scan_incomplete,
            "field_owners_matched": owners_matched,
            "field_owners_truncated": owners_matched > LIMIT,
            "field_owner_candidates": owner_rows,
            "field_names_unresolved": field_names_unresolved,
            **({"sport_result_groups": sport_groups} if sport_results else {})}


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



# Known static call-site/model/accessor addresses from the independently read
# 5.83.0 report. They are not asserted to be function starts.
FOCUSED_CODE_VAS = (
    0x106AC0564, 0x106AC0614, 0x106AC0640,
    0x106AC4E50, 0x106AC5030, 0x106AC14FC,
    0x106AC1F2C, 0x106AC23AC, 0x100EBA864, 0x1077F7240,
)
MAX_FUNCTION_STARTS = 2_000_000
MAX_CANDIDATE_SPAN = 32768


def decode_function_starts(data, base):
    """LC_FUNCTION_STARTS uses positive ULEB128 deltas from __TEXT.vmaddr.

    Treat the zero terminator and any trailing padding explicitly. Do not
    interpret arbitrary malformed linkedit data as code boundaries.
    """
    result = []
    position = 0
    address = base
    while position < len(data):
        delta = 0
        for shift in range(0, 70, 7):
            if position >= len(data):
                raise ValueError("Truncated function-start ULEB128")
            b = data[position]
            position += 1
            if shift == 63 and b > 1:
                raise ValueError("Function-start ULEB128 overflow")
            delta |= (b & 127) << shift
            if b & 128 == 0:
                break
        else:
            raise ValueError("Overlong function-start ULEB128")
        if delta == 0:
            if any(data[position:]):
                raise ValueError("Nonzero padding after function-start terminator")
            return result
        if len(result) >= MAX_FUNCTION_STARTS or address + delta >= 1 << 64:
            raise ValueError("Function-start count/address limit")
        address += delta
        result.append(address)
    raise ValueError("Missing function-start terminator")


def code_section(image, va):
    for seg, sec, start, size, off in image.sections:
        if seg == "__TEXT" and sec == "__text" and start <= va < start + size:
            return start, size, off
    return None


def direct_branch_target(word, pc):
    """Recognize only ARM64 B and BL imm26 encodings, not indirect branches."""
    op = word & 0xFC000000
    if op not in (0x14000000, 0x94000000):
        return None
    delta = word & 0x03FFFFFF
    if delta & 0x02000000:
        delta -= 0x04000000
    return ("BL" if op == 0x94000000 else "B", pc + delta*4)


def function_start_index(image, addresses):
    """Linker start candidates and bounded direct branch edges.

    A span between linker entries is an upper bound, not a proved function
    body. It may include padding, inline data, or separate unlisted code.
    Never reconstruct/modify the Ghidra project or emit instruction bytes.
    """
    if image.function_starts_region is None or image.text_base is None:
        return {"status": "function_starts_unavailable", "candidates": []}
    off, size = image.function_starts_region
    try:
        starts = decode_function_starts(memoryview(image.data)[off:off+size],
                                        image.text_base)
    except ValueError as exc:
        return {"status": "invalid_function_starts", "reason": str(exc),
                "candidates": []}
    # The starts table may contain other code sections. Do not associate a
    # __text address with a start in another section.
    executable_starts = [a for a in starts if a % 4 == 0 and code_section(image, a)]
    rows = []
    for va in sorted(set(addresses)):
        section = code_section(image, va)
        i = bisect_right(executable_starts, va) - 1
        row = {"address": hex(va), "entry_candidate": None}
        if va % 4 or section is None or i < 0:
            row["status"] = "no_aligned_start_candidate"
            rows.append(row)
            continue
        entry = executable_starts[i]
        if code_section(image, entry) != section:
            row["status"] = "no_start_in_section"
            rows.append(row)
            continue
        section_start, section_size, section_off = section
        next_start = executable_starts[i+1] if i+1 < len(executable_starts) else section_start+section_size
        upper = min(next_start, section_start+section_size)
        row.update({"status": "linker_start_candidate",
                    "entry_candidate": hex(entry), "span_upper_bound": hex(upper),
                    "address_offset": va-entry, "exact_start": va == entry})
        # Scan only bounded spans. Long spans are not silently truncated or
        # interpreted as a complete call graph.
        if upper-entry > MAX_CANDIDATE_SPAN:
            row["branches_status"] = "span_limit_exceeded"
            rows.append(row)
            continue
        branches = []
        count = 0
        for pc in range(entry, upper-3, 4):
            word = u32(image.data, section_off + pc-section_start)
            branch = direct_branch_target(word, pc)
            if branch is None:
                continue
            kind, target = branch
            if code_section(image, target) is None:
                continue
            if kind == "B" and entry <= target < upper:
                continue
            count += 1
            if len(branches) < LIMIT:
                branches.append({"instruction_va": hex(pc), "kind": kind,
                                 "target_va": hex(target)})
        row.update({"branches_status": "bounded_encoding_candidates",
                    "branch_count": count, "branches_truncated": count > LIMIT,
                    "branches": branches})
        rows.append(row)
    return {"status": "static_linker_candidates_only",
            "total_function_starts": len(starts),
            "aligned_text_starts": len(executable_starts),
            "candidates": rows}



# Exact type descriptors independently located in the pinned 5.83.0 scans.
# An entry is a metadata anchor, NOT a recovered decoder or sport producer.
SPORT_ANCHORS = {
    0x10A91CEA4: "Whoop.Workout",
    0x10A92205C: "Whoop.NewWorkoutDTO",
    0x10A9B67EC: "WhoopDesignModels.PillarActivityModel",
    0x10AA13B20: "WhoopActivities.PostActivityData",
    0x10AA578B0: "WhoopHome.ActivityDetectedModel",
    0x10AA42144: "WhoopActivityDetectionSettings.ActivityDetectionPreferences",
    0x10AA27B54: "ActivityClassifierCoreML",
    0x10AA27B90: "RepDetectorCoreML",
}
MODEL_LABEL_MEMBERS = ("ActivityClassifier.class_names.json", "RepDetector.class_names.json")
LABEL_TERMS = {
    "running": ("run", "running", "treadmill"),
    "walking": ("walk", "walking"),
    "cycling": ("cycling", "cycle", "bicycle", "bike", "spinning", "spin",
                "spin bike", "stationary bike", "indoor cycling"),
    "elliptical": ("elliptical", "crosstrainer", "cross trainer", "cross-training"),
    "swimming": ("swim", "swimming"),
    "rowing": ("rowing", "rower"),
    "strength": ("squat", "deadlift", "bench press", "shoulder press", "curl", "push press"),
}
MAX_LABEL_FILE = 65536


def model_labels(value):
    """Recognize a few explicit JSON class-list forms; never guess a schema."""
    if isinstance(value, list) and all(isinstance(x, str) for x in value):
        return "string_list", value
    if isinstance(value, dict) and value:
        if all(isinstance(k, str) and k.isdecimal() and isinstance(v, str)
               for k, v in value.items()):
            return "id_to_label", list(value.values())
        if all(isinstance(k, str) and type(v) is int for k, v in value.items()):
            return "label_to_id", list(value)
        for key in ("classes", "class_names", "labels"):
            child = value.get(key)
            if isinstance(child, list) and all(isinstance(x, str) for x in child):
                return "wrapped_" + key, child
    return None, []


def model_label_audit(z):
    """Report only taxonomy counts and fixed target matches, never weights."""
    rows = []
    for name in MODEL_LABEL_MEMBERS:
        try:
            info = z.getinfo(MODEL_ROOT + name)
        except KeyError:
            rows.append({"member": name, "status": "missing"})
            continue
        if info.file_size > MAX_LABEL_FILE:
            rows.append({"member": name, "status": "size_limit"})
            continue
        try:
            value = json.loads(z.read(info))
        except (ValueError, UnicodeError, OSError, RuntimeError, zipfile.BadZipFile):
            rows.append({"member": name, "status": "unreadable_json"})
            continue
        schema, labels = model_labels(value)
        if schema is None:
            rows.append({"member": name, "status": "unrecognized_schema"})
            continue
        if len(labels) > 4096 or any(len(label) > 256 for label in labels):
            rows.append({"member": name, "status": "label_limit"})
            continue
        # Use token boundaries, not arbitrary substrings ("row" is not a
        # rowing-machine class). Underscores/hyphens are label separators.
        canonical = [" ".join(re.findall(r"[a-z0-9]+", label.lower())) for label in labels]
        matches_by_term, exact_by_term = {}, {}
        for group, aliases in LABEL_TERMS.items():
            terms = [" ".join(re.findall(r"[a-z0-9]+", a.lower())) for a in aliases]
            matches_by_term[group] = sum(any(" " + term + " " in " " + label + " "
                                             for term in terms) for label in canonical)
            exact_by_term[group] = sum(label in terms for label in canonical)
        rows.append({"member": name, "status": "taxonomy_only", "schema": schema,
                     "label_count": len(labels), "distinct_label_count": len(set(labels)),
                     "target_label_token_match_counts": matches_by_term,
                     "target_label_exact_match_counts": exact_by_term})
    return rows


def direct_conformance_candidates(image, targets):
    """Swift ABI fixed descriptor fields and narrowly supported resilient witnesses.

    ABI reference: swiftlang/swift include/swift/ABI/Metadata.h and
    MetadataValues.h. Only direct nominal type references are matched.
    Imported protocol/requirement pointers are reported as slots, not
    guessed names. Unknown flags, packed requirements, indirect types,
    chained-fixup witness patterns and async layouts are left unresolved.
    """
    rows = []
    counts = {"records_examined": 0, "unmapped_records": 0,
              "unsupported_type_refs": 0, "matched": 0}
    for _, sec, va, size, off in image.sections:
        if sec not in ("__swift5_proto", "__swift5_proto2"):
            continue
        for p in range(off, off+size-3, 4):
            counts["records_examined"] += 1
            record = va+p-off
            conf = image.relative(record)
            q = image.locate(conf, 16) if conf is not None else None
            if q is None:
                counts["unmapped_records"] += 1
                continue
            flags = u32(image.data, q+12)
            if (flags >> 3) & 7:
                counts["unsupported_type_refs"] += 1
                continue
            typ = image.relative(conf+4)
            if typ not in targets:
                continue
            counts["matched"] += 1
            if len(rows) >= LIMIT:
                continue
            proto_rel = i32(image.data, q)
            proto_addr = conf + (proto_rel & ~1) if proto_rel else None
            pattern = image.relative(conf+8)
            row = {"owner": targets[typ], "type_descriptor_va": hex(typ),
                   "conformance_va": hex(conf), "record_va": hex(record),
                   "protocol_reference_va": hex(proto_addr) if proto_addr is not None else None,
                   "protocol_reference_indirect": bool(proto_rel & 1),
                   "witness_pattern_va": hex(pattern) if pattern is not None else None,
                   "flags": hex(flags), "witnesses": []}
            # A local, direct protocol descriptor can be named without
            # interpreting a raw pointer as an imported symbol.
            if proto_addr is not None and not proto_rel & 1:
                h = image.locate(proto_addr, 12)
                if h is not None and u32(image.data, h) & 31 == 3:
                    name_va = image.relative(proto_addr+8)
                    row["local_protocol_name"] = image.identifier(name_va) if name_va is not None else None
            # Known flags with simple trailing layout. In particular,
            # reject pack-shape/global-actor/other unfamiliar layouts.
            allowed = 0x0003FFFF
            if flags & ~allowed or flags & 7:
                row["witness_status"] = "unsupported_conformance_flags"
            elif flags & (1 << 16):
                tail = conf+16 + (4 if flags & (1 << 6) else 0) + ((flags >> 8) & 255)*12
                h = image.locate(tail, 4)
                n = u32(image.data, h) if h is not None else None
                if n is None or n > 128 or image.locate(tail, 4+n*8) is None:
                    row["witness_status"] = "invalid_resilient_witness_span"
                else:
                    row["witness_status"] = "resilient_relative_candidates"
                    for index in range(n):
                        rec = tail+4+8*index
                        rp = image.locate(rec, 8)
                        rr = i32(image.data, rp)
                        req = rec+(rr & ~1) if rr else None
                        impl = image.relative(rec+4)
                        row["witnesses"].append({
                            "slot": index, "requirement_reference_va": hex(req) if req is not None else None,
                            "requirement_reference_indirect": bool(rr & 1),
                            "executable_candidate_va": hex(impl) if impl is not None and
                                impl % 4 == 0 and code_section(image, impl) else None})
            else:
                # A non-resilient table pattern may contain dyld fixups.
                # Without a verified fixup mapping do not guess its slots.
                row["witness_status"] = "pattern_not_decoded"
            rows.append(row)
    return {**counts, "truncated": counts["matched"] > LIMIT, "candidates": rows,
            "coverage": "direct nominal conformances only; witness protocol identity unresolved for indirect refs"}



# Exact Swift stdlib protocol/requirement symbols. No arbitrary import
# strings, URLs, secrets, runtime addresses or account data are emitted.
SERIALIZATION_IMPORTS = {
    "$sSeMp": "Swift.Decodable",
    "$sSEMp": "Swift.Encodable",
    "$sSe4fromxs7Decoder_p_tKcfCTq": "Swift.Decodable.init(from:)",
    "$sSE6encode2toys7Encoder_p_tKFTq": "Swift.Encodable.encode(to:)",
}


def serialization_import_slots(image, addresses):
    """Resolve classic Mach-O indirect pointer slots if metadata supports it.

    LC_SYMTAB + LC_DYSYMTAB + pointer-section reserved1 establish the
    slot-to-symbol relationship. Never treat raw/chained pointers as VAs.
    A missing match does not establish absence (e.g. chained-only imports).
    """
    if image.symtab is None or image.indirect_table is None:
        return {"status": "indirect_symbol_metadata_unavailable", "matches": {}}
    symoff, nsyms, stroff, strsize = image.symtab
    indoff, nind = image.indirect_table
    if (symoff+nsyms*16 > len(image.data) or stroff+strsize > len(image.data)
            or indoff+nind*4 > len(image.data)):
        return {"status": "invalid_symbol_table_span", "matches": {}}
    out = {}
    checked = 0
    for va in sorted(set(addresses)):
        for start, size, first in image.indirect_pointer_sections:
            if not start <= va < start+size or (va-start)%8 or va+8 > start+size:
                continue
            slot = first+(va-start)//8
            if slot >= nind:
                continue
            sym = u32(image.data, indoff+slot*4)
            # INDIRECT_SYMBOL_LOCAL/ABS markers are not nlist indices.
            if sym & 0xC0000000 or sym >= nsyms:
                continue
            p = symoff+sym*16
            strx = u32(image.data, p)
            n_type = image.data[p+4]
            if n_type & 0xE0 or n_type & 0x0E != 0 or strx >= strsize:
                continue
            checked += 1
            end = image.data.find(b"\0", stroff+strx, min(stroff+strsize, stroff+strx+256))
            if end < 0:
                continue
            try:
                name = image.data[stroff+strx:end].decode("ascii").removeprefix("_")
            except UnicodeDecodeError:
                continue
            if name in SERIALIZATION_IMPORTS:
                out[hex(va)] = SERIALIZATION_IMPORTS[name]
    return {"status": "classic_indirect_symbols_only", "checked_slots": checked,
            "matches": out}


def activity_reference_census(image, targets):
    """One ARM64 aligned encoding pass for code/data anchor references.

    Covers direct B/BL, ADR, adjacent ADRP+ADD and adjacent 64-bit
    ADRP+LDR unsigned-immediate address materialization. No reachability,
    indirect dispatch, nonadjacent register tracking or executable bytes.
    """
    targets = set(targets)
    pages = {v & ~0xFFF for v in targets}
    rows = {hex(v): {"total": 0, "candidates": []} for v in sorted(targets)}
    for _, sec, va, size, off in image.sections:
        if sec != "__text":
            continue
        words = memoryview(image.data)[off:off+(size//4)*4]
        for i, (word,) in enumerate(struct.iter_unpack("<I", words)):
            pc = va+4*i
            branch = direct_branch_target(word, pc)
            if branch is not None:
                kind, target = branch
            else:
                target = adr_target(word, pc)
                if target is None:
                    continue
                kind = "ADR"
                if word & 0x80000000:
                    if target not in pages or 4*i+8 > size:
                        continue
                    nxt = u32(image.data, off+4*i+4)
                    if (nxt >> 5) & 31 != word & 31 or word & 31 == 31:
                        continue
                    if nxt & 0xFF800000 == 0x91000000:
                        target += ((nxt >> 10) & 0xFFF) << (12 if nxt & (1 << 22) else 0)
                        kind = "ADRP_ADD_adjacent"
                    elif nxt & 0xFFC00000 == 0xF9400000:
                        target += ((nxt >> 10) & 0xFFF)*8
                        kind = "ADRP_LDR64_adjacent_slot"
                    else:
                        continue
            if target not in targets:
                continue
            row = rows[hex(target)]
            row["total"] += 1
            if len(row["candidates"]) < 32:
                row["candidates"].append({"instruction_va": hex(pc), "kind": kind})
    for row in rows.values():
        row["truncated"] = row["total"] > len(row["candidates"])
    return rows


def final_activity_batch(image, labels):
    # All anchors must still point to named type descriptors in the pinned
    # binary. Fail closed rather than scan arbitrary addresses.
    anchors = {}
    for va, owner in SPORT_ANCHORS.items():
        p = image.locate(va, 20)
        name_va = image.relative(va+8) if p is not None else None
        actual = image.identifier(name_va) if name_va is not None else None
        if p is None or u32(image.data, p) & 31 not in (16,17,18) or actual != owner.split(".")[-1]:
            raise ValueError("Pinned activity descriptor mismatch: " + owner)
        anchors[va] = owner
    conformances = direct_conformance_candidates(image, anchors)
    targets = set(anchors) | set(FOCUSED_CODE_VAS)
    import_slots = set()
    witness_code = set()
    for va in anchors:
        accessor = image.relative(va+12)
        if accessor is not None and code_section(image, accessor):
            targets.add(accessor)
    for row in conformances["candidates"]:
        for field in ("conformance_va", "protocol_reference_va", "witness_pattern_va"):
            if row[field] is not None:
                targets.add(int(row[field], 16))
        if row["protocol_reference_indirect"] and row["protocol_reference_va"] is not None:
            import_slots.add(int(row["protocol_reference_va"], 16))
        for witness in row["witnesses"]:
            if witness["requirement_reference_indirect"] and witness["requirement_reference_va"] is not None:
                import_slots.add(int(witness["requirement_reference_va"], 16))
            if witness["executable_candidate_va"] is not None:
                witness_code.add(int(witness["executable_candidate_va"], 16))
            for field in ("requirement_reference_va", "executable_candidate_va"):
                if witness[field] is not None:
                    targets.add(int(witness[field], 16))
    if len(targets) > 1024:
        raise ValueError("Activity reference target limit")
    imports = serialization_import_slots(image, import_slots)
    for row in conformances["candidates"]:
        row["serialization_protocol"] = imports["matches"].get(row["protocol_reference_va"])
        for witness in row["witnesses"]:
            witness["serialization_requirement"] = imports["matches"].get(witness["requirement_reference_va"])
    references = activity_reference_census(image, targets)
    # Recover linker starts for a bounded prefix of each witness/reference
    # list. Do not multiply a 671k-entry linker scan per query.
    code_targets = {v for v in targets if code_section(image, v)}
    for row in references.values():
        code_targets.update(int(x["instruction_va"], 16) for x in row["candidates"][:2])
    priority = witness_code | {v for v in FOCUSED_CODE_VAS if code_section(image, v)}
    selected = sorted(priority) + sorted(code_targets-priority)
    linker = function_start_index(image, selected[:64])
    for row in linker["candidates"]:
        if len(row.get("branches", [])) > 16:
            row["branches"] = row["branches"][:16]
            row["branches_truncated"] = True
    return {"format": "STRAP_IPA_ACTIVITY_DEEP_BATCH_V1",
            "program_sha256": SHA256, "binary_uuid": image.uuid,
            "model_taxonomy": labels, "conformances": conformances,
            "serialization_imports": imports,
            "direct_reference_candidates": references,
            "linker_addresses_total": len(selected),
            "linker_addresses_truncated": len(selected) > 64,
            "focused_linker_candidates": linker,
            "call_chain_verified": False,
            "general_classifier_location_verified": False,
            "notes": "Static candidates only; no weights or vendor executable bytes exported."}


def model_inventory(z):
    rows = []
    for info in z.infolist():
        if info.filename.startswith(MODEL_ROOT) and not info.is_dir():
            name = info.filename[len(MODEL_ROOT):]
            rows.append({"name": name, "bytes": info.file_size})
    return rows


def audit(path, field_owners_only=False, sport_results_only=False, deep_batch=False):
    if sum((field_owners_only, sport_results_only, deep_batch)) > 1:
        raise ValueError("Choose only one focused scan")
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
        if deep_batch:
            labels = model_label_audit(z)
        models = model_inventory(z)
    if deep_batch:
        return final_activity_batch(image, labels)
    types = type_index(image, sport_results=sport_results_only)
    if sport_results_only:
        # Bound executable candidates separately from metadata census. The
        # first eight retained owners per evidence group are search leads,
        # not a ranking of likely real inference producers.
        focused = {int(row["accessor_candidate_va"], 16)
                   for group in types["sport_result_groups"].values()
                   for row in group["candidates"][:8]
                   if row["accessor_candidate_va"] is not None}
        return {"format": "STRAP_IPA_SPORT_RESULT_OWNERS_V2",
                "program_sha256": digest, "binary_uuid": image.uuid,
                "swift_types": {k: v for k, v in types.items()
                                if k not in ("candidates", "field_owner_candidates")},
                "focused_linker_candidates": function_start_index(image, focused),
                "call_chain_verified": False,
                "general_classifier_location_verified": False,
                "note": "Static metadata leads only; no network requests or producer claim."}
    focused = set(FOCUSED_CODE_VAS)
    for row in types["field_owner_candidates"]:
        if row["accessor_candidate_va"] is not None:
            focused.add(int(row["accessor_candidate_va"], 16))
    linker = function_start_index(image, focused)
    if field_owners_only:
        return {"format": "STRAP_IPA_ACTIVITY_FIELD_OWNERS_V3",
                "program_sha256": digest, "binary_uuid": image.uuid,
                "swift_types": {k: v for k, v in types.items() if k != "candidates"},
                "focused_linker_candidates": linker,
                "call_chain_verified": False,
                "general_classifier_location_verified": False}
    strings = string_index(image)
    targets = {int(row["string_va"], 16) for group in strings.values()
               for row in group["candidates"]}
    return {"format": "STRAP_IPA_ACTIVITY_INDEX_V4", "program_sha256": digest,
            "binary_uuid": image.uuid, "binary_bytes": len(data), "cryptid": image.cryptid,
            "model_assets": models, "strings": strings, "swift_types": types,
            "direct_reference_candidates": adjacent_reference_index(image, targets),
            "focused_linker_candidates": linker,
            "call_chain_verified": False, "general_classifier_location_verified": False,
            "notes": "Bounded static candidates only. No model weights read or exported."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", required=True, type=Path)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--field-owners-only", action="store_true",
                       help="Skip repeat instruction census; resolve field owners and focused linker candidates")
    group.add_argument("--sport-results-only", action="store_true",
                       help="Search sport label, session and prediction metadata independently of AI Coach names")
    group.add_argument("--deep-batch", action="store_true",
                       help="Batch sport DTO conformances, direct references and local model taxonomy counts")
    args = parser.parse_args()
    print(json.dumps(audit(args.ipa, field_owners_only=args.field_owners_only,
                           sport_results_only=args.sport_results_only,
                           deep_batch=args.deep_batch), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
