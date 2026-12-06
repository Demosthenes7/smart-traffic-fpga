"""GPU search of long-history, four-horizon MLPs; never reads final holdout.

48 FP/PTQ candidates: 6 architectures x 2 losses x 4 seeds, plus QAT of the
best two forecast candidates per architecture. Forecast error only creates
candidates; a separate closed-loop train/validation search must select control.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import platform
import time
from pathlib import Path

import numpy as np

from model_math import HORIZONS, generic_fixed_predict, quantize_parameters

ROOT = Path(__file__).resolve().parent
ARCHITECTURES = ((16, 32), (32, 64), (64, 128), (128, 128), (64, 256), (128, 256))
SEEDS = (11, 29, 47, 83)
LOSSES = ("mae", "huber")
MAX_HISTORY = 128


def atomic_json(path: Path, value: dict) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def read_split(data: Path, split: str) -> tuple[list[dict], dict]:
    """Read only optimization train or validation; final is intentionally unsupported."""
    if split not in ("train", "validation"):
        raise ValueError("Training code must not read final_holdout")
    manifest = json.loads((data / f"{split}_manifest.json").read_text(encoding="utf-8-sig"))
    expected_role = "optimization_train" if split == "train" else "policy_validation"
    if manifest["dataset_role"] != expected_role:
        raise ValueError("Unexpected split role")
    values = np.loadtxt(data / f"{split}_traces.txt", dtype=np.int64, ndmin=2)
    if values.shape != (manifest["rows"], 5):
        raise ValueError("Trace shape differs from frozen manifest")
    traces = []
    seconds, drain = int(manifest["seconds_per_case"]), int(manifest["drain_seconds"])
    offset = 0
    for detail in manifest["case_details"]:
        block = values[offset:offset + seconds]
        offset += seconds
        if detail.get("stress") or not np.all(block[:, 0] == detail["id"]):
            raise ValueError("Only contiguous main training/validation cases are allowed")
        maximum_input=int(manifest.get("maximum_input",3))
        if maximum_input>15 or np.any(block[:, 1:3] < 0) or np.any(block[:, 1:3] > maximum_input):
            raise ValueError("Training/validation counts exceed the declared supported input domain")
        if np.any(block[-drain:, 1:] != 0):
            raise ValueError("Expected excluded zero-arrival drain")
        if np.any(block[:, 3:] != 0):
            raise ValueError("Forecast training expects request-free main cases")
        if tuple(block[:, 1:3].sum(axis=0)) != (detail["arrivals_ew"], detail["arrivals_ns"]):
            raise ValueError("Arrival totals differ from manifest")
        traces.append({"id": int(detail["id"]), "family": detail["family"], "seed": int(detail["seed"]),
                       "arrivals": block[:, 1:3].astype(np.uint8), "active_seconds": seconds - drain})
    if offset != len(values):
        raise ValueError("Unmapped trace rows")
    return traces, manifest


def supervised(traces: list[dict]) -> dict:
    """Common anchors make different input-history architectures comparable."""
    xs, ys, cases, families = [], [], [], []
    for trace in traces:
        active = trace["active_seconds"]
        # A valid anchor t includes history through t and labels t+1..t+64.
        anchors = np.arange(MAX_HISTORY - 1, active - max(HORIZONS), dtype=np.int64)
        if not len(anchors):
            raise ValueError("Active trajectory is too short for all histories/horizons")
        for direction in (0, 1):
            values = trace["arrivals"][:active, direction]
            windows = np.lib.stride_tricks.sliding_window_view(values, MAX_HISTORY)
            x = windows[anchors - (MAX_HISTORY - 1)]
            prefix = np.concatenate((np.zeros(1, dtype=np.int64), values.cumsum(dtype=np.int64)))
            y = np.stack([(prefix[anchors + 1 + h] - prefix[anchors + 1]) / float(h) for h in HORIZONS], axis=1)
            xs.append(x)
            ys.append(y)
            cases.extend([trace["id"]] * len(anchors))
            families.extend([trace["family"]] * len(anchors))
    return {"x": np.concatenate(xs).astype(np.uint8), "y": np.concatenate(ys).astype(np.float32),
            "case": np.asarray(cases, dtype=np.int32), "family": np.asarray(families)}


def model_contract(inputs: int, hidden: int) -> dict:
    return {"inputs": inputs, "hidden": hidden, "outputs": 4, "horizons": list(HORIZONS),
            "weight_bits": 12, "activation_bits": 12, "fraction_bits": 8,
            "prediction_frac_bits": 4, "input_divisor": 4, "output_divisor": 4,
            "history_oldest_first": True,
            "rounding": "floor(value+0.5), half ties toward positive infinity",
            "parameter_words": hidden * (inputs + 1) + 4 * (hidden + 1)}


def parameters(model, inputs: int, hidden: int) -> dict:
    return {**{name: tensor.detach().cpu().numpy().tolist() for name, tensor in (
        ("w1", model.fc1.weight), ("b1", model.fc1.bias),
        ("w2", model.fc2.weight), ("b2", model.fc2.bias))},
        "contract": model_contract(inputs, hidden)}


def gpu_qparams(torch, p: dict, device: str):
    return tuple(torch.as_tensor(q, dtype=torch.float64, device=device) for q in quantize_parameters(p))


def gpu_q8(torch, raw_features, qparams):
    """FP64 represents every integer product/sum exactly for these dimensions."""
    w1, b1, w2, b2 = qparams
    activation = torch.floor(raw_features.to(dtype=torch.float64) * 64.0 + .5).clamp(0, 4095)
    hidden = torch.floor((activation @ w1.T + b1 * 256.0 + 128.0) / 256.0).clamp(0, 4095)
    return torch.floor((hidden @ w2.T + b2 * 256.0 + 128.0) / 256.0).clamp(0, 4095)


def fixed_validation(torch, p: dict, raw_x, target, batch: int) -> dict:
    qparams = gpu_qparams(torch, p, str(raw_x.device))
    error_sum = torch.zeros(4, dtype=torch.float64, device=raw_x.device)
    square_sum = torch.zeros_like(error_sum)
    with torch.no_grad():
        for start in range(0, len(raw_x), batch):
            out_q8 = gpu_q8(torch, raw_x[start:start + batch], qparams)
            q4 = torch.floor((out_q8 + 2.0) / 4.0).clamp(0, 255)
            error = q4 / 16.0 - target[start:start + batch].to(dtype=torch.float64)
            error_sum += error.abs().sum(dim=0)
            square_sum += error.square().sum(dim=0)
    maes = (error_sum / len(raw_x)).cpu().tolist()
    rmses = (square_sum / len(raw_x)).sqrt().cpu().tolist()
    return {"mean_mae": sum(maes) / 4, "samples": len(raw_x),
            "by_horizon": {str(h): {"mae": mae, "rmse": rmse} for h, mae, rmse in zip(HORIZONS, maes, rmses)}}


def cpu_gpu_audit(torch, device: str) -> dict:
    rng = np.random.default_rng(2026120641)
    checked = 0
    for inputs, hidden in ARCHITECTURES:
        # Include large, negative and exact half-step parameter values.
        p = {"w1": rng.uniform(-8, 8, (hidden, inputs)).tolist(),
             "b1": rng.uniform(-8, 8, hidden).tolist(),
             "w2": rng.uniform(-8, 8, (4, hidden)).tolist(),
             "b2": [0.5 / 256, -0.5 / 256, 2047.5 / 256, -2048.5 / 256],
             "contract": model_contract(inputs, hidden)}
        x = np.vstack((rng.integers(0, 16, (32, inputs)), np.zeros((1, inputs)), np.full((1, inputs), 3), np.full((1, inputs), 15)))
        real, expected, _ = generic_fixed_predict(x, p)
        with torch.no_grad():
            q8 = gpu_q8(torch, torch.as_tensor(x, device=device), gpu_qparams(torch, p, device))
            got = torch.floor((q8 + 2.0) / 4.0).clamp(0, 255).to(dtype=torch.int64).cpu().numpy()
            got_q8 = q8.to(dtype=torch.int64).cpu().numpy()
        if not np.array_equal(got, expected) or not np.array_equal(got_q8, (real * 64).astype(np.int64)):
            raise RuntimeError(f"FP64 GPU fixed arithmetic differs from CPU integer reference: {inputs}/{hidden}")
        checked += len(x) * 4
    return {"passed": True, "output_values_checked": checked,
            "architectures_checked": len(ARCHITECTURES),
            "reference": "independent NumPy int64 per-layer sums; compared Q8 and Q4 values",
            "fp64_exactness": "All integer partial sums are far below 2^53; no TF32 or FP32 arithmetic is used for fixed validation."}


def forecast_cache(torch, p: dict, traces: list[dict], path: Path,
                   device: str, batch: int) -> dict:
    inputs = int(p["contract"]["inputs"])
    qparams = gpu_qparams(torch, p, device)
    arrays = {}
    total_values = 0
    with torch.no_grad():
        for trace in traces:
            seq = trace["arrivals"]
            prediction = np.zeros((len(seq), 2, 4), dtype=np.uint8)
            ready = np.zeros(len(seq), dtype=np.bool_)
            for direction in (0, 1):
                windows = np.lib.stride_tricks.sliding_window_view(seq[:, direction], inputs)
                for start in range(0, len(windows), batch):
                    # A copied contiguous batch avoids negative/non-writeable NumPy strides.
                    raw = torch.as_tensor(np.array(windows[start:start + batch], copy=True), device=device)
                    out_q8 = gpu_q8(torch, raw, qparams)
                    q4 = torch.floor((out_q8 + 2.0) / 4.0).clamp(0, 255).to(dtype=torch.uint8).cpu().numpy()
                    at = inputs - 1 + start
                    prediction[at:at + len(q4), direction, :] = q4
                    total_values += int(q4.size)
            ready[inputs - 1:] = True
            arrays[f"case_{trace['id']}"] = prediction
            arrays[f"ready_{trace['id']}"] = ready
    temp = path.with_name(path.stem + ".tmp.npz")
    np.savez_compressed(temp, **arrays)
    temp.replace(path)
    return {"cases": len(traces), "q4_output_values": total_values,
            "includes_drain": True, "includes_cold_start": True,
            "cold_invalid_frames": inputs - 1, "bytes": path.stat().st_size}


def export_candidate(torch, model, p: dict, folder: Path, result: dict,
                     train_traces: list[dict], validation_traces: list[dict],
                     device: str, batch: int) -> dict:
    folder.mkdir(parents=True, exist_ok=True)
    export_start = time.perf_counter()
    atomic_json(folder / "model.json", p)
    torch.save({"state_dict": {k: v.detach().cpu() for k, v in model.state_dict().items()},
                "contract": p["contract"], "result": result}, folder / "checkpoint.pt")
    caches = {
        "train": forecast_cache(torch, p, train_traces, folder / "forecast_train.npz", device, batch),
        "validation": forecast_cache(torch, p, validation_traces, folder / "forecast_validation.npz", device, batch),
    }
    result = {**result, "directory": str(folder), "cache": caches,
              "export_seconds": time.perf_counter() - export_start}
    atomic_json(folder / "candidate_result.json", result)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", type=Path, default=ROOT / "data")
    parser.add_argument("--output", type=Path, default=ROOT / "model_training")
    parser.add_argument("--steps", type=int, default=3000)
    parser.add_argument("--qat-steps", type=int, default=500)
    parser.add_argument("--batch-size", type=int, default=4096)
    parser.add_argument("--validation-batch", type=int, default=65536)
    parser.add_argument("--device", default="cuda")
    parser.add_argument("--architectures",default="16:32,32:64,64:128,128:128,64:256,128:256")
    parser.add_argument("--seeds",default="11,29,47,83")
    parser.add_argument("--losses",default="mae,huber")
    args = parser.parse_args()
    architectures=tuple(tuple(map(int,item.split(':'))) for item in args.architectures.split(','))
    seeds=tuple(map(int,args.seeds.split(',')))
    losses=tuple(args.losses.split(','))
    if any(a not in ARCHITECTURES for a in architectures) or any(loss not in LOSSES for loss in losses):
        raise ValueError('Unsupported architecture or loss selection')
    if args.steps < 300 or args.steps % 300 or args.qat_steps < 100 or args.qat_steps % 100:
        raise ValueError("PTQ steps must be a positive multiple of300; QAT a positive multiple of100")
    os.environ.setdefault("CUBLAS_WORKSPACE_CONFIG", ":4096:8")
    import torch
    from torch import nn
    if args.device.startswith("cuda") and not torch.cuda.is_available():
        raise RuntimeError("CUDA requested but unavailable; choose --device cpu explicitly for diagnostics")
    device = args.device
    torch.set_num_threads(4)
    torch.set_float32_matmul_precision("highest")
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    args.output.mkdir(parents=True, exist_ok=True)
    started = time.perf_counter()
    env = {"python": platform.python_version(), "numpy": np.__version__, "torch": torch.__version__,
           "device": device, "gpu": torch.cuda.get_device_name(device) if device.startswith("cuda") else None,
           "gpu_reported_memory_bytes": torch.cuda.get_device_properties(device).total_memory if device.startswith("cuda") else None,
           "matmul_precision": "FP32 training, FP64 integer-equivalent fixed validation", "tf32": False}
    print("ENVIRONMENT " + json.dumps(env), flush=True)
    audit = cpu_gpu_audit(torch, device)
    print("CPU_GPU_FIXED_AUDIT " + json.dumps(audit), flush=True)
    train_traces, train_manifest = read_split(args.data, "train")
    val_traces, val_manifest = read_split(args.data, "validation")
    if set(t["seed"] for t in train_traces) & set(t["seed"] for t in val_traces):
        raise ValueError("Training/validation trajectory seeds overlap")
    train = supervised(train_traces)
    val = supervised(val_traces)
    data_info = {"train_cases": len(train_traces), "validation_cases": len(val_traces),
                 "train_windows": len(train["x"]), "validation_windows": len(val["x"]),
                 "common_history_anchor": MAX_HISTORY,
                 "label_horizons": list(HORIZONS), "excluded_each_case_drain_seconds": train_manifest["drain_seconds"],
                 "normalization_input_and_target_divisor": 4,
                 "no_window_crosses_trajectory_or_split": True,
                 "cache_scope": "complete original train/validation trajectories, including drain and cold start",
                 "final_holdout_read": False}
    atomic_json(args.output / "data_manifest.json", data_info)
    raw_train = torch.as_tensor(train["x"], dtype=torch.float32, device=device)
    target_train = torch.as_tensor(train["y"] / 4.0, device=device)
    raw_val = torch.as_tensor(val["x"], device=device)
    target_val = torch.as_tensor(val["y"], device=device)
    atomic_json(args.output / "training_config.json", {"architectures": list(architectures), "seeds": list(seeds),
                "losses": list(losses), "steps": args.steps, "qat_steps": args.qat_steps,
                "batch_size": args.batch_size, "validation_batch": args.validation_batch,
                "optimizer": "AdamW", "learning_rate": .001, "weight_decay": .0001,
                "huber_definition": "SmoothL1Loss(beta=0.1) on normalized target (=Huber/delta)",
                "qat_candidates_per_architecture": 2, "environment": env,
                "forecast_selection": "mean of four physical-unit Q4 validation MAEs; not a closed-loop controller selection"})

    class MLP(nn.Module):
        def __init__(self, inputs: int, hidden: int):
            super().__init__()
            self.fc1 = nn.Linear(inputs, hidden)
            self.fc2 = nn.Linear(hidden, 4)
            self.qat = False
            nn.init.normal_(self.fc2.weight, mean=0.0, std=.02)
            nn.init.constant_(self.fc2.bias, .1)

        @staticmethod
        def fq(value, signed: bool):
            low, high = (-2048, 2047) if signed else (0, 4095)
            q = torch.floor(value * 256.0 + .5).clamp(low, high) / 256.0
            return value + (q - value).detach()

        def forward(self, normalized):
            if not self.qat:
                return self.fc2(torch.relu(self.fc1(normalized))).clamp(0, 4095.0 / 256.0)
            normalized = self.fq(normalized, False)
            hidden = self.fq(torch.relu(nn.functional.linear(normalized, self.fq(self.fc1.weight, True), self.fq(self.fc1.bias, True))), False)
            return self.fq(nn.functional.linear(hidden, self.fq(self.fc2.weight, True), self.fq(self.fc2.bias, True)), False)

    epoch_log = (args.output / "training_epochs.jsonl").open("w", encoding="utf-8", buffering=1)
    ptq_results, qat_results = [], []

    def emit(record: dict) -> None:
        epoch_log.write(json.dumps(record) + "\n")
        print(json.dumps(record), flush=True)

    def train_candidate(inputs: int, hidden: int, loss_name: str, seed: int,
                        source: dict | None = None) -> tuple[dict, MLP]:
        torch.manual_seed(seed)
        np.random.seed(seed)
        model = MLP(inputs, hidden).to(device)
        stage = "QAT" if source is not None else "PTQ"
        name = f"n{inputs}_h{hidden}_{loss_name}_s{seed}" + ("_qat" if source is not None else "")
        if source is not None:
            checkpoint = torch.load(Path(source["directory"]) / "checkpoint.pt", map_location=device, weights_only=False)
            model.load_state_dict(checkpoint["state_dict"])
            model.qat = True
        optimizer = torch.optim.AdamW(model.parameters(), lr=.001, weight_decay=.0001)
        x = (raw_train[:, -inputs:] / 4.0).contiguous()
        xv = raw_val[:, -inputs:]
        iterations = args.qat_steps if source is not None else args.steps
        interval = 100 if source is not None else 300
        best_mae, best_state, best_validation, best_step = float("inf"), None, None, None
        t0 = time.perf_counter()
        for step in range(1, iterations + 1):
            index = torch.randint(len(x), (args.batch_size,), device=device)
            prediction = model(x[index])
            if loss_name == "mae":
                loss = nn.functional.l1_loss(prediction, target_train[index])
            else:
                loss = nn.functional.smooth_l1_loss(prediction, target_train[index], beta=.1)
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            optimizer.step()
            if step % interval == 0:
                p = parameters(model, inputs, hidden)
                validation = fixed_validation(torch, p, xv, target_val, args.validation_batch)
                if not np.isfinite(validation["mean_mae"]):
                    raise RuntimeError(f"Non-finite validation in {name}")
                if validation["mean_mae"] < best_mae:
                    best_mae = validation["mean_mae"]
                    best_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}
                    best_validation = validation
                    best_step = step
                emit({"event": "validation", "candidate": name, "stage": stage,
                      "step": step, "normalized_batch_loss": float(loss.item()),
                      "validation_q4": validation, "best_mean_mae": best_mae,
                      "elapsed_seconds": time.perf_counter() - t0})
        model.load_state_dict(best_state)
        result = {"name": name, "inputs": inputs, "hidden": hidden, "outputs": 4,
                  "horizons": list(HORIZONS), "loss": loss_name, "seed": seed, "stage": stage,
                  "steps": iterations, "best_step": best_step, "validation_q4": best_validation,
                  "training_and_validation_seconds": time.perf_counter() - t0,
                  "source_candidate": source["name"] if source else None}
        if source is not None:
            result["source_ptq_validation_mae"] = source["validation_q4"]["mean_mae"]
            result["improves_source_forecast_mae"] = best_mae < result["source_ptq_validation_mae"]
        result = export_candidate(torch, model, parameters(model, inputs, hidden),
                                  args.output / "candidates" / name, result,
                                  train_traces, val_traces, device, args.validation_batch)
        emit({"event": "candidate_complete", **result})
        return result, model

    def save_progress(complete: bool) -> None:
        candidates = ptq_results + qat_results
        atomic_json(args.output / "training_results.json", {
            "complete": complete, "environment": env, "data": data_info,
            "cpu_gpu_fixed_audit": audit, "ptq_candidate_count": len(ptq_results),
            "qat_candidate_count": len(qat_results), "ptq_candidates": ptq_results,
            "qat_candidates": qat_results, "candidates": candidates,
            "best_forecast_candidate": min(candidates, key=lambda row: row["validation_q4"]["mean_mae"])["name"] if candidates else None,
            "elapsed_seconds": time.perf_counter() - started,
            "elapsed_scope": "data construction, all training/validation, cache export and candidate serialization",
            "controller_selected": False,
            "selection_note": "Forecast MAE ranks candidates only. Closed-loop train/validation queue evaluation must select the deployed model and control; final_holdout is never read here.",
            "final_holdout_read": False,
        })

    for inputs, hidden in architectures:
        architecture_candidates = []
        for loss_name in losses:
            for seed in seeds:
                result, model = train_candidate(inputs, hidden, loss_name, seed)
                ptq_results.append(result)
                architecture_candidates.append(result)
                save_progress(False)
                del model
        # QAT candidates remain independent even when their MAE is worse;
        # closed-loop selection can prefer a different error profile.
        for source in sorted(architecture_candidates, key=lambda row: row["validation_q4"]["mean_mae"])[:2]:
            result, model = train_candidate(inputs, hidden, source["loss"], source["seed"], source)
            qat_results.append(result)
            save_progress(False)
            del model
    save_progress(True)
    epoch_log.close()
    all_results = ptq_results + qat_results
    with (args.output / "candidates.csv").open("w", encoding="utf-8", newline="") as stream:
        fields = ["name", "inputs", "hidden", "loss", "seed", "stage", "best_step", "mean_mae", "mae8", "mae16", "mae32", "mae64", "training_and_validation_seconds", "export_seconds"]
        writer = csv.DictWriter(stream, fieldnames=fields)
        writer.writeheader()
        for row in all_results:
            writer.writerow({**{key: row[key] for key in fields if key in row},
                             "mean_mae": row["validation_q4"]["mean_mae"],
                             **{f"mae{h}": row["validation_q4"]["by_horizon"][str(h)]["mae"] for h in HORIZONS}})
    print("V3_TRAINING_COMPLETE " + json.dumps({"ptq_candidates": len(ptq_results), "qat_candidates": len(qat_results),
                                                "seconds": time.perf_counter() - started,
                                                "output": str(args.output)}), flush=True)


if __name__ == "__main__":
    main()
