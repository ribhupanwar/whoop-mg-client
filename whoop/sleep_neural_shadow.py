"""Research-only four-stage TCN for independently labeled wearable epochs.

Input schema: subject,night,epoch_unix,reference_stage,baseline_stage,
hr,rmssd,motion,band_asleep_fraction,resp_rate,breath_rmssd,pulse_amplitude_cv.
Features must be generated from actual measured, quality-qualified beats and
motion; no forward-filled IBI as beat events. Missing feature cells are blank.
Reference labels must be independently aligned (PSG preferred); baseline is
the existing STRAP stage, never the training target unless independently scored.
No dataset download, raw DREAMT parser, synthetic labels or production promotion.
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import random
from collections import defaultdict
from pathlib import Path

STAGES = ("awake", "light", "deep", "rem")
FEATURES = ("hr", "rmssd", "motion", "band_asleep_fraction", "resp_rate",
            "breath_rmssd", "pulse_amplitude_cv")
LENGTH = 256
SCHEMA = "strap-wearable-epoch-tcn-v1"


def read_epochs(path):
    grouped = defaultdict(list)
    seen = set()
    with open(path, newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        required = {"subject", "night", "epoch_unix", "reference_stage",
                    "baseline_stage", *FEATURES}
        if not required.issubset(reader.fieldnames or []):
            raise ValueError("missing epoch CSV fields")
        for row in reader:
            subject, night = row["subject"].strip(), row["night"].strip()
            ts = int(row["epoch_unix"])
            if not subject or not night or ts < 0 or (subject, ts) in seen:
                raise ValueError("invalid identity or duplicate epoch")
            seen.add((subject, ts))
            reference = row["reference_stage"].strip().lower()
            baseline = row["baseline_stage"].strip().lower()
            if reference not in (*STAGES, "") or baseline not in (*STAGES, ""):
                raise ValueError("unknown stage label; use blank for unclassified")
            values = []
            for key in FEATURES:
                raw = row[key].strip()
                if not raw:
                    values.append(None)
                    continue
                v = float(raw)
                if not math.isfinite(v) or v < 0:
                    raise ValueError("invalid physiological feature")
                if key == "hr" and not 35 <= v <= 220:
                    raise ValueError("HR outside qualified range")
                if key == "band_asleep_fraction" and v > 1:
                    raise ValueError("invalid band asleep fraction")
                values.append(v)
            grouped[(subject, night)].append((ts, reference, baseline, values))
    if not grouped:
        raise ValueError("no epochs")
    for key, rows in grouped.items():
        rows.sort(key=lambda r: r[0])
        if rows[-1][0] - rows[0][0] >= 86400:
            raise ValueError("night exceeds 24 hours")
        if any((b[0] - a[0]) % 30 for a, b in zip(rows, rows[1:])):
            raise ValueError("nonaligned 30-second epoch grid")
    previous_end = {}
    for (subject, _), rows in sorted(grouped.items(), key=lambda item: item[1][0][0]):
        if rows[0][0] < previous_end.get(subject, -30) + 30:
            raise ValueError("overlapping nights")
        previous_end[subject] = rows[-1][0]
    return grouped


def split_subjects(grouped, seed):
    subjects = sorted({key[0] for key in grouped})
    if len(subjects) < 8:
        raise ValueError("at least eight independent subjects required for this research split")
    random.Random(seed).shuffle(subjects)
    count = max(2, round(len(subjects) * .15))
    train, val, test = subjects[:-2*count], subjects[-2*count:-count], subjects[-count:]
    return tuple(set(s) for s in (train, val, test))


def measured_runs(rows):
    run = []
    for row in rows:
        if run and (row[0] != run[-1][0] + 30 or row[3][0] is None):
            yield run
            run = []
        if row[3][0] is not None:
            run.append(row)
    if run:
        yield run


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("csv", type=Path)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--reference", choices=["psg", "paired-wearable"], required=True)
    p.add_argument("--epochs", type=int, default=40)
    p.add_argument("--batch-size", type=int, default=8)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--coreml", action="store_true", help="attempt conversion of the trained model")
    args = p.parse_args()
    if args.epochs < 1 or args.batch_size < 1:
        raise ValueError("positive epochs and batch size required")
    import numpy as np
    import torch
    from torch import nn
    from torch.utils.data import DataLoader, TensorDataset
    from sklearn.metrics import accuracy_score, cohen_kappa_score, confusion_matrix, f1_score

    random.seed(args.seed)
    np.random.seed(args.seed)
    torch.manual_seed(args.seed)
    if torch.cuda.is_available():
        torch.cuda.manual_seed_all(args.seed)
    grouped = read_epochs(args.csv)
    train, validation, test = split_subjects(grouped, args.seed)
    partitions = [{key: rows for key, rows in grouped.items() if key[0] in subjects}
                  for subjects in (train, validation, test)]
    columns = [[row[3][i] for rows in partitions[0].values() for row in rows
                if row[3][0] is not None and row[3][i] is not None]
               for i in range(len(FEATURES))]
    centers = np.array([np.mean(c) if c else 0 for c in columns], dtype=np.float32)
    scales = np.array([max(float(np.std(c)), 1e-6) if c else 1 for c in columns], dtype=np.float32)
    available = np.array([bool(c) for c in columns], dtype=bool)

    def tensorize(nights):
        xs, masks, targets, baselines = [], [], [], []
        for key, rows in sorted(nights.items()):
            for run in measured_runs(rows):
                for start in range(0, len(run), LENGTH):
                    chunk = run[start:start + LENGTH]
                    x = np.zeros((2 * len(FEATURES), LENGTH), np.float32)
                    mask = np.zeros((1, LENGTH), np.float32)
                    y = np.full(LENGTH, -100, np.int64)
                    base = np.full(LENGTH, -100, np.int64)
                    for t, (_, ref, old, values) in enumerate(chunk):
                        mask[0, t] = 1
                        for j, v in enumerate(values):
                            if v is not None and available[j]:
                                x[j, t] = np.clip((v-centers[j])/scales[j], -5, 5)
                                x[j+len(FEATURES), t] = 1
                        if ref:
                            y[t] = STAGES.index(ref)
                        if old:
                            base[t] = STAGES.index(old)
                    if np.any(y >= 0):
                        xs.append(x); masks.append(mask); targets.append(y); baselines.append(base)
        if not xs:
            raise ValueError("partition has no qualified labeled epochs")
        return TensorDataset(*(torch.from_numpy(np.stack(a)) for a in (xs, masks, targets, baselines)))

    datasets = [tensorize(part) for part in partitions]
    loaders = [DataLoader(ds, batch_size=args.batch_size, shuffle=(i == 0))
               for i, ds in enumerate(datasets)]
    counts = np.bincount(datasets[0].tensors[2].numpy().ravel().clip(min=0)[
        datasets[0].tensors[2].numpy().ravel() >= 0], minlength=4)
    if np.any(counts == 0):
        raise ValueError("all four stages required in training")

    class Block(nn.Module):
        def __init__(self, dilation):
            super().__init__()
            self.dw = nn.Conv1d(64, 64, 3, dilation=dilation, padding=dilation, groups=64)
            self.pw = nn.Conv1d(64, 64, 1)
            self.drop = nn.Dropout(.15)

        def forward(self, x, mask):
            return (x + self.drop(torch.relu(self.pw(self.dw(x))))) * mask

    class Model(nn.Module):
        def __init__(self):
            super().__init__()
            self.stem = nn.Conv1d(2 * len(FEATURES), 64, 1)
            self.blocks = nn.ModuleList(Block(d) for d in (1, 2, 4, 8, 16, 32))
            self.head = nn.Conv1d(64, 4, 1)

        def forward(self, x, mask):
            h = torch.relu(self.stem(x * mask)) * mask
            for block in self.blocks:
                h = block(h, mask)
            return self.head(h) * mask

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    model = Model().to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=1e-3, weight_decay=.01)
    weights = torch.tensor(np.sqrt(counts.sum() / (4 * counts)), dtype=torch.float32, device=device)
    loss_fn = nn.CrossEntropyLoss(weight=weights, ignore_index=-100)
    amp = device.type == "cuda"
    scaler = torch.amp.GradScaler("cuda", enabled=amp)

    def metrics(y, predicted):
        return {"epochs": int(len(y)),
                "accuracy": float(accuracy_score(y, predicted)),
                "macro_f1": float(f1_score(y, predicted, labels=[0,1,2,3], average="macro", zero_division=0)),
                "per_stage_f1": f1_score(y, predicted, labels=[0,1,2,3], average=None, zero_division=0).tolist(),
                "kappa": float(cohen_kappa_score(y, predicted)) if len(set(y) | set(predicted)) > 1 else None,
                "confusion": confusion_matrix(y, predicted, labels=[0,1,2,3]).tolist()}

    @torch.no_grad()
    def evaluate(loader):
        model.eval()
        truth, pred, old = [], [], []
        for x, mask, y, base in loader:
            logits = model(x.to(device), mask.to(device)).argmax(1).cpu().numpy()
            valid = y.numpy() >= 0
            truth.extend(y.numpy()[valid].tolist())
            pred.extend(logits[valid].tolist())
            old.extend(base.numpy()[valid].tolist())
        y, pred, old = map(np.asarray, (truth, pred, old))
        paired = old >= 0
        return {"all_qualified": metrics(y, pred),
                "matched_baseline": metrics(y[paired], old[paired]) if paired.any() else None,
                "matched_candidate": metrics(y[paired], pred[paired]) if paired.any() else None}

    args.out.mkdir(parents=True, exist_ok=True)
    best = -1.0
    checkpoint = args.out / "best.pt"
    metadata = {"schema": SCHEMA, "reference": args.reference, "features": list(FEATURES),
                "stages": list(STAGES), "length": LENGTH, "centers": centers.tolist(),
                "scales": scales.tolist(), "available": available.tolist(),
                "seed": args.seed, "torch": torch.__version__,
                "participants": [sorted(s) for s in (train, validation, test)],
                "shadow_only": True}
    for epoch in range(args.epochs):
        model.train()
        for x, mask, y, _ in loaders[0]:
            x, mask, y = x.to(device), mask.to(device), y.to(device)
            opt.zero_grad(set_to_none=True)
            with torch.autocast(device_type=device.type, dtype=torch.float16, enabled=amp):
                loss = loss_fn(model(x, mask), y)
            if not torch.isfinite(loss):
                raise RuntimeError("nonfinite training loss")
            scaler.scale(loss).backward()
            scaler.unscale_(opt)
            nn.utils.clip_grad_norm_(model.parameters(), 1)
            scaler.step(opt)
            scaler.update()
        val = evaluate(loaders[1])
        score = val["all_qualified"]["macro_f1"]
        print(f"epoch {epoch+1}: validation macro-F1 {score:.4f}")
        if score > best:
            best = score
            torch.save(model.state_dict(), checkpoint)
    model.load_state_dict(torch.load(checkpoint, map_location=device, weights_only=True))
    result = evaluate(loaders[2])
    metadata["validation_macro_f1"] = best
    metadata["test"] = result
    metadata["reference_epoch_counts"] = [
        sum(bool(r[1]) for rows in part.values() for r in rows) for part in partitions]
    (args.out / "manifest.json").write_text(json.dumps(metadata, indent=2, allow_nan=False))
    print(json.dumps(result, indent=2, allow_nan=False))
    if args.coreml:
        import coremltools as ct
        model.eval().cpu()
        example = (torch.zeros(1, 2*len(FEATURES), LENGTH), torch.ones(1, 1, LENGTH))
        trace = torch.jit.trace(model, example)
        converted = ct.convert(trace, inputs=[
            ct.TensorType(name="features", shape=example[0].shape),
            ct.TensorType(name="epoch_mask", shape=example[1].shape)],
            outputs=[ct.TensorType(name="stage_logits")], compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.iOS16)
        converted.save(str(args.out / "StrapSleepShadow.mlpackage"))
        print("Research model exported; conversion/inference parity still requires validation.")


if __name__ == "__main__":
    main()
