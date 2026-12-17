"""Local, read-only WHOOP 5.83.0 activity asset and Mach-O seed census.
No model execution, weights, raw strings, executable bytes or account data exported.
"""
import argparse
import hashlib
import json
import plistlib
import re
import struct
import zipfile
from pathlib import PurePosixPath

MAIN = 'Payload/Whoop.app/Whoop'
INFO = 'Payload/Whoop.app/Info.plist'
BUNDLE = 'Payload/Whoop.app/MotionTracking_V2DetectionCoreML.bundle/'
SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
MODELS = ('ActivityClassifier', 'ActivityClassifierEnterprise', 'RepDetector', 'RepDetectorEnterprise')
LABELS = ('squat', 'push press', 'shoulder press', 'military press', 'deadlift', 'bench press', 'curl', 'walking', 'running', 'cycling', 'rowing', 'elliptical', 'swimming')
TERMS = ('ActivityClassifier', 'RepDetector', 'MotionTracking', 'saveWADActivity', 'autoActivityRecs', 'startGhostActivity', 'RawDataPacketRev21', 'predictionFromFeatures', 'MLMultiArray', 'MLModel', 'centroids', 'class_names', 'zscore')
SECTIONS = {'__cstring', '__const', '__swift5_reflstr', '__swift5_typeref', '__objc_methname', '__objc_classname'}
MAX_JSON = 512 * 1024


def read_small(z, name):
    info = z.getinfo(name)
    if info.file_size > MAX_JSON:
        raise ValueError('metadata size bound exceeded')
    with z.open(info) as f:
        data = f.read(MAX_JSON + 1)
    if len(data) != info.file_size:
        raise ValueError('metadata length mismatch')
    return data


def class_map(value):
    if isinstance(value, list) and all(isinstance(v, str) and v for v in value):
        return value
    if isinstance(value, dict) and value:
        if all(k.isascii() and k.isdecimal() and isinstance(v, str) and v for k, v in value.items()):
            return list(value.values())
        if all(type(v) is int and v >= 0 for v in value.values()) and len(set(value.values())) == len(value):
            return list(value)
        if len(value) == 1 and next(iter(value)) in ('class_names', 'classNames', 'classes', 'labels'):
            return class_map(next(iter(value.values())))
    return None


def label_summary(value):
    labels = class_map(value)
    if labels is None:
        return {'schema': 'unsupported', 'label_count': None}
    def normalize(s):
        return ' '.join(re.sub(r'[^a-z0-9]+', ' ', re.sub(r'([a-z])([A-Z])', r'\1 \2', s).lower()).split())
    names = [normalize(s) for s in labels]
    return {'schema': 'recognized', 'label_count': len(labels), 'unique_labels': len(set(labels)),
            'concept_hits': {term: sum(' '+term+' ' in ' '+n+' ' for n in names) for term in LABELS}}


def schema_summary(value):
    models = value if isinstance(value, list) else [value]
    out = []
    for model in models[:16]:
        if not isinstance(model, dict):
            continue
        row = {}
        for field in ('inputSchema', 'outputSchema'):
            features = model.get(field)
            if not isinstance(features, list):
                row[field] = None
                continue
            found = []
            for f in features[:64]:
                if not isinstance(f, dict):
                    continue
                entry = {}
                for key in ('name', 'type', 'dataType'):
                    v = f.get(key)
                    if isinstance(v, str) and re.fullmatch(r'[A-Za-z_][A-Za-z0-9_. -]{0,95}', v):
                        entry[key] = v
                shape = f.get('shape')
                if isinstance(shape, str) and re.fullmatch(r'\[\s*-?\d+(?:\s*,\s*-?\d+)*\s*\]', shape):
                    shape = json.loads(shape)
                if isinstance(shape, list) and len(shape) <= 16 and all(type(v) is int and -1 <= v <= 10**8 for v in shape):
                    entry['shape'] = shape
                found.append(entry)
            row[field] = found
        out.append(row)
    return out


def macho_seeds(binary):
    if len(binary) < 32 or struct.unpack_from('<II', binary) != (0xfeedfacf, 0x0100000c):
        raise ValueError('expected little-endian ARM64 Mach-O')
    ncmd, size = struct.unpack_from('<II', binary, 16)
    if ncmd > 4096 or 32 + size > len(binary):
        raise ValueError('invalid Mach-O command table')
    pos, result = 32, []
    for _ in range(ncmd):
        if pos + 8 > 32 + size:
            raise ValueError('truncated load command')
        cmd, length = struct.unpack_from('<II', binary, pos)
        if length < 8 or pos + length > 32 + size:
            raise ValueError('invalid load command length')
        if cmd == 0x19:
            if length < 72:
                raise ValueError('truncated segment')
            vm, vs, fo, fs = struct.unpack_from('<QQQQ', binary, pos + 24)
            count = struct.unpack_from('<I', binary, pos + 64)[0]
            if 72 + 80 * count > length or fo + fs > len(binary):
                raise ValueError('invalid segment bounds')
            for j in range(count):
                at = pos + 72 + 80*j
                name = binary[at:at+16].split(b'\0')[0].decode('ascii', 'replace')
                if name not in SECTIONS:
                    continue
                va, sz, off = struct.unpack_from('<QQI', binary, at + 32)
                if off < fo or off + sz > fo + fs or va < vm or va + sz > vm + vs:
                    raise ValueError('invalid selected section bounds')
                for term in TERMS:
                    token = term.encode('ascii')
                    start, hits = off, []
                    while len(hits) < 12:
                        found = binary.find(token, start, off + sz)
                        if found < 0:
                            break
                        hits.append({'file_offset': hex(found), 'vm_address': hex(va + found - off)})
                        start = found + len(token)
                    if hits:
                        result.append({'section': name, 'term': term, 'hits': hits,
                                       'capped': binary.find(token, start, off + sz) >= 0})
        pos += length
    if pos != 32 + size:
        raise ValueError('load command size mismatch')
    return result


def audit(z):
    members = z.namelist()
    if len(members) > 20000 or len(set(members)) != len(members):
        raise ValueError('unexpected or duplicate IPA members')
    version = plistlib.loads(read_small(z, INFO)).get('CFBundleShortVersionString')
    if version != '5.83.0' or z.getinfo(MAIN).file_size != 218610240:
        raise ValueError('unexpected IPA version or main executable size')
    with z.open(MAIN) as f:
        binary = f.read(218610241)
    if len(binary) != 218610240 or hashlib.sha256(binary).hexdigest() != SHA:
        raise ValueError('main executable SHA256 mismatch')
    files = set(members)
    models, auxiliary = {}, {}
    for name in MODELS:
        prefix = BUNDLE + name + '.mlmodelc/'
        model = {'present': any(p.startswith(prefix) for p in files), 'metadata': {}}
        for p in sorted(files):
            if p.startswith(prefix) and PurePosixPath(p).name in ('metadata.json', 'model-description.json'):
                model['metadata'][p[len(prefix):]] = schema_summary(json.loads(read_small(z, p)))
        weight = prefix + 'weights/weight.bin'
        model['weight_bytes'] = z.getinfo(weight).file_size if weight in files else None
        models[name] = model
    for name in ('ActivityClassifier.class_names.json', 'RepDetector.class_names.json', 'ActivityClassifier.centroids.bin', 'ActivityClassifier.centroid_class.bin', 'RepDetector.zscore.json'):
        p = BUNDLE + name
        if p not in files:
            auxiliary[name] = {'present': False}
            continue
        row = {'present': True, 'bytes': z.getinfo(p).file_size}
        if name.endswith('class_names.json'):
            row.update(label_summary(json.loads(read_small(z, p))))
        elif name.endswith('zscore.json'):
            value = json.loads(read_small(z, p))
            row['schema'] = type(value).__name__
            row['top_level_items'] = len(value) if isinstance(value, (list, dict)) else None
        auxiliary[name] = row
    return {'version': version, 'main_sha256': SHA, 'models': models, 'auxiliary': auxiliary,
            'string_seeds': macho_seeds(binary), 'caller_status': 'not_established',
            'note': 'String seeds are not executable cross-references; model metadata is not evidence of runtime use.'}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('ipa')
    args = p.parse_args()
    with zipfile.ZipFile(args.ipa) as z:
        print(json.dumps(audit(z), indent=2))


if __name__ == '__main__':
    main()
