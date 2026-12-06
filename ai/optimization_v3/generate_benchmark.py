"""Freeze independent V3 traffic for longer-history, multi-horizon optimization.

No controller, predictor, simulator output or previous final dataset enters
construction. Uses the standard library only. Trace rows are
case_id ew ns priority_request pedestrian_request, one complete second per row.
"""
from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

FAMILIES = (
    "steady_low", "ew_platoon", "ns_platoon", "alternating_platoons",
    "random_bursty", "spike_then_drop",
)
SPLITS = {
    "train": dict(role="optimization_train", seed_base=610010000, repeats=16, seconds=1800),
    "validation": dict(role="policy_validation", seed_base=710010000, repeats=6, seconds=1800),
    "final_holdout": dict(role="final_holdout", seed_base=810010000, repeats=8, seconds=1800),
}
DRAIN_SECONDS = 180


def bernoulli(rng: random.Random, probability: float) -> int:
    return int(rng.random() < probability)


def period_for(rng: random.Random, extrapolation: bool) -> int:
    # Selected final replicas examine periods outside the training/validation
    # parameter interval, without consulting any control outcome.
    if extrapolation:
        return rng.randint(40, 54) if rng.random() < 0.5 else rng.randint(211, 250)
    return rng.randint(55, 210)


def platoon_series(rng: random.Random, length: int, period: int, phase: int,
                   width: int, amplitude: int, background: float) -> list[int]:
    values = [bernoulli(rng, background) for _ in range(length)]
    start = -phase
    while start < length:
        cycle_width = max(4, width + rng.randint(-max(2, width // 6), max(2, width // 6)))
        for t in range(max(0, start), min(length, start + cycle_width)):
            values[t] = amplitude
        # Period jitter makes the trace more than one repeated fixed cycle.
        start += max(cycle_width + 5, period + rng.randint(-max(2, period // 8), max(2, period // 8)))
    return values


def alternating_series(rng: random.Random, length: int, initial_period: int,
                       phase: int, extrapolation: bool) -> tuple[list[int], list[int], dict]:
    """Joint but drifting platoons, with an independently drawn regime change.

    Some pairs are symmetric, others strongly directional. Neither flow nor
    offsets are selected using any controller's results.
    """
    background_ew, background_ns = rng.uniform(.025, .09), rng.uniform(.025, .09)
    ew = [bernoulli(rng, background_ew) for _ in range(length)]
    ns = [bernoulli(rng, background_ns) for _ in range(length)]
    target_ew, target_ns = rng.uniform(.18, .57), rng.uniform(.18, .57)
    offset_fraction = rng.uniform(.25, .75)
    direction_swap = rng.random() < .5
    change_at = rng.randint(length // 3, 2 * length // 3)
    change_enabled = rng.random() < .65
    second_period = period_for(rng, extrapolation)
    second_target_ew, second_target_ns = rng.uniform(.18, .57), rng.uniform(.18, .57)
    offset_drift = rng.uniform(.02, .07)
    start, cycle = -phase, 0
    while start < length:
        second = change_enabled and start >= change_at
        nominal = second_period if second else initial_period
        target_e = second_target_ew if second else target_ew
        target_n = second_target_ns if second else target_ns
        period = max(30, nominal + rng.randint(-max(2, nominal // 8), max(2, nominal // 8)))
        offset_fraction = max(.15, min(.85, offset_fraction + rng.uniform(-offset_drift, offset_drift)))
        offset = round(period * offset_fraction)
        for destination, target, lag in ((ew, target_e, 0), (ns, target_n, offset)):
            amplitude = rng.randint(2, 3)
            width = max(4, min(60, round(period * target / amplitude) + rng.randint(-2, 2)))
            onset = start + lag + rng.randint(-max(1, period // 30), max(1, period // 30))
            for t in range(max(0, onset), min(length, onset + width)):
                destination[t] = amplitude
        start += period
        cycle += 1
    if direction_swap:
        ew, ns = ns, ew
    return ew, ns, {
        "construction": "joint platoons with offset drift, period jitter and optional rate/period regime change",
        "initial_period": initial_period, "second_period": second_period,
        "initial_target_ew": target_ew, "initial_target_ns": target_ns,
        "second_target_ew": second_target_ew, "second_target_ns": second_target_ns,
        "background_ew": background_ew, "background_ns": background_ns,
        "offset_drift_per_cycle": offset_drift, "regime_change_enabled": change_enabled,
        "regime_change_at": change_at, "direction_swap": direction_swap,
        "generated_cycles": cycle,
    }


def burst_series(rng: random.Random, length: int, baseline: float,
                 start_probability: float, max_duration: int) -> list[int]:
    values = []
    remaining = 0
    amplitude = 0
    for _ in range(length):
        if remaining == 0 and rng.random() < start_probability:
            remaining = rng.randint(2, max_duration)
            amplitude = rng.randint(1, 3)
        if remaining:
            values.append(amplitude)
            remaining -= 1
        else:
            values.append(bernoulli(rng, baseline))
    return values


def make_main_candidate(family: str, seconds: int, seed: int,
                        extrapolation: bool) -> tuple[list[tuple[int, int, int, int]], dict]:
    rng = random.Random(seed)
    active = seconds - DRAIN_SECONDS
    params: dict[str, object] = {"parameter_extrapolation": extrapolation}
    if family == "steady_low":
        # Rates are below direction-level long-run service capacity.
        p_ew, p_ns = rng.uniform(0.15, 0.69), rng.uniform(0.15, 0.69)
        ew = [bernoulli(rng, p_ew) for _ in range(active)]
        ns = [bernoulli(rng, p_ns) for _ in range(active)]
        params.update(p_ew=p_ew, p_ns=p_ns)
    elif family in ("ew_platoon", "ns_platoon", "alternating_platoons"):
        period = period_for(rng, extrapolation)
        phase = rng.randrange(period)
        amplitude_ew, amplitude_ns = rng.randint(2, 3), rng.randint(2, 3)
        target_ew, target_ns = rng.uniform(0.18, 0.57), rng.uniform(0.18, 0.57)
        width_ew = max(5, min(60, round(period * target_ew / amplitude_ew)))
        width_ns = max(5, min(60, round(period * target_ns / amplitude_ns)))
        background = rng.uniform(0.035, 0.09)
        p_other = rng.uniform(0.15, 0.62)
        if family == "ew_platoon":
            ew = platoon_series(rng, active, period, phase, width_ew, amplitude_ew, background)
            ns = [bernoulli(rng, p_other) for _ in range(active)]
        elif family == "ns_platoon":
            ew = [bernoulli(rng, p_other) for _ in range(active)]
            ns = platoon_series(rng, active, period, phase, width_ns, amplitude_ns, background)
        else:
            ew, ns, alternating = alternating_series(rng, active, period, phase, extrapolation)
            params["alternating"] = alternating
        if family == "alternating_platoons":
            # Joint-generator cycle widths/amplitudes are drawn internally;
            # do not mislabel unused outer draws as its actual parameters.
            params.update(period=period, phase=phase, period_jitter_fraction=0.125)
        else:
            params.update(period=period, phase=phase, width_ew=width_ew, width_ns=width_ns,
                          amplitude_ew=amplitude_ew, amplitude_ns=amplitude_ns,
                          background_probability=background, p_other=p_other,
                          period_jitter_fraction=0.125)
    elif family == "random_bursty":
        baseline_ew, baseline_ns = rng.uniform(0.10, 0.28), rng.uniform(0.10, 0.28)
        burst_p_ew, burst_p_ns = rng.uniform(0.012, 0.040), rng.uniform(0.012, 0.040)
        max_duration = rng.randint(10, 14) if extrapolation else rng.randint(4, 9)
        ew = burst_series(rng, active, baseline_ew, burst_p_ew, max_duration)
        ns = burst_series(rng, active, baseline_ns, burst_p_ns, max_duration)
        params.update(baseline_ew=baseline_ew, baseline_ns=baseline_ns,
                      burst_start_p_ew=burst_p_ew, burst_start_p_ns=burst_p_ns,
                      max_burst_duration=max_duration)
    elif family == "spike_then_drop":
        p_before, p_after, p_other = rng.uniform(0.14, 0.38), rng.uniform(0.06, 0.24), rng.uniform(0.15, 0.62)
        start = rng.randint(active // 7, active // 3)
        if extrapolation:
            duration = rng.randint(8, 15) if rng.random() < 0.5 else rng.randint(61, 75)
        else:
            duration = rng.randint(16, 60)
        ew = [3 if start <= t < start + duration else bernoulli(rng, p_before if t < start else p_after)
              for t in range(active)]
        ns = [bernoulli(rng, p_other) for _ in range(active)]
        # Half the replicas spike NS instead; no direction is favored by design.
        swap_directions = bool(rng.getrandbits(1))
        if swap_directions:
            ew, ns = ns, ew
        params.update(p_before=p_before, p_after=p_after, p_other=p_other,
                      spike_start=start, spike_duration=duration,
                      swap_directions=swap_directions)
    else:
        raise ValueError(family)
    rows = [(e, n, 0, 0) for e, n in zip(ew, ns)]
    rows.extend([(0, 0, 0, 0)] * DRAIN_SECONDS)
    return rows, params


def make_main(family: str, seconds: int, seed: int,
              extrapolation: bool) -> tuple[list[tuple[int, int, int, int]], dict]:
    # This is an INPUT-ONLY acceptance rule frozen before optimization: every
    # main direction's realized full-record mean is in 0.1..0.7 vehicles/s.
    # No queue, score, phase, controller or model is evaluated here.
    for attempt in range(1000):
        # Disjoint 1001-wide blocks prevent retry seeds crossing case/split IDs.
        candidate_seed = seed * 1001 + attempt
        rows, params = make_main_candidate(family, seconds, candidate_seed, extrapolation)
        means = [sum(r[d] for r in rows) / seconds for d in (0, 1)]
        if all(0.1 <= v <= 0.7 for v in means):
            params.update(input_acceptance_attempt=attempt,
                          realized_generator_seed=candidate_seed)
            return rows, params
    raise RuntimeError(f"Could not construct in-range input for {family} seed={seed}")


def make_stress(family: str, seconds: int, seed: int) -> tuple[list[tuple[int, int, int, int]], dict]:
    rng = random.Random(seed)
    active = seconds - DRAIN_SECONDS
    p_ew, p_ns = rng.uniform(0.24, 0.42), rng.uniform(0.24, 0.42)
    request_period, request_phase = rng.randint(190, 240), rng.randint(0, 70)
    outside_period, outside_phase = rng.randint(210, 285), rng.randint(0, 160)
    outside_width = rng.randint(2, 3)
    rows = []
    for t in range(active):
        priority = pedestrian = 0
        if family == "overcapacity":
            ew = ns = 3
        else:
            ew, ns = bernoulli(rng, p_ew), bernoulli(rng, p_ns)
            if family == "priority_ped":
                event = (t + request_phase) % request_period
                cycle = (t + request_phase) // request_period
                direction = cycle % 2
                priority = (1 << direction) if event == 40 else ((1 << (2 + (1 - direction))) if event == 60 else 0)
                pedestrian = 3 if event == 110 else 0
            elif family == "out_of_domain":
                event = (t + outside_phase) % outside_period
                if event < outside_width:
                    if ((t + outside_phase) // outside_period) % 2:
                        ns = 16
                    else:
                        ew = 16
            else:
                raise ValueError(family)
        rows.append((ew, ns, priority, pedestrian))
    rows.extend([(0, 0, 0, 0)] * DRAIN_SECONDS)
    return rows, dict(p_ew=p_ew, p_ns=p_ns, request_period=request_period,
                      request_phase=request_phase, outside_period=outside_period,
                      outside_phase=outside_phase, outside_width=outside_width)


def stats(rows: list[tuple[int, int, int, int]], active: int) -> dict:
    arrivals = [sum(r[d] for r in rows) for d in (0, 1)]
    return {
        "arrivals_ew": arrivals[0], "arrivals_ns": arrivals[1],
        "mean_ew": arrivals[0] / len(rows), "mean_ns": arrivals[1] / len(rows),
        "active_mean_ew": arrivals[0] / active, "active_mean_ns": arrivals[1] / active,
        "max_ew": max(r[0] for r in rows), "max_ns": max(r[1] for r in rows),
        "priority_event_seconds": sum(r[2] != 0 for r in rows),
        "pedestrian_event_seconds": sum(r[3] != 0 for r in rows),
    }


def generate_split(out: Path, split: str) -> dict:
    spec = SPLITS[split]
    seconds, repeats, seed_base = spec["seconds"], spec["repeats"], spec["seed_base"]
    details = []
    trace = out / f"{split}_traces.txt"
    with trace.open("w", encoding="utf-8", newline="\n") as stream:
        for family_id, family in enumerate(FAMILIES):
            for replica in range(repeats):
                case_id = len(details)
                seed = seed_base + family_id * 10000 + replica * 100
                # Stable Bernoulli rates retain the same parameter interval.
                # Half of final replicas in the other families are parameter-OOD.
                extrapolation = split == "final_holdout" and replica >= repeats // 2 and family != "steady_low"
                rows, params = make_main(family, seconds, seed, extrapolation)
                for ew, ns, pr, ped in rows:
                    stream.write(f"{case_id} {ew} {ns} {pr} {ped}\n")
                details.append({"id": case_id, "name": f"{family}/replica{replica}",
                                "family": family, "replica": replica, "seed": seed,
                                "paired_group": f"{split}/{family}/{seed}",
                                "stratum": "parameter_extrapolation" if extrapolation else "in_distribution",
                                "stress": False, "parameters": params,
                                **stats(rows, seconds - DRAIN_SECONDS)})
        if split == "final_holdout":
            for stress_id, family in enumerate(("overcapacity", "priority_ped", "out_of_domain")):
                case_id = len(details)
                seed = seed_base + 900000 + stress_id * 10000
                rows, params = make_stress(family, seconds, seed)
                for ew, ns, pr, ped in rows:
                    stream.write(f"{case_id} {ew} {ns} {pr} {ped}\n")
                details.append({"id": case_id, "name": family, "family": family,
                                "replica": 0, "seed": seed,
                                "paired_group": f"{split}/{family}/{seed}",
                                "stratum": "stress", "stress": True,
                                "parameters": params, **stats(rows, seconds - DRAIN_SECONDS)})
    manifest = {
        "version": "closed_loop_optimization_v3",
        "dataset_role": spec["role"], "split": split, "seed_base": seed_base,
        "seconds_per_case": seconds, "drain_seconds": DRAIN_SECONDS,
        "main_families": list(FAMILIES), "replicas_per_main_family": repeats,
        "main_cases": len(FAMILIES) * repeats,
        "stress_cases": len(details) - len(FAMILIES) * repeats,
        "case_count": len(details), "rows": len(details) * seconds,
        "cases": [d["name"] for d in details], "case_details": details,
        "trace_file": trace.name, "trace_columns": ["case_id", "ew", "ns", "priority", "pedestrian"],
        "frozen_before_policy_evaluation": True,
        "construction_uses_model_or_scores": False,
        "relationship_to_v2": "Independent new seeds and broader parameter ranges; no previous final trajectory or score is read by this generator.",
        "input_acceptance": "Main cases only: each direction full-record realized mean 0.1..0.7 vehicles/s; acceptance never uses a controller or queue result.",
        "final_use": "No parameter, model or candidate selection may use final_holdout. Keep every case and negative outcome in final reporting.",
        "initial_baseline": "Unchanged pure-logic RTL from the project, paired with exactly the same arrivals and requests.",
        "queue_scope": "Synthetic direction-level arrivals; one served green direction can release at most two vehicles per second. Use independent unbounded observer queues and report internal overflow separately.",
    }
    manifest_path = out / f"{split}_manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return {"split": split, "trace": str(trace), "manifest": str(manifest_path),
            "cases": len(details), "rows": manifest["rows"],
            "mean_ew_range": [min(d["mean_ew"] for d in details if not d["stress"]), max(d["mean_ew"] for d in details if not d["stress"])],
            "mean_ns_range": [min(d["mean_ns"] for d in details if not d["stress"]), max(d["mean_ns"] for d in details if not d["stress"])]}


def validate(out: Path) -> dict:
    all_seeds = set()
    all_generator_seeds = set()
    total_cases = total_rows = 0
    for split in SPLITS:
        manifest = json.loads((out / f"{split}_manifest.json").read_text(encoding="utf-8"))
        details = {d["id"]: d for d in manifest["case_details"]}
        counts = {i: 0 for i in details}
        sums = {i: [0, 0] for i in details}
        last_id = -1
        for line in (out / manifest["trace_file"]).read_text().splitlines():
            case, ew, ns, priority, pedestrian = map(int, line.split())
            assert case in details and (case == last_id or case == last_id + 1)
            assert 0 <= ew <= 255 and 0 <= ns <= 255 and 0 <= priority <= 15 and 0 <= pedestrian <= 3
            if not details[case]["stress"]:
                assert ew <= 3 and ns <= 3 and priority == pedestrian == 0
            n = counts[case]
            if n >= manifest["seconds_per_case"] - DRAIN_SECONDS:
                assert (ew, ns, priority, pedestrian) == (0, 0, 0, 0)
            counts[case] += 1
            sums[case][0] += ew
            sums[case][1] += ns
            last_id = case
        for case, detail in details.items():
            assert detail["seed"] not in all_seeds
            all_seeds.add(detail["seed"])
            generator_seed = detail["parameters"].get("realized_generator_seed", detail["seed"])
            assert generator_seed not in all_generator_seeds
            all_generator_seeds.add(generator_seed)
            assert counts[case] == manifest["seconds_per_case"]
            assert sums[case] == [detail["arrivals_ew"], detail["arrivals_ns"]]
        assert sum(counts.values()) == manifest["rows"]
        total_cases += manifest["case_count"]
        total_rows += manifest["rows"]
    return {"passed": True, "case_count": total_cases, "row_count": total_rows,
            "checks": ["all case seeds and realized generator seeds distinct across splits", "all lengths and aggregate arrivals match",
                       "180-second drain in every case", "main values 0..3 and mean0.1..0.7",
                       "trace role and parameter-OOD labels retained"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent / "data")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    results = [generate_split(args.output, split) for split in SPLITS]
    report = {"generated": results, "validation": validate(args.output)}
    (args.output / "generation_summary.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
