"""Trace workout ID conversion and Add Activity analytics in two pinned iOS builds.

Offline metadata and instruction checks only. Run from the repository root with
python -m tools.ipa_workout_sport_trace FILE.ipa [FILE.ipa ...].
"""
import argparse
import hashlib
import json
import zipfile

from .ipa_activity_candidate_trace import (
    address_pair, check_decoders, check_fields, import_pool, pinned_trace, require,
    verify_import_call,
)
from .ipa_activity_cycle_trace import (
    ENTRIES, array_element, check_callback, check_layout, check_page, check_record,
    checks, field_type, request, symbolic,
)
from .ipa_activity_submission_trace import ANCHORS

EVENTS = {"5.80.2": 0x10639899C, "5.83.0": 0x10732D51C}


def copy_size(t, pool, pc, size):
    helper = t.branch(pc, "BL")
    t.expect(helper, 0x52800002 | (size << 5))  # mov w2, #size
    verify_import_call(t, pool, helper + 4, "_memcpy", kind="B")


def check_select(words, tag_slot, value_slot, output):
    """Match the five instructions that replace an absent Int? or UInt? with 0."""
    for n, scale in [(tag_slot, 4), (value_slot, 8), (output, 8)]:
        require(n >= 0 and n % scale == 0 and n // scale < 4096, "Bad field offset")
    require(list(words) == [
        0xB94003E8 | (tag_slot // 4 << 10),     # ldr w8, [sp, #tag]
        0x7100051F,                            # cmp w8, #1
        0xF94003E8 | (value_slot // 8 << 10),   # ldr x8, [sp, #payload]
        0x9A8803E8,                            # csel x8, xzr, x8, eq
        0xF9000268 | (output // 8 << 10),       # str x8, [x19, #field]
    ], "Unexpected optional-to-integer conversion")


def domain_layout(t, anchors, handler, loop):
    """Bind Cycle.strain.workouts and its nested result to the response type."""
    cycle = t.rebase(anchors.cycle_class + 64)
    require(t.name(cycle) == "Cycle", "Unexpected owner")
    strain = symbolic(t, field_type(t, cycle, "strain"), "CycleStrain")
    workout = array_element(t, field_type(t, strain, "workouts"), "Workout", optional=False)
    meta = check_layout(t, workout, 416, {"id": 32, "source": 80, "sportId": 96,
                                          "workoutResult": 160})
    # A helper working on the loop's output uses this same concrete metadata.
    require(t.pair(t.branch(loop + 0x234, "BL") + 0x14, 2) == meta, "Wrong loop output")
    nested = field_type(t, workout, "workoutResult")
    result = symbolic(t, nested, "WorkoutResult")
    t.literal(nested + 5, "Sg")
    page_result = t.rebase(t.pair(handler + 0x60, 27) + 8)
    via_page = symbolic(t, field_type(t, page_result, "strain"), "CycleStrainResult")
    via_model = symbolic(t, field_type(t, strain, "cycleStrainResult"), "CycleStrainResult")
    require(via_page == via_model and
            array_element(t, field_type(t, via_page, "workouts"), "WorkoutResult",
                          optional=True) == result, "Different input array")
    check_layout(t, result, 256, {"id": 88, "source": 168, "sportId": 184})
    for key, typ in (("sportId", "Si"), ("id", "Su"), ("source", "SS")):
        t.literal(field_type(t, workout, key), typ)
        t.literal(field_type(t, result, key), typ + "Sg")


def trace_workouts(t, build, pool):
    entry = ENTRIES[build.version]
    send = t.branch(entry + 0x6C, "BL")
    _, page, init, record = request(t, pool, send)
    check_page(t, pool, page, init, send)
    dto = check_decoders(t, build.version)["NewWorkoutDTO"]
    _, items = check_record(t, pool, record, int(dto["witness"], 16))
    handler, _, upstream = check_callback(t, pool, entry, send, items)
    anchors = ANCHORS[build.version]
    base = anchors.activity_loop
    # CycleResult local +1736, strain +400, 104-byte copy to +1072.
    checks(t, base, {0x510: 0x911B2275, 0x514: 0x9110C260, 0x518: 0x910642A1,
                     0x538: 0x9110C260})
    copy_size(t, pool, base + 0x51C, 104)
    ctor = t.branch(base + 0x53C, "BL")
    checks(t, ctor, {0x14: 0xAA0003F3, 0xA8: 0x8B150280, 0xAC: 0xAA1303E1})
    copy_size(t, pool, ctor + 0xB0, 104)
    loop = t.branch(ctor + 0xC0, "BL")
    domain_layout(t, anchors, handler, loop)
    # Load array at FP - 192 + 96. Input data begins after the 32-byte header.
    # The second copy embeds one input at +160 in a 416-byte Workout.
    checks(t, loop, {0x20: 0xD10303A0, 0x24: 0x8B080281, 0x38: 0xF85A03B9,
                     0x128: 0x91008335, 0x130: 0x9106C3FB, 0x15C: 0x911143E0,
                     0x160: 0xAA1503E1, 0x1F8: 0x91028360, 0x1FC: 0x911143E1,
                     0x204: 0x9106C3F4, 0x214: 0x911943E0, 0x218: 0x9106C3E1,
                     0x28C: 0x52803408, 0x290: 0x9B085AE8, 0x294: 0x91008100,
                     0x298: 0x911943E1, 0x2A0: 0x910402B5})
    for offset, size in [(0x28, 104), (0x164, 256), (0x200, 256), (0x21C, 416), (0x29C, 416)]:
        copy_size(t, pool, loop + offset, size)
    assign = t.branch(loop + 0x208, "BL")
    # x19 = output. x0 advances to the nested result. Preserve the two tags
    # separately from their payloads and check the whole-result guard.
    checks(t, assign, {
        0x2C: 0xAA1403F3, 0x30: 0xAA1403E0, 0x34: 0xF84A0C15,
        0x5C: 0xF9402C08, 0x60: 0xF9001FE8, 0x64: 0x39418008, 0x68: 0x290527E8,
        0xA0: 0xA94AE008, 0xA4: 0xF9002FE8, 0xA8: 0xF9405C09, 0xAC: 0x39430008,
        0xB0: 0xB90067E8, 0xB8: 0xA906A3E9, 0xDC: 0x7100041F, 0xE0: 0x54000D40,
        0x1D4: 0xF100031F, 0x1D8: 0xF9402FE8, 0x1DC: 0x9A8803F5,
        0x1E0: 0xD2FC0019, 0x1E4: 0x9A98033A, 0x1F4: 0xA9056A75,
    })
    t.expect(t.branch(assign + 0xD8, "BL"), 0xF9405808)
    for off, tag, val, dest in [(0x174, 40, 56, 32), (0x1F8, 100, 104, 96)]:
        check_select([t.insn(assign + off + 4*i) for i in range(5)], tag, val, dest)
    return {"optional_mapper": hex(upstream), "workout_loop": hex(loop),
            "domain_assignment": hex(assign), "sport_store": hex(assign + 0x208),
            "absent_sportId_default": 0, "absent_record_id_default": 0,
            "raw_optional_retained_in": "Workout.workoutResult"}


def update_flag(t, build, dispatch):
    """Follow the update event through its async continuations to state assignment."""
    require(list(t.fields(build.edit_type))[4] == "fromPrediction", "Wrong input field")
    require(t.branch(dispatch + 0xB4, "BL") == t.rel(build.edit_type + 12),
            "Wrong edit metadata")
    checks(t, dispatch, {0x24: 0xF940D6D4, 0x8C: 0x7100041F, 0xB8: 0xAA0003FA,
                         0x13C: 0xB9802348, 0x140: 0x38686A88, 0x144: 0x390126C8})
    first = t.pair(dispatch + 0x15C, 9)
    second = t.pair(first + 0x48, 8)
    rebuild = t.pair(second + 0x28, 0)
    # The older optimizer selected x28/w23 in place of x25/w20.
    checks(t, rebuild, {0x170: 0x394126C8, 0x174: 0xB9002BE8, 0x1A4: 0xF940F6D3})
    if build.version == "5.80.2":
        checks(t, rebuild, {0x1A8: 0xF940EADC, 0x1AC: 0xA95B6AD5})
        write = rebuild + 0x228
        checks(t, write, {0: 0xB9802388, 4: 0xB9402BF7, 8: 0x38286A77,
                          0x28: 0x8B1A02A1, 0x2C: 0xAA1303E0})
        dest_reg = 26
    else:
        checks(t, rebuild, {0x1A8: 0xF940EAD9, 0x1AC: 0xA95B6ADC})
        write = rebuild + 0x238
        checks(t, write, {0: 0xB9802328, 4: 0xB9402BF4, 8: 0x38286A74,
                          0x28: 0x8B150381, 0x2C: 0xAA1303E0})
        dest_reg = 21
    # Normalize only the destination of LDR for the shared ADRP parser.
    pc = write + 12
    load = t.insn(pc + 4)
    slot = address_pair(pc, t.insn(pc), (load & ~31) | 8, 8, load=True)
    require(load & 31 == dest_reg and slot == t.rebase(build.ivars - 14 * 32),
            "Unexpected destination for activityObject")
    transfer = t.branch(write + 0x30, "BL")
    require(t.branch(transfer + 0x18, "BL") == t.rel(build.activity_object + 12),
            "Wrong assignment metadata")
    checks(t, transfer, {12: 0xAA0103F3, 16: 0xAA0003F4, 0x20: 0xF85F8008,
                         0x24: 0xF9400D08, 0x28: 0xAA1303E0, 0x2C: 0xAA1403E1,
                         0x30: 0xD63F0100})
    return write + 8


def trace_save(t, build):
    """Check where the Add Activity save event gets its analytics Boolean."""
    check_fields(t, build)
    event = EVENTS[build.version]
    dispatch = t.pair(event + 0x100, 0)
    require(t.branch(event + 0x48, "BL") == t.rel(build.activity_object + 12),
            "Unexpected state metadata")
    t.expect(event + 0x4C, 0xF900EAC0)
    enum = t.pair(t.branch(dispatch + 0x2C, "BL") + 8, 2)
    require(t.name(enum) == "CreateActivityViewEvent" and
            list(t.fields(enum))[1] == "update" and list(t.fields(enum))[5] == "save",
            "Different event")
    owner = enum + 40
    require(t.name(owner) == "CreateActivityInteractor" and
            symbolic(t, field_type(t, owner, "activityObject"), "ActivityObject")
            == build.activity_object, "Different state owner")
    require(list(t.fields(build.activity_object))[4] == "fromPrediction",
            "Unexpected fifth field")
    for index, offset, name in [(0, 0x1A8, "activityObject"), (7, 0x190, "analyticInteractor")]:
        rec = build.ivars + (index - 14) * 32
        t.literal(t.rebase(rec + 8), name)
        require(t.rebase(rec) == t.pair(dispatch + offset, 8, load=True), "Wrong ivar")
    # Case 5 reads the fifth state field via metadata +32 and passes it in w2.
    checks(t, dispatch, {0x180: 0x7100141F, 0x184: 0x54000FA1, 0x188: 0xF940EAD8,
                         0x18C: 0xF940DAD3, 0x1B4: 0x8B080273, 0x1D4: 0xB9802308,
                         0x1D8: 0x38686A73, 0x214: 0xAA1303E2})
    save = t.branch(dispatch + 0x234)
    t.expect(save + 0x24, 0x3903C2C2)
    resume = t.pair(save + 0x3C, 8)
    analytics = t.pair(resume + 0x30, 0)
    t.literal(t.pair(analytics + 0x50, 8), "Add Activity - Save")
    t.literal(t.pair(analytics + 0xE4, 8), "activity_autodetected")
    checks(t, analytics, {0x2C: 0x3943C2DA, 0x100: 0xA907AC0A, 0x104: 0xF9004408,
                          0x10C: 0x3902401A})
    return {"prediction_flag_write": hex(update_flag(t, build, dispatch)),
            "save_case": hex(dispatch + 0x180), "analytics": hex(analytics),
            "activity_autodetected_input": "ActivityObject.fromPrediction"}


def catalog_check(path):
    """Independently check the bundled ID label. This is a small catalog subset."""
    member = "Payload/Whoop.app/sports.json"
    with zipfile.ZipFile(path) as z:
        found = [entry for entry in z.infolist() if entry.filename == member]
        require(len(found) == 1 and found[0].file_size == 3194, "Wrong sports catalog")
        data = z.read(found[0])
    expected = "5c97f6746905163e47c645b04f81fb0f4e50be72a09659f7214a7fb355a56512"
    require(hashlib.sha256(data).hexdigest() == expected, "Catalog identity mismatch")
    names = {row["id"]: row["name"] for row in json.loads(data)}
    require(len(names) == 8 and names.get(0) == "Running", "Wrong zero label")
    return {"bundled_rows": len(names), "zero_label": names[0]}


def audit(path):
    t, build = pinned_trace(path)
    return {"version": build.version, "program_sha256": build.sha256,
            "workout": trace_workouts(t, build, import_pool(t.image.data)),
            "add_activity": trace_save(t, build), "catalog": catalog_check(path),
            "runtime_observed": False,
            "first_sport_classifier_identified": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipas", nargs="+")
    print(json.dumps([audit(path) for path in parser.parse_args().ipas], indent=2))
