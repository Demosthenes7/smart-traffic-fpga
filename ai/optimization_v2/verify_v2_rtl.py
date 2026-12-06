"""Verify all four real RTL arms against the independent event simulator.

Only NumPy and the standard library are required. Both the predictor reference
and PressurePolicy are reused from the delivered training/search sources.
CSV forecasts are checked as RAW arm inputs, including warmup: persistence and
mean8 values can change while ready=0, although no core may accept them then.
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

import numpy as np

from traffic_sim import Controller, load_control_traces, predict_sequence
from search_control import PressurePolicy

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parents[1]
ARM_NAMES = ["original_pure_logic", "pressure_mlp", "pressure_current_flow", "pressure_mean8"]


def baseline_sequences(flows: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Mirror TB staging registers, distinct from accepted core predictions."""
    current = np.zeros((len(flows), 2), dtype=np.int64)
    mean8 = np.zeros_like(current)
    history = np.zeros((8, 2), dtype=np.int64)
    last_current = np.zeros(2, dtype=np.int64)
    last_mean = np.zeros(2, dtype=np.int64)
    for index, flow in enumerate(flows):
        if np.any(flow > 15):
            # The actual RTL clears history, but holds staging/output numbers.
            history.fill(0)
        else:
            history[:-1] = history[1:]
            history[-1] = flow
            last_current = flow * 16
            last_mean = history.sum(axis=0) * 2
        current[index] = last_current
        mean8[index] = last_mean
    return current, mean8


def verify(input_path: Path, model_path: Path, parameters: list[int], trace_path: Path,
           metrics_path: Path, max_mismatches: int = 30) -> dict:
    cases = load_control_traces(input_path)
    model = json.loads(model_path.read_text(encoding="utf-8-sig"))
    policy = PressurePolicy(parameters)
    mismatches, mismatch_count, row_count, field_checks = [], 0, 0, 0
    simulated_metrics = {}

    def mismatch(detail: dict) -> None:
        nonlocal mismatch_count
        mismatch_count += 1
        if len(mismatches) < max_mismatches:
            mismatches.append(detail)

    with trace_path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        exhausted = False
        for case, rows in cases.items():
            mlp, ready = predict_sequence(rows[:, :2], model)
            current, mean8 = baseline_sequences(rows[:, :2])
            forecast = [np.zeros_like(mlp), mlp, current, mean8]
            controllers = [Controller(ai_enabled=side != 0, mode=0, policy=None if side == 0 else policy)
                           for side in range(4)]
            for index, arrivals in enumerate(rows):
                for side, controller in enumerate(controllers):
                    expected = controller.step(arrivals, forecast[side][index], bool(ready[index]) and side != 0)
                    try:
                        raw = next(reader)
                    except StopIteration:
                        if not exhausted:
                            mismatch({"field": "trace_EOF", "scenario": case, "second": index + 1, "side": side})
                        exhausted = True
                        continue
                    row_count += 1
                    try:
                        actual = {key: int(value) for key, value in raw.items()}
                    except (ValueError, TypeError) as exc:
                        mismatch({"field": "malformed_trace_row", "row": row_count, "reason": str(exc)})
                        continue
                    expected.update(scenario=case, side=side)
                    for field, value in expected.items():
                        field_checks += 1
                        if actual.get(field) != value:
                            mismatch({"scenario": case, "second": index + 1, "side": side, "field": field,
                                      "rtl": actual.get(field), "software": value})
            for side, controller in enumerate(controllers):
                simulated_metrics[case, side] = controller.metrics()
        extra_rows = sum(1 for _ in reader)
        if extra_rows:
            mismatch({"field": "extra_trace_rows", "rtl": extra_rows, "software": 0})

    metric_rows, seen = 0, set()
    with metrics_path.open(encoding="utf-8-sig", newline="") as stream:
        for raw in csv.DictReader(stream):
            actual = {key: int(value) for key, value in raw.items()}
            key = actual["scenario"], actual["side"]
            metric_rows += 1
            if key in seen or key not in simulated_metrics:
                mismatch({"field": "invalid_or_duplicate_metric_key", "key": key})
                continue
            seen.add(key)
            for field, value in simulated_metrics[key].items():
                field_checks += 1
                if actual.get(field) != value:
                    mismatch({"scenario": key[0], "side": key[1], "field": field,
                              "rtl": actual.get(field), "software": value})
            field_checks += 1
            if actual["safety_errors"] != 0:
                mismatch({"scenario": key[0], "side": key[1], "field": "safety_errors", "rtl": actual["safety_errors"], "software": 0})
    missing = sorted(set(simulated_metrics) - seen)
    if missing:
        mismatch({"field": "missing_metric_cases", "keys": missing})
    expected_rows = sum(len(rows) * 4 for rows in cases.values())
    if row_count != expected_rows:
        mismatch({"field": "trace_row_count", "rtl": row_count, "software": expected_rows})
    return {
        "passed": mismatch_count == 0,
        "input": str(input_path.resolve()), "model": str(model_path.resolve()),
        "trace": str(trace_path.resolve()), "metrics": str(metrics_path.resolve()),
        "parameters": parameters,
        "parameters_order": ["base_delta", "own_queue_q4", "other_queue_q4", "own_forecast", "other_forecast"],
        "formula": "clip(base+delta+((A*ownq-B*oppq+C*predownQ4-D*predoppQ4+8)>>4),15,45)",
        "arms": dict(enumerate(ARM_NAMES)), "scenarios": len(cases),
        "logical_seconds": sum(len(rows) for rows in cases.values()),
        "trace_rows": row_count, "metrics_rows": metric_rows, "field_checks": field_checks,
        "mismatch_count": mismatch_count, "mismatches": mismatches,
        "checked": ["case/side/second/input masks", "stage/phase/service/countdown/green/ped_green",
                    "internal and unsaturated queue", "raw arm Q4 forecasts and common ready qualification",
                    "cumulative departures", "queue area/max/overflow/arrivals/final queue",
                    "prediction pulse count and ready seconds", "zero safety_errors"],
        "not_reconstructed": "Per-clock safety_checks count is not an independent case count; RTL monitor result is checked via safety_errors=0.",
        "scope": "Independent event-simulator replay of actual RTL CSV; no additional EDA invocation",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, default=ROOT / "baseline_v1/model/model.json")
    parser.add_argument("--parameters", type=int, nargs=5, default=[-5, 16, 16, 8, 8])
    parser.add_argument("--input", type=Path, default=ROOT / "data/precheck_traces.txt")
    parser.add_argument("--trace", type=Path, default=Path("D:/EDA-work/traffic_smart/logs/ai_v2_precheck_trace.csv"))
    parser.add_argument("--metrics", type=Path, default=Path("D:/EDA-work/traffic_smart/logs/ai_v2_precheck_metrics.csv"))
    parser.add_argument("--output", type=Path)
    parser.add_argument("--max-mismatches", type=int, default=30)
    args = parser.parse_args()
    result = verify(args.input, args.model, args.parameters, args.trace, args.metrics, args.max_mismatches)
    output = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(output, encoding="utf-8")
    print(output, end="")
    raise SystemExit(0 if result["passed"] else 1)


if __name__ == "__main__":
    main()
