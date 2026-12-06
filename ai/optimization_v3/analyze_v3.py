"""Analyze five-arm results with explicit reference-versus-RTL evidence labels.

Only finalized metrics are accepted: every manifest case needs exactly sides
0..4. Main cases, stress cases and same-policy predictor ablations are distinct.
The default analysis does not import NumPy or plotting libraries.
Default inputs and evidence are the event-model reference. Actual ModelSim
metrics require explicit --evidence-kind actual_rtl.
"""
from __future__ import annotations

import argparse
import csv
import json
import random
from pathlib import Path
from typing import Iterable

SIDES = {
    0: "legacy_logic", 1: "v3_large_mlp_policy", 2: "v3_policy_current_flow", 3: "v3_policy_ma8", 4: "v2_frozen_model_policy",
}
LABELS = {
    0: "原纯逻辑", 1: "V3大模型＋多跨度策略", 2: "同V3策略＋当前流量", 3: "同V3策略＋8秒均值", 4: "旧V2模型与冻结策略",
}
COMPARISONS = {
    "mlp_vs_legacy": (0, 1),
    "mlp_vs_current": (2, 1),
    "mlp_vs_ma8": (3, 1),
    "mlp_vs_v2": (4, 1),
}
TOTAL_FIELDS = (
    "arrivals", "departures", "queue_area", "overflow", "safety_checks", "safety_errors",
    "arrivals_ew", "arrivals_ns", "departures_ew", "departures_ns",
    "queue_area_ew", "queue_area_ns", "overflow_ew", "overflow_ns",
    "final_queue_ew", "final_queue_ns",
)
MAX_FIELDS = ("maxq", "maxq_ew", "maxq_ns")
REQUIRED = ("scenario", "side", "seconds") + TOTAL_FIELDS + MAX_FIELDS
BOOTSTRAP_SEED = 2026120663
EVIDENCE_KINDS = ("event_model_reference", "actual_rtl")


def evidence_metadata(kind: str) -> dict:
    if kind not in EVIDENCE_KINDS:
        raise ValueError("Unknown evidence kind: " + str(kind))
    return {"evidence_kind": kind,
            "source": ("independent frozen event-model reference; not a full ModelSim RTL or board run"
                       if kind == "event_model_reference" else
                       "actual ModelSim RTL metrics explicitly supplied by the caller; scope is the supplied manifest and rows"),
            "actual_rtl_run_claimed": kind == "actual_rtl"}


def percent(reference: int | float, treatment: int | float) -> float | None:
    """Positive is improved; a zero reference with positive cost is undefined."""
    if reference == 0:
        return 0.0 if treatment == 0 else None
    return 100.0 * (reference - treatment) / reference


def average(values: Iterable[float | None]) -> float | None:
    items = list(values)
    if not items or any(v is None for v in items):
        return None
    return sum(items) / len(items)


def quantile(values: list[float], probability: float) -> float | None:
    if not values:
        return None
    values = sorted(values)
    at = (len(values) - 1) * probability
    low = int(at)
    high = min(low + 1, len(values) - 1)
    return values[low] + (values[high] - values[low]) * (at - low)


def read_metrics(path: Path) -> list[dict[str, int]]:
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        missing = set(REQUIRED) - set(reader.fieldnames or ())
        if missing:
            raise ValueError(f"Metrics missing columns: {sorted(missing)}")
        rows = []
        for number, raw in enumerate(reader, 2):
            try:
                rows.append({key: int(value) for key, value in raw.items()})
            except (TypeError, ValueError) as error:
                raise ValueError(f"Malformed or incomplete metrics row {number}") from error
    if not rows:
        raise ValueError("No completed metrics rows")
    return rows


def validate_rows(rows: list[dict[str, int]], manifest: dict) -> list[dict]:
    details = {int(row["id"]): row for row in manifest["case_details"]}
    if len(details) != len(manifest["case_details"]):
        raise ValueError("Duplicate manifest case ID")
    if len({row["seed"] for row in details.values()}) != len(details):
        raise ValueError("Paired bootstrap needs distinct case seeds")
    grouped: dict[int, dict[int, dict]] = {}
    for source in rows:
        row = dict(source)
        case, side = row["scenario"], row["side"]
        if case not in details or side not in SIDES:
            raise ValueError(f"Unknown case/side: {case}/{side}")
        if side in grouped.setdefault(case, {}):
            raise ValueError(f"Duplicate case/side: {case}/{side}")
        if any(row[key] < 0 for key in REQUIRED if key not in ("scenario", "side")):
            raise ValueError(f"Negative metric in case/side {case}/{side}")
        if row["seconds"] != manifest["seconds_per_case"]:
            raise ValueError(f"Wrong or partial duration in case/side {case}/{side}")
        if row["safety_errors"]:
            raise ValueError(f"Safety failure in case/side {case}/{side}")
        for direction in ("ew", "ns"):
            if row[f"arrivals_{direction}"] != row[f"departures_{direction}"] + row[f"final_queue_{direction}"]:
                raise ValueError(f"Vehicle conservation failed in {case}/{side}/{direction}")
            expected = details[case].get(f"arrivals_{direction}")
            if expected is not None and row[f"arrivals_{direction}"] != expected:
                raise ValueError(f"Input differs from frozen manifest in {case}/{side}/{direction}")
        for total, a, b in (
            ("arrivals", "arrivals_ew", "arrivals_ns"),
            ("departures", "departures_ew", "departures_ns"),
            ("queue_area", "queue_area_ew", "queue_area_ns"),
            ("overflow", "overflow_ew", "overflow_ns"),
        ):
            if row[total] != row[a] + row[b]:
                raise ValueError(f"Directional sum mismatch: {case}/{side}/{total}")
        if row["maxq"] != max(row["maxq_ew"], row["maxq_ns"]):
            raise ValueError(f"maxq must be maximum directional peak: {case}/{side}")
        grouped[case][side] = row
    if set(grouped) != set(details):
        raise ValueError(f"Missing manifest cases: {sorted(set(details) - set(grouped))}")
    cases = []
    for case in sorted(details):
        arms = grouped[case]
        if set(arms) != set(SIDES):
            raise ValueError(f"Incomplete five-arm case {case}; found {sorted(arms)}")
        for side in SIDES:
            for field in ("seconds", "arrivals", "arrivals_ew", "arrivals_ns"):
                if arms[side][field] != arms[0][field]:
                    raise ValueError(f"Unequal exposure: {case}/{side}/{field}")
        meta = details[case]
        cases.append({"scenario": case, "name": meta.get("name", str(case)),
                      "family": meta["family"], "seed": meta["seed"],
                      "paired_group": meta.get("paired_group", str(meta["seed"])),
                      "stratum": meta.get("stratum", "unspecified"),
                      "stress": bool(meta.get("stress", meta.get("stratum") == "stress")),
                      "arms": {str(side): arms[side] for side in SIDES}})
    return cases


def paired_result(cases: list[dict], reference_side: int, treatment_side: int) -> dict:
    ref_key, trt_key = str(reference_side), str(treatment_side)
    reference = sum(c["arms"][ref_key]["queue_area"] for c in cases)
    treatment = sum(c["arms"][trt_key]["queue_area"] for c in cases)
    per_case = []
    for c in cases:
        r, t = c["arms"][ref_key], c["arms"][trt_key]
        per_case.append({"scenario": c["scenario"], "family": c["family"], "seed": c["seed"],
                         "reference_area": r["queue_area"], "treatment_area": t["queue_area"],
                         "area_saved": r["queue_area"] - t["queue_area"],
                         "improvement_percent": percent(r["queue_area"], t["queue_area"]),
                         "improvement_ew_percent": percent(r["queue_area_ew"], t["queue_area_ew"]),
                         "improvement_ns_percent": percent(r["queue_area_ns"], t["queue_area_ns"]),
                         "departures_difference": t["departures"] - r["departures"]})
    macro_values = [item["improvement_percent"] for item in per_case]
    worst = min(per_case, key=lambda item: item["improvement_percent"] if item["improvement_percent"] is not None else -float("inf")) if per_case else None
    return {
        "reference_side": reference_side, "treatment_side": treatment_side,
        "case_count": len(cases), "reference_area": reference, "treatment_area": treatment,
        "area_saved": reference - treatment,
        "total_area_improvement_percent": percent(reference, treatment),
        "macro_case_improvement_percent": average(macro_values),
        "undefined_case_percentage_count": sum(v is None for v in macro_values),
        "mean_absolute_area_saved_per_case": (reference - treatment) / len(cases) if cases else None,
        "wins": sum(item["area_saved"] > 0 for item in per_case),
        "ties": sum(item["area_saved"] == 0 for item in per_case),
        "losses": sum(item["area_saved"] < 0 for item in per_case),
        "worst_case": worst,
        "directions": {direction: {
            "reference_area": sum(c["arms"][ref_key][f"queue_area_{direction}"] for c in cases),
            "treatment_area": sum(c["arms"][trt_key][f"queue_area_{direction}"] for c in cases),
            "improvement_percent": percent(
                sum(c["arms"][ref_key][f"queue_area_{direction}"] for c in cases),
                sum(c["arms"][trt_key][f"queue_area_{direction}"] for c in cases)),
        } for direction in ("ew", "ns")},
        "departures_difference": sum(c["arms"][trt_key]["departures"] - c["arms"][ref_key]["departures"] for c in cases),
        "equal_departures_in_every_case": all(c["arms"][trt_key]["departures"] == c["arms"][ref_key]["departures"] for c in cases),
        "per_case": per_case,
    }


def aggregate(cases: list[dict]) -> dict:
    result = {"case_count": len(cases),
              "seconds_per_arm": sum(c["arms"]["0"]["seconds"] for c in cases), "arms": {}}
    for side in SIDES:
        key = str(side)
        sums = {field: sum(c["arms"][key][field] for c in cases) for field in TOTAL_FIELDS}
        sums.update({field: max((c["arms"][key][field] for c in cases), default=0) for field in MAX_FIELDS})
        sums["average_total_queue"] = sums["queue_area"] / result["seconds_per_arm"] if result["seconds_per_arm"] else None
        sums["fully_drained_cases"] = sum(c["arms"][key]["final_queue_ew"] == c["arms"][key]["final_queue_ns"] == 0 for c in cases)
        sums["overflow_cases"] = sum(c["arms"][key]["overflow"] > 0 for c in cases)
        result["arms"][key] = sums
    result["comparisons"] = {name: paired_result(cases, *sides) for name, sides in COMPARISONS.items()}
    return result


def bootstrap(cases: list[dict], repetitions: int, seed: int) -> dict:
    groups: dict[str, list[dict]] = {}
    for case in cases:
        groups.setdefault(case["family"], []).append(case)
    rng = random.Random(seed)
    samples = {name: {"total": [], "macro": []} for name in COMPARISONS}
    for _ in range(repetitions):
        # Resample whole paired trajectories within each family, not seconds.
        sampled = [rng.choice(group) for _, group in sorted(groups.items()) for _ in group]
        for name, (reference, treatment) in COMPARISONS.items():
            rkey, tkey = str(reference), str(treatment)
            r = sum(c["arms"][rkey]["queue_area"] for c in sampled)
            t = sum(c["arms"][tkey]["queue_area"] for c in sampled)
            total = percent(r, t)
            macro = average(percent(c["arms"][rkey]["queue_area"], c["arms"][tkey]["queue_area"]) for c in sampled)
            if total is not None:
                samples[name]["total"].append(total)
            if macro is not None:
                samples[name]["macro"].append(macro)
    answer = {"method": "family-stratified paired case-seed cluster percentile bootstrap",
              "confidence_level": 0.95, "repetitions": repetitions, "seed": seed,
              "sampling_unit": "complete matched trajectory; all arms use the same resampled case",
              "scope": "Uncertainty conditional on the frozen synthetic generator and selected controller; not real-road evidence.",
              "comparisons": {}}
    for name, values in samples.items():
        answer["comparisons"][name] = {
            "total_area_improvement_percent_ci95": [quantile(values["total"], .025), quantile(values["total"], .975)],
            "macro_case_improvement_percent_ci95": [quantile(values["macro"], .025), quantile(values["macro"], .975)],
            "defined_total_samples": len(values["total"]), "defined_macro_samples": len(values["macro"]),
        }
    return answer


def summarize(rows: list[dict[str, int]], manifest: dict,
              bootstrap_repetitions: int = 2000, bootstrap_seed: int = BOOTSTRAP_SEED,
              evidence_kind: str = "event_model_reference") -> dict:
    cases = validate_rows(rows, manifest)
    main = [c for c in cases if not c["stress"]]
    stress = [c for c in cases if c["stress"]]
    families = {name: aggregate([c for c in main if c["family"] == name])
                for name in sorted({c["family"] for c in main})}
    main_result = aggregate(main)
    for name in COMPARISONS:
        family_results = [{"family": family, **result["comparisons"][name]}
                          for family, result in families.items()]
        worst_family = min(family_results, key=lambda item: item["total_area_improvement_percent"]
                           if item["total_area_improvement_percent"] is not None else -float("inf")) if family_results else None
        main_result["comparisons"][name]["worst_family"] = worst_family
        main_result["comparisons"][name]["macro_family_improvement_percent"] = average(
            item["total_area_improvement_percent"] for item in family_results)
        main_result["comparisons"][name]["families_with_negative_improvement"] = [
            item["family"] for item in family_results
            if item["total_area_improvement_percent"] is None or item["total_area_improvement_percent"] < 0]
    no_overflow = [c for c in cases if all(c["arms"][str(side)]["overflow"] == 0 for side in SIDES)]
    result = {
        "version": "closed_loop_optimization_v3_five_arm",
        "dataset_role": manifest["dataset_role"],
        "manifest_case_count": manifest.get("case_count", len(cases)),
        **evidence_metadata(evidence_kind),
        "side_labels": {str(k): v for k, v in SIDES.items()},
        "definitions": {
            "queue_area": "sum of external unbounded observer queue after arrivals and old-green service, vehicle-seconds",
            "positive_improvement": "100*(reference_area-treatment_area)/reference_area; negative retained",
            "macro_case": "equal weight per complete trajectory; undefined if any trajectory has zero reference and positive treatment cost",
            "macro_family": "equal weight per main family after within-family area aggregation",
            "overflow": "actual 8-bit internal queue discarded vehicles; never subtracted from observer queue",
            "maxq": "maximum queue in either direction; aggregate is maximum across cases, not sum",
            "ablation": "side1 vs side2/3 holds V3 policy fixed and changes forecasts; side4 is the earlier independently frozen V2 model/policy",
        },
        "checks": {"all_manifest_cases_and_five_sides_present": True,
                   "matched_arrivals_and_seconds": True,
                   "all_directional_vehicle_conservation_passed": True,
                   "all_reported_safety_errors_zero": True},
        "shared_request_assumption": "The five-arm run uses a common request trace; metrics alone do not independently reconstruct request timing.",
        "main": main_result, "main_families": families,
        "stress": aggregate(stress),
        "stress_cases": [{"scenario": c["scenario"], "family": c["family"], **aggregate([c])} for c in stress],
        "all_cases_diagnostic": aggregate(cases),
        "all_arms_without_internal_overflow_diagnostic": aggregate(no_overflow),
        "cases": cases,
        "bootstrap_main": bootstrap(main, bootstrap_repetitions, bootstrap_seed),
        "interpretation_limits": "Synthetic simplified direction-level queues. Primary includes every main case, even if an arm overflows. Stress and zero-baseline cases remain explicit. Safety-monitor counts are not independent cases.",
    }
    primary = result["main"]["comparisons"]
    result["observed_outcome_flags"] = {
        "main_mlp_area_below_legacy": (primary["mlp_vs_legacy"]["area_saved"] > 0),
        "same_policy_mlp_area_below_current_flow": (primary["mlp_vs_current"]["area_saved"] > 0),
        "same_policy_mlp_area_below_ma8": (primary["mlp_vs_ma8"]["area_saved"] > 0),
        "main_mlp_area_below_frozen_v2": (primary["mlp_vs_v2"]["area_saved"] > 0),
        "all_main_families_mlp_not_worse_than_legacy": not primary["mlp_vs_legacy"]["families_with_negative_improvement"],
        "every_main_arm_fully_drained": all(result["main"]["arms"][str(s)]["fully_drained_cases"] == len(main) for s in SIDES),
    }
    return result


def fmt(value: float | int | None, digits: int = 3) -> str:
    return "未定义" if value is None else f"{value:.{digits}f}"


def markdown(result: dict) -> str:
    main = result["main"]
    lines = ["# 第三轮多跨度AI闭环五臂评价", "",
             f"证据类型：`{result.get('evidence_kind', 'event_model_reference')}`。{result.get('source', '')}", "",
             "五臂运行相同逐秒到达与请求。主结论覆盖全部主场景，压力场景单列。改善率为正表示队列面积减少，为负表示面积增加。", "",
             "## 1. 主场景总结果", "",
             f"数据角色：`{result['dataset_role']}`；主场景{main['case_count']}个，每臂共{main['seconds_per_arm']}逻辑秒。", "",
             "| 方法 | 队列面积/辆·秒 | 相对原纯逻辑改善/% | 完成量/辆 | 末队列/辆（EW/NS） | 内部溢出/辆 | 安全错误 |",
             "| --- | ---: | ---: | ---: | ---: | ---: | ---: |"]
    baseline = main["arms"]["0"]["queue_area"]
    for side in SIDES:
        arm = main["arms"][str(side)]
        lines.append(f"| {LABELS[side]} | {arm['queue_area']} | {fmt(percent(baseline,arm['queue_area']))} | {arm['departures']} | {arm['final_queue_ew']}/{arm['final_queue_ns']} | {arm['overflow']} | {arm['safety_errors']} |")
    lines += ["", "## 2. 系统效果与预测消融", "",
              "| 比较（处理相对参考） | 总面积改善/% | 轨迹宏平均/% | 家族宏平均/% | 胜/平/负 | 95%配对区间（总面积改善/%） |",
              "| --- | ---: | ---: | ---: | ---: | --- |"]
    for name, (reference, treatment) in COMPARISONS.items():
        comp = main["comparisons"][name]
        ci = result["bootstrap_main"]["comparisons"][name]["total_area_improvement_percent_ci95"]
        lines.append(f"| {LABELS[treatment]} 相对 {LABELS[reference]} | {fmt(comp['total_area_improvement_percent'])} | {fmt(comp['macro_case_improvement_percent'])} | {fmt(comp['macro_family_improvement_percent'])} | {comp['wins']}/{comp['ties']}/{comp['losses']} | [{fmt(ci[0])}, {fmt(ci[1])}] |")
    boot = result["bootstrap_main"]
    lines += ["", f"区间按家族分层，对完整配对轨迹种子重采样{boot['repetitions']}次，固定种子{boot['seed']}；相邻秒不当成独立样本。区间只描述此合成车流生成条件下的波动。", "",
              "V3与原纯逻辑、旧V2的差异包含模型和控制规则改变。同V3策略的MLP相对当前流量及移动均值用于判断预测本身的增益；若这两项无正收益，系统改善不能全部归因于模型。", "",
              "## 3. 逐家族结果", "",
              "| 家族 | 原纯逻辑面积 | V3面积 | 当前流量面积 | MA8面积 | 旧V2面积 | V3相对原逻辑/% | V3相对当前流量/% | V3相对MA8/% | V3相对旧V2/% |",
              "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for family, group in result["main_families"].items():
        areas = [group["arms"][str(s)]["queue_area"] for s in SIDES]
        values = [group["comparisons"][key]["total_area_improvement_percent"] for key in COMPARISONS]
        lines.append(f"| {family} | " + " | ".join(map(str, areas)) + " | " + " | ".join(fmt(v) for v in values) + " |")
    worst = main["comparisons"]["mlp_vs_legacy"]["worst_family"]
    if worst:
        lines += ["", f"MLP相对原逻辑的最差家族为`{worst['family']}`，面积改善率{fmt(worst['total_area_improvement_percent'])}%。"]
    lines += ["", "## 4. 方向公平与压力场景", "",
              "| 主场景方法 | EW面积/辆·秒 | NS面积/辆·秒 | EW最大队列/辆 | NS最大队列/辆 | 全排空场景数 |",
              "| --- | ---: | ---: | ---: | ---: | ---: |"]
    for side in SIDES:
        arm = main["arms"][str(side)]
        lines.append(f"| {LABELS[side]} | {arm['queue_area_ew']} | {arm['queue_area_ns']} | {arm['maxq_ew']} | {arm['maxq_ns']} | {arm['fully_drained_cases']} |")
    lines += ["", "| 压力场景 | 方法 | 队列面积 | 完成量 | 末队列EW/NS | 内部溢出 | 安全错误 |",
              "| --- | --- | ---: | ---: | ---: | ---: | ---: |"]
    for group in result["stress_cases"]:
        for side in SIDES:
            arm = group["arms"][str(side)]
            lines.append(f"| {group['family']} | {LABELS[side]} | {arm['queue_area']} | {arm['departures']} | {arm['final_queue_ew']}/{arm['final_queue_ns']} | {arm['overflow']} | {arm['safety_errors']} |")
    lines += ["", "## 5. 每个配对种子", "",
              "| 场景 | 家族 | 种子 | V3相对原逻辑/% | V3相对当前流量/% | V3相对MA8/% | V3相对旧V2/% |",
              "| --- | --- | ---: | ---: | ---: | ---: | ---: |"]
    for case in result["cases"]:
        values = [paired_result([case], *COMPARISONS[key])["total_area_improvement_percent"] for key in COMPARISONS]
        lines.append(f"| {case['scenario']} | {case['family']} | {case['seed']} | " + " | ".join(fmt(v) for v in values) + " |")
    evidence_note = ("本表性能来自独立事件模型参考，不是全量ModelSim RTL或实板测量；实际RTL交叉核对另有记录。"
                     if result.get('evidence_kind', 'event_model_reference') == 'event_model_reference' else
                     "本表指标来自实际ModelSim RTL运行，范围以所用清单与行数为准，不表述为实板测量。")
    lines += ["", "队列面积来自不截断观察队列，内部8位队列丢弃量单列；完成量与末队列按每方向守恒验证。相同完成量不代表相同等待。零基线而处理成本非零时百分比未定义，保留绝对差，宏平均不静默省略该例。" + evidence_note, ""]
    return "\n".join(lines)


def write_csv(result: dict, output: Path) -> None:
    records = []
    for case in result["cases"]:
        for side in SIDES:
            row = {k: case[k] for k in ("scenario", "family", "seed", "paired_group", "stratum", "stress")}
            row.update(case["arms"][str(side)])
            row["label"] = SIDES[side]
            records.append(row)
    with (output / "cases.csv").open("w", encoding="utf-8", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(records[0]))
        writer.writeheader()
        writer.writerows(records)


def plot(result: dict, output: Path) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    colors = ["#8d99ae", "#138a70", "#457b9d", "#e9a23b", "#9467bd"]
    names = list(result["main_families"])
    fig, ax = plt.subplots(figsize=(11, 4.8), layout="constrained")
    for side in SIDES:
        xs = [i + (side - 2) * .15 for i in range(len(names))]
        values = [result["main_families"][family]["arms"][str(side)]["queue_area"] for family in names]
        ax.bar(xs, values, width=.15, color=colors[side], label=SIDES[side])
    ax.set_xticks(range(len(names)), names, rotation=16)
    ax.set_ylabel("Unbounded queue area (vehicle s)")
    ax.set_title("Queue cost by traffic family and forecast/control configuration")
    ax.legend(ncol=2, fontsize=9)
    ax.spines[["top", "right"]].set_visible(False)
    fig.savefig(output / "ai_v3_family_areas.png", dpi=180)
    plt.close(fig)
    fig, ax = plt.subplots(figsize=(8.5, 4.6), layout="constrained")
    for side in SIDES:
        value = result["main"]["arms"][str(side)]["queue_area"]
        ax.bar(side, value, color=colors[side])
        ax.text(side, value * 1.015, str(value), ha="center", fontsize=9)
    ax.set_xticks(range(5), ["Legacy logic", "V3 MLP + policy", "V3 policy + current", "V3 policy + MA8", "Frozen V2"], rotation=12)
    ax.set_ylim(0, max(result["main"]["arms"][str(s)]["queue_area"] for s in SIDES) * 1.15)
    ax.set_ylabel("Total main-case queue area (vehicle s)")
    ax.set_title("Main-case queue area and matched-policy forecast ablations")
    ax.spines[["top", "right"]].set_visible(False)
    fig.savefig(output / "ai_v3_main_totals.png", dpi=180)
    plt.close(fig)
    fig, ax = plt.subplots(figsize=(10, 4.8), layout="constrained")
    entries = list(COMPARISONS)
    for i, name in enumerate(entries):
        value = result["main"]["comparisons"][name]["total_area_improvement_percent"]
        low, high = result["bootstrap_main"]["comparisons"][name]["total_area_improvement_percent_ci95"]
        if value is not None and low is not None and high is not None:
            # Draw endpoints directly; percentile intervals need not straddle point estimates.
            ax.plot([low, high], [i, i], color="#457b9d", lw=2)
            ax.scatter([value], [i], color="#138a70" if value >= 0 else "#d1495b", zorder=3)
            ax.text(high, i + .12, f" {value:.2f}% [{low:.2f}, {high:.2f}]", fontsize=8)
    ax.axvline(0, color="#555555", lw=.8)
    ax.set_yticks(range(len(entries)), ["V3 vs legacy", "V3 vs same-policy current", "V3 vs same-policy MA8", "V3 vs frozen V2"])
    ax.invert_yaxis()
    ax.set_xlabel("Queue-area improvement (%) and paired seed bootstrap 95% interval")
    ax.set_title("Paired queue-area effects on independent main trajectories")
    ax.spines[["top", "right"]].set_visible(False)
    fig.savefig(output / "ai_v3_paired_intervals.png", dpi=180)
    plt.close(fig)


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metrics", type=Path, default=Path(__file__).resolve().parent / "results/final_reference/synthetic_metrics.csv")
    parser.add_argument("--evidence-kind", choices=EVIDENCE_KINDS, default="event_model_reference")
    parser.add_argument("--manifest", type=Path, default=Path(__file__).resolve().parent / "data/final_holdout_manifest.json")
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent / "results/final_holdout")
    parser.add_argument("--bootstrap-repetitions", type=int, default=2000)
    parser.add_argument("--bootstrap-seed", type=int, default=BOOTSTRAP_SEED)
    parser.add_argument("--plot", action="store_true")
    args = parser.parse_args()
    if args.bootstrap_repetitions < 1:
        raise ValueError("Bootstrap repetitions must be positive")
    manifest = json.loads(args.manifest.read_text(encoding="utf-8-sig"))
    result = summarize(read_metrics(args.metrics), manifest, args.bootstrap_repetitions, args.bootstrap_seed, args.evidence_kind)
    result["metrics_source"] = str(args.metrics)
    result["manifest_source"] = str(args.manifest)
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "ai_v3_summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (args.output / "ai_v3_summary.md").write_text(markdown(result), encoding="utf-8")
    write_csv(result, args.output)
    if args.plot:
        plot(result, args.output)
    print(json.dumps({"dataset_role": result["dataset_role"], "main_cases": result["main"]["case_count"],
                      "stress_cases": result["stress"]["case_count"],
                      "main_comparisons": {name: {key: comp[key] for key in ("total_area_improvement_percent", "macro_case_improvement_percent", "wins", "ties", "losses")}
                                           for name, comp in result["main"]["comparisons"].items()},
                      "output": str(args.output)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
