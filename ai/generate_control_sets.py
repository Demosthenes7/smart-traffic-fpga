"""Freeze reproducible policy-validation and final-holdout traffic before use.

Uses only the Python standard library. Existing train.py control data are not
modified. The new files are deterministic: no scores or model outputs enter
their construction.
"""
from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

VALIDATION_SEED = 2026120611
FINAL_SEED = 2026120697
CASE_NAMES = ["steady_low", "ew_platoon", "ns_platoon", "alternating_platoons",
              "random_bursty", "spike_then_drop", "overload", "priority_pedestrian", "out_of_domain"]


def bernoulli(rng: random.Random, probability: float) -> int:
    return int(rng.random() < probability)


def make_case(case: int, seconds: int, seed: int, drain: int) -> tuple[list[tuple[int, int, int, int]], dict]:
    rng = random.Random(seed)
    p_ew, p_ns = rng.uniform(0.25, 0.40), rng.uniform(0.25, 0.40)
    period = rng.randint(82, 123)
    phase = rng.randrange(period)
    width = rng.randint(9, 15)
    amplitude = rng.choice((2, 3))
    other_probability = rng.uniform(0.18, 0.29)
    burst_p_ew, burst_p_ns = rng.uniform(0.19, 0.28), rng.uniform(0.19, 0.28)
    spike_start = rng.randint(160, 250)
    spike_width = rng.randint(25, 39)
    request_period = rng.randint(195, 235)
    request_phase = rng.randint(0, 25)
    outside_period = rng.randint(210, 285)
    outside_phase = rng.randrange(outside_period)
    outside_width = rng.randint(2, 3)
    params = {
        "case_seed": seed, "p_ew": p_ew, "p_ns": p_ns,
        "platoon_period": period, "platoon_phase": phase, "platoon_width": width,
        "platoon_amplitude": amplitude, "other_probability": other_probability,
        "burst_p_ew": burst_p_ew, "burst_p_ns": burst_p_ns,
        "spike_start": spike_start, "spike_width": spike_width,
        "request_period": request_period, "request_phase": request_phase,
        "outside_period": outside_period, "outside_phase": outside_phase, "outside_width": outside_width,
    }
    output = []
    for t in range(seconds):
        priority = pedestrian = 0
        if case == 0:
            ew, ns = bernoulli(rng, p_ew), bernoulli(rng, p_ns)
        elif case == 1:
            ew = amplitude if (t + phase) % period < width else 0
            ns = bernoulli(rng, other_probability)
        elif case == 2:
            ew = bernoulli(rng, other_probability)
            ns = amplitude if (t + phase) % period < width else 0
        elif case == 3:
            ew = amplitude if (t + phase) % period < width else 0
            ns = amplitude if (t + phase + period // 2) % period < width else 0
        elif case == 4:
            ew = bernoulli(rng, burst_p_ew) + bernoulli(rng, burst_p_ew)
            ns = bernoulli(rng, burst_p_ns) + bernoulli(rng, burst_p_ns)
        elif case == 5:
            ew = 3 if spike_start <= t < spike_start + spike_width else bernoulli(rng, 0.08)
            ns = bernoulli(rng, other_probability)
        elif case == 6:
            ew = ns = 3
        elif case == 7:
            ew, ns = bernoulli(rng, p_ew), bernoulli(rng, p_ns)
            request_time = (t + request_phase) % request_period
            priority = 1 if request_time == 40 else (4 if request_time == 60 else 0)
            pedestrian = 3 if request_time == 110 else 0
        elif case == 8:
            ew = 16 if (t + outside_phase) % outside_period < outside_width else bernoulli(rng, 0.20)
            ns = bernoulli(rng, other_probability)
        else:
            raise ValueError(case)
        if t >= seconds - drain:
            ew = ns = priority = pedestrian = 0
        output.append((ew, ns, priority, pedestrian))
    return output, params


def generate(out_dir: Path, role: str, seed: int, seconds: int, case_count: int) -> dict:
    drain = 180
    prefix = "policy_validation" if role == "policy_validation" else "final_control"
    trace_path = out_dir / f"{prefix}_traces.txt"
    manifest_path = out_dir / f"{prefix}_manifest.json"
    metadata = []
    with trace_path.open("w", encoding="utf-8", newline="\n") as stream:
        for case in range(case_count):
            rows, parameters = make_case(case, seconds, seed + case * 1009, drain)
            for ew, ns, priority, pedestrian in rows:
                stream.write(f"{case} {ew} {ns} {priority} {pedestrian}\n")
            metadata.append({"id": case, "name": CASE_NAMES[case], "parameters": parameters,
                             "arrivals_ew": sum(row[0] for row in rows), "arrivals_ns": sum(row[1] for row in rows)})
    manifest = {
        "dataset_role": role, "seed": seed, "seconds_per_case": seconds,
        "drain_seconds": drain, "cases": CASE_NAMES[:case_count], "case_details": metadata,
        "rows": seconds * case_count,
        "frozen_before_policy_evaluation": True,
        "construction_uses_model_or_scores": False,
        "selection": "Only policy_validation may select PREDICTION_MODE; final_holdout evaluates only the selected mode, once.",
        "relationship_to_initial": "Independent seeds, independently drawn periods/phases/probabilities. Initial train.py control set is retained unchanged.",
        "queue_model": "Synthetic direction-level arrival tokens; 2 vehicles served per green second; final180 seconds contain zero arrivals and requests.",
        "overload": "case6 intentionally exceeds service capacity; all cases and negative outcomes remain reported",
        "trace_file": trace_path.name,
    }
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return {"role": role, "trace": str(trace_path), "manifest": str(manifest_path), "rows": manifest["rows"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent / "data")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    results = [generate(args.output, "policy_validation", VALIDATION_SEED, 900, 6),
               generate(args.output, "final_holdout", FINAL_SEED, 1800, 9)]
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
