"""Synthetic Mach-O/ARM64 tests. No vendor executable required."""
import io
import json
import struct
import unittest
import zipfile

from tools.ipa_activity_index import (Image, adr_target, adjacent_reference_index,
                                      string_index, type_index, decode_function_starts,
                                      direct_branch_target, function_start_index,
                                      sport_result_group, direct_conformance_candidates,
                                      activity_reference_census, model_label_audit,
                                      serialization_import_slots, MODEL_ROOT)


def fixture():
    # Three file-backed synthetic sections. Layout deliberately differs from
    # the actual IPA to exercise VA-to-file mapping rather than hardcoding it.
    sections = [
        ("__text", 0x100001000, 16, 0x400),
        ("__cstring", 0x100002080, 64, 0x500),
        ("__swift5_types", 0x100003000, 4, 0x600),
        ("__const", 0x100004000, 256, 0x700),
    ]
    cmd_size = 72 + 80 * len(sections)
    data = bytearray(0x900)
    struct.pack_into("<IIIIIIII", data, 0, 0xFEEDFACF, 0x0100000C,
                     0, 2, 1, cmd_size, 0, 0)
    struct.pack_into("<II16sQQQQIIII", data, 32, 0x19, cmd_size,
                     b"__TEXT", 0x100000000, 0x5000, 0, len(data),
                     7, 5, len(sections), 0)
    for k, (name, va, size, off) in enumerate(sections):
        struct.pack_into("<16s16sQQIIIIIIII", data, 104+80*k,
                         name.encode(), b"__TEXT", va, size, off,
                         2, 0, 0, 0, 0, 0, 0)
    # ADRP x8,+1 page; ADD x8,x8,#0x80. Exact string VA 0x100002080.
    struct.pack_into("<IIII", data, 0x400, 0xB0000008, 0x91020108,
                     0xD503201F, 0xD503201F)
    data[0x500:0x500+len(b"prefix_autoActivityRecs\0")] = b"prefix_autoActivityRecs\0"
    # Swift direct type record, context descriptor, name and field metadata.
    struct.pack_into("<i", data, 0x600, 0x1000)
    struct.pack_into("<Iiiii", data, 0x700, 17, 0, 0x38, 0, 0x50)
    name = b"ActivityClassifier\0"
    data[0x740:0x740+len(name)] = name
    # One field descriptor record with field name at context +0x90.
    struct.pack_into("<iiHHI", data, 0x760, 0, 0, 0, 12, 1)
    struct.pack_into("<Iii", data, 0x770, 0, 0, 0x18)
    data[0x790:0x79b] = b"prediction\0"
    return bytes(data)


class IPAActivityIndexTests(unittest.TestCase):
    def test_nonzero_va_mapping_and_real_string_start(self):
        image = Image(fixture())
        rows = string_index(image)["autoActivityRecs"]
        self.assertEqual(rows["total"], 1)
        row = rows["candidates"][0]
        self.assertEqual(row["string_va"], "0x100002080")
        self.assertEqual(row["token_va"], "0x100002087")
        self.assertFalse(row["exact"])
        self.assertNotIn("string", row)

    def test_adjacent_adrp_add_and_negative_adr(self):
        image = Image(fixture())
        refs = adjacent_reference_index(image, {0x100002080})
        self.assertEqual(refs["0x100002080"]["total"], 1)
        self.assertEqual(refs["0x100002080"]["candidates"][0],
                         {"instruction_va": "0x100001000", "kind": "ADRP_ADD_adjacent"})
        self.assertEqual(adr_target(0x10FFFFE0, 0x1000), 0xFFC)

    def test_type_record_and_reflection_names(self):
        rows = type_index(Image(fixture()))
        self.assertEqual(rows["records_examined"], 1)
        self.assertEqual(rows["matched"], 1)
        row = rows["candidates"][0]
        self.assertEqual(row["type_name"], "ActivityClassifier")
        self.assertEqual(row["descriptor_va"], "0x100004000")
        self.assertEqual(row["field_identifiers"], ["prediction"])
        self.assertIsNone(row["accessor_candidate_va"])

    def test_reflection_field_owner_can_have_unrelated_type_name(self):
        data = bytearray(fixture())
        name = b"UnrelatedEnvelope\0"
        data[0x740:0x740+len(name)] = name
        field = b"autoActivityRecs\0"
        data[0x790:0x790+len(field)] = field
        result = type_index(Image(bytes(data)))
        self.assertEqual(result["matched"], 0)
        self.assertEqual(result["field_records_examined"], 1)
        self.assertEqual(result["field_owners_matched"], 1)
        row = result["field_owner_candidates"][0]
        self.assertEqual(row["type_name"], "UnrelatedEnvelope")
        self.assertEqual(row["descriptor_va"], "0x100004000")
        self.assertEqual(row["field_descriptor_va"], "0x100004060")
        self.assertEqual(row["matched_fields"], [{
            "field": "autoActivityRecs",
            "field_record_va": "0x100004070",
            "name_reference_va": "0x100004078",
            "name_va": "0x100004090",
        }])

    def test_qualified_owner_from_direct_module_and_nested_type(self):
        data = bytearray(fixture())
        # Nominal context +4 -> nested parent at +0xa0.
        struct.pack_into("<i", data, 0x704, 0x9c)
        # Nested parent +4 -> module at +0xc0; name at +0xe0.
        struct.pack_into("<Iii", data, 0x7a0, 17, 0x1c, 0x38)
        struct.pack_into("<Iii", data, 0x7c0, 0, 0, 0x28)
        data[0x7e0:0x7e9] = b"Response\0"
        data[0x7f0:0x7f9] = b"TestAPI\0\0"
        row = type_index(Image(bytes(data)))["candidates"][0]
        self.assertEqual(row["qualified_type_name"], "TestAPI.Response.ActivityClassifier")
        self.assertEqual(row["parent_context"]["status"], "complete")

    def test_indirect_and_cyclic_parent_are_not_guessed(self):
        for rel, status in [(0x9d, "indirect_parent_unresolved"), (-4, "parent_cycle")]:
            data = bytearray(fixture())
            struct.pack_into("<i", data, 0x704, rel)
            row = type_index(Image(bytes(data)))["candidates"][0]
            self.assertIsNone(row["qualified_type_name"])
            self.assertEqual(row["parent_context"]["status"], status)

    def test_invalid_field_record_span_is_reported_incomplete(self):
        data = bytearray(fixture())
        struct.pack_into("<I", data, 0x76c, 4096)
        result = type_index(Image(bytes(data)))
        self.assertEqual(result["field_descriptors_incomplete"], 1)
        self.assertEqual(result["field_records_examined"], 0)
        self.assertEqual(result["field_owners_matched"], 0)

    def test_linker_delta_table_and_malformed_data(self):
        self.assertEqual(decode_function_starts(bytes.fromhex("802008000000"), 0x100000000),
                         [0x100001000, 0x100001008])
        for malformed in [b"\x80", b"\x01", b"\x00\x01", b"\xff"*10 + b"\x00"]:
            with self.subTest(malformed=malformed), self.assertRaises(ValueError):
                decode_function_starts(malformed, 0x100000000)

    def test_linker_function_candidates_without_ghidra_symbols(self):
        data = bytearray(fixture())
        old_command_size = struct.unpack_from("<I", data, 20)[0]
        struct.pack_into("<II", data, 16, 2, old_command_size + 16)
        struct.pack_into("<IIII", data, 32 + old_command_size,
                         0x26, 16, 0x880, 6)
        data[0x880:0x886] = bytes.fromhex("802008000000")
        struct.pack_into("<IIII", data, 0x400, 0x94000002, 0xD503201F,
                         0xD503201F, 0x17FFFFFD)
        result = function_start_index(Image(bytes(data)),
                                      [0x100001004, 0x10000100C, 0x100002080])
        self.assertEqual(result["status"], "static_linker_candidates_only")
        self.assertEqual(result["total_function_starts"], 2)
        first, second, noncode = result["candidates"]
        self.assertEqual(first["entry_candidate"], "0x100001000")
        self.assertEqual(first["span_upper_bound"], "0x100001008")
        self.assertFalse(first["exact_start"])
        self.assertEqual(first["branches"], [{"instruction_va": "0x100001000",
                                               "kind": "BL", "target_va": "0x100001008"}])
        self.assertEqual(second["branches"], [{"instruction_va": "0x10000100c",
                                                "kind": "B", "target_va": "0x100001000"}])
        self.assertIsNone(noncode["entry_candidate"])
        self.assertEqual(direct_branch_target(0x97FFFFFF, 0x1000), ("BL", 0xFFC))

    def test_absent_linker_metadata_is_not_inferred(self):
        result = function_start_index(Image(fixture()), [0x100001004])
        self.assertEqual(result, {"status": "function_starts_unavailable", "candidates": []})

    def test_sport_result_groups_require_relevant_context(self):
        self.assertIsNone(sport_result_group("Transport", ["confidence", "status"]))
        self.assertIsNone(sport_result_group("SleepScore", ["confidence", "source"]))
        self.assertIsNone(sport_result_group("AIChatFeatureFlags", ["autoActivityRecs"]))
        self.assertEqual(sport_result_group("WorkoutEnvelope", ["sport_name", "start", "end"]),
                         "sport_session_metadata")
        self.assertEqual(sport_result_group("WorkoutEnvelope", ["sportId", "classificationConfidence"]),
                         "sport_classification_state_metadata")
        self.assertEqual(sport_result_group("UnknownEnvelope", ["predictedSports"]),
                         "sport_prediction_metadata")
        self.assertEqual(sport_result_group("SportCatalog", ["sport_name"]),
                         "sport_label_metadata")

    def test_detected_workout_dto_does_not_prove_sport_prediction(self):
        self.assertEqual(sport_result_group("NewWorkoutDTO",
                         ["sportId", "autoDetected", "source", "during", "score"]),
                         "sport_detection_metadata")
        self.assertEqual(sport_result_group("Workout",
                         ["sportId", "source", "score", "during", "status"]),
                         "sport_session_metadata")
        self.assertEqual(sport_result_group("PillarActivityModel",
                         ["sportId", "detectedActivityMetadata", "startTime", "status"]),
                         "sport_detection_metadata")
        self.assertEqual(sport_result_group("ActivityDetectionPreferences",
                         ["auto_detect_workout", "auto_classify_workout"]),
                         "sport_preference_metadata")
        self.assertIsNone(sport_result_group("WhoopIconography",
                          ["autoDetectedActivity", "duration"]))
        self.assertEqual(sport_result_group("ResultEnvelope", ["predictedSports"]),
                         "sport_prediction_metadata")

    def test_sport_result_census_resolves_unrelated_owner_and_exact_fields(self):
        data = bytearray(fixture())
        data[0x740:0x740+len(b"WorkoutEnvelope\0")] = b"WorkoutEnvelope\0"
        data[0x790:0x790+len(b"sport_name\0")] = b"sport_name\0"
        struct.pack_into("<I", data, 0x76c, 2)
        struct.pack_into("<Iii", data, 0x77c, 0, 0, 0x2c)
        data[0x7b0:0x7b0+len(b"score_state\0")] = b"score_state\0"
        result = type_index(Image(bytes(data)), sport_results=True)
        self.assertEqual(result["field_records_examined"], 2)
        self.assertEqual(result["field_names_unresolved"], 0)
        group = result["sport_result_groups"]["sport_session_metadata"]
        self.assertEqual(group["total"], 1)
        self.assertFalse(group["truncated"])
        row = group["candidates"][0]
        self.assertEqual(row["type_name"], "WorkoutEnvelope")
        self.assertEqual([x["field"] for x in row["matched_fields"]], ["sport_name", "score_state"])
        self.assertEqual(row["matched_fields"][1]["name_reference_va"], "0x100004084")
        self.assertEqual(row["matched_fields"][1]["name_va"], "0x1000040b0")

    def test_sport_result_mode_does_not_change_default_owner_census(self):
        baseline = type_index(Image(fixture()))
        expanded = type_index(Image(fixture()), sport_results=True)
        self.assertNotIn("sport_result_groups", baseline)
        self.assertEqual({k: v for k, v in expanded.items() if k != "sport_result_groups"}, baseline)

    def test_resilient_witness_candidate_with_external_requirement_slot(self):
        data = bytearray(fixture())
        conf, typ = 0x1000040A0, 0x100004000
        struct.pack_into("<i", data, 0x880, conf-0x100005000)
        struct.pack_into("<iiiI", data, 0x7a0, 0x41, typ-(conf+4), 0, 0x10000)
        struct.pack_into("<Iii", data, 0x7b0, 1, 0x2d, 0x100001008-0x1000040B8)
        image = Image(bytes(data))
        image.sections.append(("__TEXT", "__swift5_proto", 0x100005000, 4, 0x880))
        report = direct_conformance_candidates(image, {typ: "TestWorkout"})
        self.assertEqual(report["matched"], 1)
        row = report["candidates"][0]
        self.assertTrue(row["protocol_reference_indirect"])
        self.assertEqual(row["protocol_reference_va"], "0x1000040e0")
        self.assertEqual(row["witness_status"], "resilient_relative_candidates")
        self.assertEqual(row["witnesses"], [{
            "slot": 0, "requirement_reference_va": "0x1000040e0",
            "requirement_reference_indirect": True,
            "executable_candidate_va": "0x100001008",
        }])
        struct.pack_into("<I", data, 0x7ac, 0x1010000)
        image = Image(bytes(data))
        image.sections.append(("__TEXT", "__swift5_proto", 0x100005000, 4, 0x880))
        row = direct_conformance_candidates(image, {typ: "TestWorkout"})["candidates"][0]
        self.assertEqual(row["witness_status"], "unsupported_conformance_flags")
        self.assertEqual(row["witnesses"], [])

    def test_classic_symbol_slot_resolves_only_known_serialization_import(self):
        data = bytearray(fixture())
        # One undefined nlist_64 symbol and one indirect-symbol index.
        struct.pack_into("<IBBHQ", data, 0x800, 1, 1, 0, 0, 0)
        data[0x820:0x820+len(b"\0_$sSeMp\0")] = b"\0_$sSeMp\0"
        struct.pack_into("<I", data, 0x850, 0)
        image = Image(bytes(data))
        image.symtab = (0x800, 1, 0x820, 32)
        image.indirect_table = (0x850, 1)
        image.indirect_pointer_sections = [(0x1000040E0, 8, 0)]
        report = serialization_import_slots(image, [0x1000040E0, 0x1000040E1])
        self.assertEqual(report["checked_slots"], 1)
        self.assertEqual(report["matches"], {"0x1000040e0": "Swift.Decodable"})
        image.indirect_table = (len(data), 1)
        self.assertEqual(serialization_import_slots(image, [])["status"],
                         "invalid_symbol_table_span")

    def test_batch_reference_census_branch_and_pointer_slot(self):
        data = bytearray(fixture())
        struct.pack_into("<IIII", data, 0x400, 0xB0000008, 0xF9404108,
                         0x97FFFFFE, 0xD503201F)
        refs = activity_reference_census(Image(bytes(data)), {0x100002080, 0x100001000})
        self.assertEqual(refs["0x100002080"]["candidates"], [{
            "instruction_va": "0x100001000", "kind": "ADRP_LDR64_adjacent_slot"}])
        self.assertEqual(refs["0x100001000"]["candidates"], [{
            "instruction_va": "0x100001008", "kind": "BL"}])

    def test_model_taxonomy_audit_distinguishes_exact_from_token_matches(self):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, "w") as z:
            z.writestr(MODEL_ROOT+"ActivityClassifier.class_names.json",
                       json.dumps(["spin_bike", "bicycle_crunch", "elliptical",
                                   "runningish", "bench press"]))
            z.writestr(MODEL_ROOT+"RepDetector.class_names.json",
                       json.dumps({"arbitrary": {"nested": ["running"]}}))
        with zipfile.ZipFile(stream) as z:
            rows = model_label_audit(z)
        self.assertEqual(rows[0]["label_count"], 5)
        self.assertEqual(rows[0]["target_label_token_match_counts"]["cycling"], 2)
        self.assertEqual(rows[0]["target_label_exact_match_counts"]["cycling"], 1)
        self.assertEqual(rows[0]["target_label_exact_match_counts"]["elliptical"], 1)
        self.assertEqual(rows[0]["target_label_token_match_counts"]["running"], 0)
        self.assertEqual(rows[1]["status"], "unrecognized_schema")

    def test_reject_malformed_header(self):
        with self.assertRaisesRegex(ValueError, "Mach-O"):
            Image(b"not a binary")
        data = bytearray(fixture())
        struct.pack_into("<I", data, 36, 4)
        with self.assertRaisesRegex(ValueError, "command size"):
            Image(bytes(data))


if __name__ == "__main__":
    unittest.main()
