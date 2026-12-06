"""Summarize actual ModelSim RTL closed-loop logs without discarding losses.

Run from the project root:
  python ai/analyze_comparison.py --plot
No external packages are needed unless --plot is requested.
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path


def read_metrics(path: Path) -> list[dict[str, int]]:
    with path.open(encoding="utf-8-sig", newline="") as stream:
        rows = [{key: int(value) for key, value in row.items()} for row in csv.DictReader(stream)]
    if not rows:
        raise ValueError("Empty metrics CSV")
    return rows


def improvement(baseline: float, treatment: float) -> float | None:
    if baseline == 0:
        return 0.0 if treatment == 0 else None
    return 100.0 * (baseline - treatment) / baseline


def scenario_names(path: Path | None) -> dict[int, str]:
    if path is None or not path.exists():
        return {}
    value = json.loads(path.read_text(encoding="utf-8-sig"))
    if isinstance(value, dict) and "scenarios" in value:
        value = value["scenarios"]
    elif isinstance(value, dict) and "cases" in value:
        value = value["cases"]
    if isinstance(value, list):
        if all(isinstance(item, str) for item in value):
            return dict(enumerate(value))
        return {int(item.get("id", item.get("scenario_id", item.get("scenario")))):
                str(item.get("name", item.get("description", ""))) for item in value}
    if isinstance(value, dict):
        return {int(key): str(item.get("name", item) if isinstance(item, dict) else item)
                for key, item in value.items()}
    raise ValueError("Scenario manifest must contain an object or a list")


def summarize(rows: list[dict[str, int]], names: dict[int, str], policy: str = "max") -> dict:
    grouped: dict[int, dict[int, dict[str, int]]] = {}
    for row in rows:
        case, side = row["scenario"], row["side"]
        if side not in (0, 1) or side in grouped.setdefault(case, {}):
            raise ValueError(f"Invalid/duplicate case {case}, side {side}")
        if row["seconds"] <= 0 or row["safety_errors"] != 0:
            raise ValueError(f"Invalid duration or safety failure in case {case}, side {side}")
        for direction in ("ew", "ns"):
            if row[f"arrivals_{direction}"] != row[f"departures_{direction}"] + row[f"final_queue_{direction}"]:
                raise ValueError(f"Vehicle conservation failed in case {case}, side {side}")
        if row["queue_area"] != row["queue_area_ew"] + row["queue_area_ns"]:
            raise ValueError(f"Queue area sum failed in case {case}, side {side}")
        grouped[case][side] = row

    cases = []
    for case, sides in sorted(grouped.items()):
        if set(sides) != {0, 1}:
            raise ValueError(f"Missing pure or AI side in case {case}")
        pure, ai = sides[0], sides[1]
        for field in ("seconds", "arrivals", "arrivals_ew", "arrivals_ns"):
            if pure[field] != ai[field]:
                raise ValueError(f"Unequal input exposure ({field}) in case {case}")
        case_result = {
            "scenario": case, "name": names.get(case, f"scenario_{case}"),
            "seconds": pure["seconds"],
            "pure": pure, "ai": ai,
            "queue_area_improvement_percent": improvement(pure["queue_area"], ai["queue_area"]),
            "departures_difference": ai["departures"] - pure["departures"],
            "has_internal_queue_overflow": pure["overflow"] > 0 or ai["overflow"] > 0,
            "fully_drained_both_sides": all(row["final_queue_ew"] == row["final_queue_ns"] == 0 for row in (pure, ai)),
        }
        for label, row in (("pure", pure), ("ai", ai)):
            row["average_total_queue"] = row["queue_area"] / row["seconds"]
            row["average_queue_ew"] = row["queue_area_ew"] / row["seconds"]
            row["average_queue_ns"] = row["queue_area_ns"] / row["seconds"]
            # This is queue-time per arrival over the observed finite horizon,
            # including residual queues, NOT completed-vehicle mean trip delay.
            row["observed_queue_time_per_arrival"] = row["queue_area"] / row["arrivals"] if row["arrivals"] else 0.0
        cases.append(case_result)

    def aggregate(selected: list[dict]) -> dict:
        answer = {"scenario_count": len(selected), "seconds": sum(item["seconds"] for item in selected)}
        for side in ("pure", "ai"):
            answer[side] = {field: sum(item[side][field] for item in selected) for field in
                            ("arrivals", "departures", "queue_area", "overflow", "safety_checks", "safety_errors",
                             "final_queue_ew", "final_queue_ns")}
            answer[side]["average_total_queue"] = answer[side]["queue_area"] / answer["seconds"] if answer["seconds"] else None
        answer["queue_area_improvement_percent"] = improvement(answer["pure"]["queue_area"], answer["ai"]["queue_area"])
        answer["departures_difference"] = answer["ai"]["departures"] - answer["pure"]["departures"]
        return answer

    return {
        "source": "actual RTL: independent smart_flow_stats + smart_traffic_core per side; side1 smart_flow_predictor",
        "side_labels": {"0": "pure logic adaptive", "1": "fixed-point MLP assisted adaptive"},
        "policy": "same plan1, adaptive enabled, same arrivals and priority/pedestrian events; " + {
            "max": "max(observed,predicted) demand", "replace": "valid predicted demand replaces observed demand",
            "blend": "mean(observed,predicted) demand with integer rounding"}[policy],
        "prediction_mode": {"max": 0, "replace": 1, "blend": 2}[policy],
        "definitions": {
            "queue_area": "sum of unsaturated external observer queue after arrivals and old-green service at every second; vehicle-seconds",
            "maxq": "maximum observed queue in either direction, not the sum of non-coincident directional peaks",
            "overflow": "vehicles discarded by the actual 8-bit internal queue saturation; observer queue never saturates",
            "departures": "min(observer queue plus arrivals, service_rate=2 if that direction was green before the second edge)",
            "positive_improvement": "(pure queue area - AI queue area) / pure queue area * 100; negative means worse",
            "observed_queue_time_per_arrival": "finite-horizon queue area / arrivals; not completed-vehicle average delay",
        },
        "aggregate_all": aggregate(cases),
        "aggregate_without_internal_overflow": aggregate([item for item in cases if not item["has_internal_queue_overflow"]]),
        "aggregate_with_internal_overflow": aggregate([item for item in cases if item["has_internal_queue_overflow"]]),
        "scenarios": cases,
        "scope": "Synthetic one-second arrival tokens and simplified direction-level queue model; no claim of real-road or board measurement",
    }


def fmt(value: float | None) -> str:
    return "n/a" if value is None else f"{value:.3f}"


def markdown(result: dict) -> str:
    lines = ["# 交通灯AI闭环仿真对比", "",
             "两侧分别执行真实统计与控制RTL，采用相同逐秒到达和请求；AI侧连接实际定点推理模块。全部场景均纳入统计，负值表示AI使队列面积增大。",
             f"AI预测策略：mode{result['prediction_mode']}。", "",
             "| 场景 | 秒数 | 纯逻辑队列面积/辆·秒 | AI队列面积/辆·秒 | 面积改善/% | 纯逻辑放行/辆 | AI放行/辆 | 内部队列溢出/辆（纯/AI） |",
             "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for item in result["scenarios"]:
        p, a = item["pure"], item["ai"]
        lines.append(f"| {item['scenario']} {item['name']} | {item['seconds']} | {p['queue_area']} | {a['queue_area']} | {fmt(item['queue_area_improvement_percent'])} | {p['departures']} | {a['departures']} | {p['overflow']}/{a['overflow']} |")
    for title, key in (("全部场景", "aggregate_all"), ("两侧内部队列均未溢出的场景", "aggregate_without_internal_overflow"),
                       ("存在内部队列溢出的场景", "aggregate_with_internal_overflow")):
        group = result[key]
        lines += ["", f"{title}：{group['scenario_count']}个，队列面积改善{fmt(group['queue_area_improvement_percent'])}%，AI放行量变化{group['departures_difference']:+d}辆。"]
    lines += ["", "## 分方向结果", "",
              "| 场景 | 方法 | 东西平均队列/辆 | 南北平均队列/辆 | 东西最大队列/辆 | 南北最大队列/辆 | 末尾剩余队列/辆（东西/南北） |", "| --- | --- | ---: | ---: | ---: | ---: | ---: |"]
    for item in result["scenarios"]:
        for side, label in (("pure", "纯逻辑"), ("ai", "AI")):
            row = item[side]
            lines.append(f"| {item['scenario']} | {label} | {fmt(row['average_queue_ew'])} | {fmt(row['average_queue_ns'])} | {row['maxq_ew']} | {row['maxq_ns']} | {row['final_queue_ew']}/{row['final_queue_ns']} |")
    lines += ["", "队列面积由不截断的外部观察队列计算；8bit内部队列溢出的丢弃车辆另外统计。每秒先加入到达，再按该秒沿前的绿灯执行最多2辆服务，与统计RTL一致。平均总队列为两方向队列面积总和除以观察秒数。", "",
              "这些结果来自合成车流和方向级简化队列模型。未建模道路长度、车速和转向比例，队列面积不表述为实测旅行时间。预测精度与量化误差由独立测试集评估文件给出。", ""]
    return "\n".join(lines)


def plot_results(result: dict, trace_path: Path, output: Path) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    scenarios = result["scenarios"]
    fig, axes = plt.subplots(1, 2, figsize=(12, 4.5), layout="constrained")
    positions = list(range(len(scenarios)))
    axes[0].bar([x - 0.18 for x in positions], [item["pure"]["queue_area"] for item in scenarios], 0.36, label="Pure logic")
    axes[0].bar([x + 0.18 for x in positions], [item["ai"]["queue_area"] for item in scenarios], 0.36, label="AI assisted")
    axes[0].set(xticks=positions, xticklabels=[str(item["scenario"]) for item in scenarios], xlabel="Scenario", ylabel="Unsaturated queue area (vehicle s; log scale)", yscale="log")
    axes[0].grid(axis="y", alpha=0.2)
    axes[0].legend(frameon=False)
    values = [item["queue_area_improvement_percent"] for item in scenarios]
    axes[1].bar(positions, [0 if v is None else v for v in values], color=["#2a9d8f" if v is not None and v >= 0 else "#d1495b" for v in values])
    axes[1].axhline(0, color="#555555", linewidth=0.8)
    axes[1].set(xticks=positions, xticklabels=[str(item["scenario"]) for item in scenarios], xlabel="Scenario", ylabel="Queue-area improvement (%)")
    for ax in axes:
        ax.spines[["top", "right"]].set_visible(False)
    fig.savefig(output / "control_comparison.png", dpi=180)
    plt.close(fig)
    if trace_path.exists():
        with trace_path.open(encoding="utf-8-sig", newline="") as stream:
            trace = [{key: int(value) for key, value in row.items()} for row in csv.DictReader(stream)]
        fig, axes = plt.subplots(len(scenarios), 1, figsize=(12, 2.2 * len(scenarios)), squeeze=False, layout="constrained")
        for item, axis in zip(scenarios, axes[:, 0]):
            for side, label, color in ((0, "Pure logic", "#457b9d"), (1, "AI assisted", "#e76f51")):
                samples = [row for row in trace if row["scenario"] == item["scenario"] and row["side"] == side]
                axis.plot([row["second"] for row in samples], [row["true_queue_ew"] + row["true_queue_ns"] for row in samples], linewidth=1, label=label, color=color)
            axis.set(title=f"Scenario {item['scenario']}", ylabel="Total queued vehicles")
            axis.spines[["top", "right"]].set_visible(False)
        axes[0, 0].legend(frameon=False, ncol=2)
        axes[-1, 0].set_xlabel("Logical second")
        fig.savefig(output / "control_queue_timelines.png", dpi=160)
        plt.close(fig)


def main() -> None:
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metrics", type=Path, default=project / "logs/ai_control_metrics.csv")
    parser.add_argument("--trace", type=Path, default=project / "logs/ai_control_trace.csv")
    parser.add_argument("--scenarios", type=Path, default=None, help="Optional JSON scenario names")
    parser.add_argument("--policy", choices=("max", "replace", "blend"), default="max", help="Must match TB AI_PREDICTION_MODE: max=0, replace=1, blend=2")
    parser.add_argument("--output", type=Path, default=project / "ai/results")
    parser.add_argument("--plot", action="store_true")
    args = parser.parse_args()
    result = summarize(read_metrics(args.metrics), scenario_names(args.scenarios), args.policy)
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "control_comparison.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (args.output / "control_comparison.md").write_text(markdown(result), encoding="utf-8")
    if args.plot:
        plot_results(result, args.trace, args.output)
    print(json.dumps({key: result[key] for key in ("aggregate_all", "aggregate_without_internal_overflow", "aggregate_with_internal_overflow")}, ensure_ascii=False))


if __name__ == "__main__":
    main()
