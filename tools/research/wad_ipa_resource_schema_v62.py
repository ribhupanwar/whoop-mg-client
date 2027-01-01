"""Bounded inspection of two known WHOOP 5.83.0 bundled resources.

Read only. No extraction, model inference, networking, or CSV data values in report.
The executable hash binds the reference main binary, not every byte of the IPA.
"""
import argparse
import collections
import csv
import hashlib
import io
import json
import math
import re
import unittest
import zipfile

MAIN = "Payload/Whoop.app/Whoop"
SHA = "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e"
SIZES = {MAIN: 218610240, "Payload/Whoop.app/sports.json": 3194,
         "Payload/Whoop.app/workout-rawhr.csv": 111112}
AUTO = [[0,"Running","Running"],[1,"Cycling","Cycling"],[16,"Baseball","Baseball"],[17,"Basketball","Basketball"],[18,"Rowing","Rowing"],[20,"Field Hockey","Field Hockey"],[21,"Football","Football"],[22,"Golf","Golf"],[24,"Ice Hockey","Ice Hockey"],[25,"Lacrosse","Lacrosse"],[27,"Rugby","Rugby"],[29,"Skiing","Skiing"],[30,"Soccer","Soccer"],[32,"Squash","Squash"],[33,"Swimming","Swimming"],[34,"Tennis","Tennis"],[35,"Track & Field","Track & Field"],[36,"Volleyball","Volleyball"],[38,"Wrestling","Wrestling"],[39,"Boxing","Boxing"],[42,"Dance","Dance"],[44,"Yoga","Yoga"],[45,"Weightlifting","Weightlifting"],[47,"Cross Country Skiing","Cross Country Skiing"],[48,"Functional Fitness","Functional Fitness"],[51,"Gymnastics","Gymnastics"],[52,"Hiking","Hiking/Rucking"],[55,"Kayaking","Kayaking"],[56,"Martial Arts","Martial Arts"],[57,"Mountain Biking","Mountain Biking"],[59,"Powerlifting","Powerlifting"],[60,"Rock Climbing","Rock Climbing"],[63,"Walking","Walking"],[64,"Surfing","Surfing"],[65,"Elliptical","Elliptical"],[66,"Stairmaster","Stairmaster"],[82,"Ultimate Frisbee","Ultimate"],[83,"Climber","Climber"],[84,"Jumping Rope","Jumping Rope"],[89,"Commuting","Commuting"],[96,"HIIT","HIIT"],[97,"Spin","Spin"],[98,"Jiu Jitsu","Jiu Jitsu"],[101,"Pickleball","Pickleball"],[106,"Paddle Tennis","Paddle Tennis"]]
ID_KEYS = {"id", "sportid", "activityid", "sport_id", "activity_id", "rawvalue"}
NAME_KEYS = {"name", "sportname", "sport_name", "activityname", "activity_name",
             "title", "label", "displayname", "display_name"}
HINT = re.compile(r"auto.?detect|auto.?classif|predict|confidence|threshold|probabil|model.?class|model.?index|class.?index|prior|feature|weight|coefficient", re.I)
KEY = re.compile(r"[A-Za-z_][A-Za-z0-9_ .-]{0,79}\Z")


def norm(value):
    return re.sub(r"[^a-z0-9]", "", value.lower())


def int_id(value):
    if type(value) is int and -1 <= value <= 100000:
        return value
    if isinstance(value, str) and re.fullmatch(r"-?\d{1,6}", value):
        number = int(value)
        if -1 <= number <= 100000:
            return number
    return None


def safe_key(key):
    return key if KEY.fullmatch(key) else "[other-key]"


def inspect_sports(raw):
    # Refuse duplicate keys, nonstandard constants and excessive structure.
    def obj(pairs):
        result = {}
        for k, v in pairs:
            if k in result:
                raise ValueError("duplicate JSON key")
            result[k] = v
        return result

    def reject(_):
        raise ValueError("nonstandard JSON number")

    root = json.loads(raw, object_pairs_hook=obj, parse_constant=reject)
    keys, hints, pairs, shape = collections.Counter(), collections.Counter(), set(), collections.Counter()
    nodes = 0

    def walk(value, depth=0):
        nonlocal nodes
        nodes += 1
        if depth > 12 or nodes > 8192:
            raise ValueError("JSON structure bound")
        shape[type(value).__name__] += 1
        if isinstance(value, dict):
            id_values, name_values = set(), set()
            for k, v in value.items():
                key = safe_key(k)
                keys[key] += 1
                if HINT.search(k):
                    hints[key] += 1
                if k.lower() in ID_KEYS and int_id(v) is not None:
                    id_values.add(int_id(v))
                if k.lower() in NAME_KEYS and isinstance(v, str):
                    name_values.add(norm(v))
                # Numeric-key to string maps, or string-key to integer maps:
                # count as candidates only, never inferred model indices.
                if int_id(k) is not None and isinstance(v, str):
                    pairs.add((int_id(k), norm(v)))
                if int_id(v) is not None and isinstance(k, str):
                    pairs.add((int_id(v), norm(k)))
                walk(v, depth+1)
            if len(id_values) == len(name_values) == 1:
                pairs.add((next(iter(id_values)), next(iter(name_values))))
        elif isinstance(value, list):
            for v in value:
                walk(v, depth+1)

    walk(root)
    matches = [i for i, a, b in AUTO if (i, norm(a)) in pairs or (i, norm(b)) in pairs]
    return {"root_type": type(root).__name__,
            "root_size": len(root) if isinstance(root, (dict, list)) else None,
            "value_type_counts": dict(shape), "field_name_counts": dict(keys),
            "classifier_named_field_candidates": dict(hints),
            "candidate_id_name_pairs": len(pairs),
            "public_automatic_id_name_matches": len(matches),
            "matched_public_ids": matches,
            "scope": "Syntactic ID/name candidates, not model output order or proof of automatic classification."}


def inspect_csv(raw):
    rows = csv.reader(io.StringIO(raw.decode("utf-8-sig"), newline=""))
    widths = collections.Counter()
    numeric, nonempty = collections.Counter(), collections.Counter()
    header_tokens = []
    n = 0
    for row in rows:
        n += 1
        if n > 100000 or len(row) > 128:
            raise ValueError("CSV structure bound")
        widths[len(row)] += 1
        if n == 1:
            # Only these semantically relevant header aliases may be emitted.
            allowed = {"timestamp", "time", "epoch", "unix", "hr", "heartrate",
                       "heart_rate", "bpm", "sport", "sportid", "sport_id",
                       "activity", "activitytype", "activity_type",
                       "accelx", "accely", "accelz", "gyro_x", "gyro_y", "gyro_z",
                       "x", "y", "z", "strain", "duration", "label", "sample"}
            header_tokens = [{"index": j, "token": v.strip().lower()}
                             for j, v in enumerate(row) if v.strip().lower() in allowed]
        for j, v in enumerate(row):
            if not v.strip():
                continue
            nonempty[j] += 1
            try:
                if math.isfinite(float(v)):
                    numeric[j] += 1
            except ValueError:
                pass
    return {"rows_including_possible_header": n, "row_width_counts": dict(widths),
            "first_row_known_header_tokens": header_tokens,
            "nonempty_cells_by_column": dict(nonempty),
            "finite_numeric_cells_by_column": dict(numeric),
            "scope": "Shape and field hints only; no sample values, ownership, or classifier provenance inferred."}


def member(z, name):
    infos = [i for i in z.infolist() if i.filename == name]
    if len(infos) != 1 or infos[0].file_size != SIZES[name]:
        raise ValueError("missing, duplicated or unexpected-sized reference member")
    return infos[0]


def audit(path):
    with zipfile.ZipFile(path, "r") as z:
        if len(z.infolist()) != 6753:
            raise ValueError("unexpected IPA entry count")
        h = hashlib.sha256()
        total = 0
        with z.open(member(z, MAIN)) as f:
            while True:
                chunk = f.read(1024*1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > SIZES[MAIN]:
                    raise ValueError("main binary bound")
                h.update(chunk)
        if total != SIZES[MAIN] or h.hexdigest() != SHA:
            raise ValueError("main executable hash mismatch")
        sports, hr = (z.read(member(z, name)) for name in list(SIZES)[1:])
        return {"format": "STRAP_WAD_RESOURCE_SCHEMA_V62", "main_sha256": h.hexdigest(),
                "sports_json": {"sha256": hashlib.sha256(sports).hexdigest(),
                                "bytes": len(sports), **inspect_sports(sports)},
                "workout_rawhr_csv": {"sha256": hashlib.sha256(hr).hexdigest(),
                                     "bytes": len(hr), **inspect_csv(hr)}}


class Tests(unittest.TestCase):
    def test_rows(self):
        x = inspect_sports(b'[{"sportId":0,"name":"Running","autoClassify":true},{"id":"65","label":"Elliptical"}]')
        self.assertEqual(x["matched_public_ids"], [0, 65])
        self.assertEqual(x["classifier_named_field_candidates"], {"autoClassify": 1})

    def test_map(self):
        self.assertEqual(inspect_sports(b'{"1":"Cycling","Spin":97}')["matched_public_ids"], [1, 97])

    def test_wrong_identity(self):
        self.assertEqual(inspect_sports(b'[{"sportId":1,"name":"Running"}]')["public_automatic_id_name_matches"], 0)

    def test_duplicate_key(self):
        with self.assertRaises(ValueError):
            inspect_sports(b'{"id":0,"id":1}')

    def test_csv_aggregate(self):
        x = inspect_csv(b'timestamp,hr\n123,80\n124,81\n')
        self.assertEqual(x["rows_including_possible_header"], 3)
        self.assertEqual(x["row_width_counts"], {2: 3})
        self.assertEqual(x["finite_numeric_cells_by_column"], {0: 2, 1: 2})
        self.assertNotIn("123", json.dumps(x))

    def test_size_guard(self):
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            z.writestr(MAIN, b"wrong")
        with zipfile.ZipFile(b) as z:
            with self.assertRaises(ValueError):
                member(z, MAIN)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", nargs="?")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Tests))
        raise SystemExit(0 if result.wasSuccessful() else 1)
    if not args.ipa:
        parser.error("IPA path required")
    print(json.dumps(audit(args.ipa), indent=2, sort_keys=True))
