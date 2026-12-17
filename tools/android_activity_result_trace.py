"""Recheck selected Android 5.483.0 result references offline on a pinned APKM.

Instruction positions come from a separate aligned DEX walk. This is a small
regression check for those specific sites, not a disassembler or a live trace.
"""
import argparse
import hashlib
import io
import json
import struct
import zipfile

PIN = "7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0"
DETAILS = "Lcom/whoop/core/details/network/"
EDIT = DETAILS + "model/DetailsEditComponent;"
MODEL = DETAILS + "model/CoreDetailsModel;"


def require(ok, what):
    if not ok:
        raise ValueError(what)


class Dex:
    """Resolve only the ASCII identifiers used by this trace in standard DEX tables."""

    def __init__(self, data):
        require(len(data) >= 112 and data[:4] == b"dex\n", "Expected DEX header")
        self.data = data
        self.strings, self.types, self.fields, self.methods = [
            self.table(header, size) for header, size in ((56, 4), (64, 4), (80, 8), (88, 8))
        ]

    def table(self, header, size):
        count, start = struct.unpack_from("<II", self.data, header)
        require(start + size * count <= len(self.data), "Truncated DEX table")
        return memoryview(self.data)[start:start + count * size]

    def string(self, index):
        require(0 <= index < len(self.strings) // 4, "String index out of range")
        p, = struct.unpack_from("<I", self.strings, 4 * index)
        length = 0
        for shift in range(0, 35, 7):
            require(p < len(self.data), "Truncated string length")
            value = self.data[p]
            p += 1
            length |= (value & 127) << shift
            if value < 128:
                require(length <= 512 and self.data[p+length:p+length+1] == b"\0",
                        "Expected bounded ASCII identifier")
                return self.data[p:p+length].decode("ascii")
        raise ValueError("Overlong string length")

    def typename(self, index):
        require(0 <= index < len(self.types) // 4, "Type index out of range")
        return self.string(struct.unpack_from("<I", self.types, 4 * index)[0])

    def ref(self, pc, opcode, expected):
        require(0 <= pc <= len(self.data)-4 and pc % 2 == 0 and self.data[pc] == opcode,
                f"Wrong instruction at {pc:#x}")
        index, = struct.unpack_from("<H", self.data, pc + 2)
        if opcode == 0x1A:
            actual = self.string(index)
        elif opcode in (0x1C, 0x1F):
            actual = self.typename(index)
        else:
            require(opcode in (0x54, 0x5B, 0x6E, 0x70, 0x72, 0x74, 0x76, 0x77),
                    "Unexpected reference kind")
            table = self.fields if opcode in (0x54, 0x5B) else self.methods
            require(index < len(table) // 8, "Member index out of range")
            owner, _, name = struct.unpack_from("<HHI", table, 8 * index)
            actual = self.typename(owner) + "." + self.string(name)
        require(actual == expected, f"Wrong reference at {pc:#x}")

    def constant(self, pc, register):
        require(0 <= pc <= len(self.data)-2 and self.data[pc] == 0x12 and
                self.data[pc+1] & 15 == register, f"Expected const/4 at {pc:#x}")
        nibble = self.data[pc+1] >> 4
        return nibble - 16 if nibble >= 8 else nibble


def read_apkm(path):
    with open(path, "rb") as source:
        require(hashlib.file_digest(source, "sha256").hexdigest() == PIN, "Wrong APKM hash")
        source.seek(0)
        with zipfile.ZipFile(source) as outer:
            with zipfile.ZipFile(io.BytesIO(outer.read("base.apk"))) as base:
                return tuple(Dex(base.read(name)) for name in
                             ("classes.dex", "classes2.dex", "classes6.dex"))


def audit(path):
    first, home, details = read_apkm(path)
    home.ref(0x1CFE36, 0x1A, "home-service/v1/home")
    home.ref(0x1CF602, 0x1C, "Lcom/whoop/home/domain/models/HomeBffFeedResponse;")
    home.ref(0x1A6504, 0x74, "Lcom/whoop/design/models/items/ActivityModel;.getActivityV2Id")
    home.ref(0x1A6532, 0x70, "Ly61/c1;.<init>")
    # Dalvik 35c argument words C,D,E,F = receiver, startAt, sportId, GPS.
    require(home.data[0x1A6533] >> 4 == 4, "Unexpected detected-state arity")
    packed = home.data[0x1A6537]
    placeholder = home.constant(0x1A652E, packed & 15)
    gps = home.constant(0x1A6530, packed >> 4)
    require((placeholder, gps) == (-1, 0), "Different detected-state constants")

    first.ref(0x487316, 0x70, DETAILS + "api/CardioDetailsGetRequest;.<init>")
    details.ref(0x1D376A, 0x1A, "core-details-bff/v1/cardio-details")
    details.ref(0x1D3782, 0x1A, "activityId")
    details.ref(0x4BC8A6, 0x1C, MODEL)
    for site in (0x4BC274, 0x4BC2FC):
        details.ref(site, 0x72, DETAILS + "api/CoreDetailsApi;.fetchCardioDetailsComponents")
    details.ref(0x1D6BAE, 0x1A, "detailsEditComponents")
    details.ref(0x1D9B38, 0x1A, "activityTypeInternalName")
    details.ref(0x1D7F08, 0x54, MODEL + ".detailsEditComponents")
    details.ref(0x1DA118, 0x54, EDIT + ".activityTypeInternalName")
    first.ref(0x4C5DE4, 0x1A, "Success(data=")
    first.ref(0x4C5E8C, 0x1A, "Updating(data=")
    details.ref(0x4BCA00, 0x6E, "Loo0/a$a$a;.getData")
    details.ref(0x4BCA3A, 0x6E, "Loo0/a$a$b;.getData")
    for site, value in ((0x4BCA20, 0), (0x4BCA5A, 1)):
        details.ref(site - 22, 0x1F, MODEL)
        details.ref(site, 0x77, "Lky0/e;.d")
        count = details.data[site+1]
        start, = struct.unpack_from("<H", details.data, site + 4)
        require(count == 7 and details.constant(site - 2, start + count - 1) == value,
                "Success/updating argument mismatch")
    details.ref(0x4BDC64, 0x1A, ", isUpdating=")
    details.ref(0x4BA8DC, 0x1A, ", isStaleFromCache=")
    first.ref(0x4C9FC6, 0x6E, MODEL + ".getDetailsEditComponents")
    for site in (0x4C9FCE, 0x4CA2C0, 0x4CA322):
        first.ref(site, 0x6E, EDIT + ".getActivityTypeInternalName")
    first.ref(0x4CA050, 0x76, "Loy0/d$b;.<init>")
    details.ref(0x50A5F0, 0x5B, "Loy0/d$b;.k")
    details.ref(0x50A496, 0x1A, ", activityName=")
    first.ref(0x4CA2C8, 0x1A, "activity")
    first.ref(0x4CA338, 0x76, "Loy0/d$d;.<init>")
    details.ref(0x50B0C0, 0x1A, "NavigateToEditActivityScreen(startDate=")
    return {"version": "5.483.0", "apkm_sha256": PIN, "tile_sport_id": placeholder,
            "details_label_field": "detailsEditComponents.activityTypeInternalName",
            "result_states": ["Success", "Updating"], "generic_edit_comparison": "activity",
            "runtime_observed": False, "automatic_sport_assignment_verified": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apkm")
    print(json.dumps(audit(parser.parse_args().apkm), indent=2))
