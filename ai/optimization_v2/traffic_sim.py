"""Event-equivalent traffic RTL simulator, with no PyTorch dependency.

The two significant events in a frame are the second edge and the later
statistics/predictor publication. The actual comparison TB uses 1000 clocks
per frame, allowing the 932-clock predictor to finish before the next edge.
This implementation skips clocks which cannot change public controller state.

Examples (from the project root):
  python ai/optimization_v2/traffic_sim.py --verify-rtl
  python ai/optimization_v2/traffic_sim.py --summary
"""
from __future__ import annotations

import argparse
import csv
from dataclasses import dataclass
import importlib.util
import json
from pathlib import Path
from typing import Callable

import numpy as np

AI_ROOT = Path(__file__).resolve().parents[1]
PROJECT_ROOT = AI_ROOT.parent
GREEN, YELLOW, ALL_RED, NIGHT = range(4)
NORMAL, GENERAL, URGENT = range(3)


def load_fixed_predict():
    """Reuse the delivered integer reference; train.py imports torch in main."""
    spec = importlib.util.spec_from_file_location("traffic_ai_training_reference", AI_ROOT / "train.py")
    module = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    spec.loader.exec_module(module)
    return module.fixed_predict


fixed_predict = load_fixed_predict()


def load_control_traces(path: Path | str) -> dict[int, np.ndarray]:
    """Return case -> N x 4 [EW arrivals, NS arrivals, priority bits, ped bits]."""
    values = np.loadtxt(path, dtype=np.int64, ndmin=2)
    if values.shape[1] != 5:
        raise ValueError("Expected scenario,ew,ns,priority,ped numeric columns")
    if np.any(values[:, 1:3] < 0) or np.any(values[:, 1:3] > 255):
        raise ValueError("Arrivals must be0..255 per second")
    if np.any(values[:, 3] < 0) or np.any(values[:, 3] > 15) or np.any(values[:, 4] < 0) or np.any(values[:, 4] > 3):
        raise ValueError("Invalid request mask")
    return {int(case): values[values[:, 0] == case, 1:].copy() for case in np.unique(values[:, 0])}


def predict_sequence(flows: np.ndarray, parameters: dict) -> tuple[np.ndarray, np.ndarray]:
    """End-of-frame predictor outputs, including cold start and domain reset.

    A publication with either direction>15 resets BOTH histories. Numeric
    outputs retain their previous values while ready is false, as in RTL.
    """
    flows = np.asarray(flows, dtype=np.int64)
    n = len(flows)
    ready = np.zeros(n, dtype=bool)
    newly_predicted = np.zeros((n, 2), dtype=np.int64)
    if n >= 8:
        windows = np.lib.stride_tricks.sliding_window_view(flows, 8, axis=0)
        valid_windows = np.all((windows >= 0) & (windows <= 15), axis=(1, 2))
        ready[7:] = valid_windows
        if np.any(valid_windows):
            samples = windows[valid_windows].reshape(-1, 8)
            _, result, _ = fixed_predict(samples, parameters)
            newly_predicted[np.flatnonzero(ready)] = result.reshape(-1, 2)
    output = np.zeros((n, 2), dtype=np.int64)
    last = np.zeros(2, dtype=np.int64)
    for i in range(n):
        if ready[i]:
            last = newly_predicted[i]
        output[i] = last
    return output, ready


@dataclass(frozen=True)
class BudgetContext:
    """Optional search-policy input. Prediction values use unsigned Q4."""
    plan: int
    phase: int
    adaptive: bool
    queue: tuple[int, int]
    flow: tuple[int, int]
    prediction_q4: tuple[int, int]
    prediction_valid: bool
    elapsed: int
    mode: int

    @property
    def direction(self) -> int:
        return int(self.phase >= 2)

    @property
    def own_queue(self) -> int:
        return self.queue[self.direction]

    @property
    def opponent_queue(self) -> int:
        return self.queue[1 - self.direction]

    @property
    def own_flow(self) -> int:
        return self.flow[self.direction]

    @property
    def opponent_flow(self) -> int:
        return self.flow[1 - self.direction]

    @property
    def own_prediction_q4(self) -> int:
        return self.prediction_q4[self.direction]

    @property
    def opponent_prediction_q4(self) -> int:
        return self.prediction_q4[1 - self.direction]

    def as_kwargs(self) -> dict:
        return {"plan": self.plan, "phase": self.phase,
                "queue_ew": self.queue[0], "queue_ns": self.queue[1],
                "flow_ew": self.flow[0], "flow_ns": self.flow[1],
                "pred_ew": self.prediction_q4[0], "pred_ns": self.prediction_q4[1],
                "have_prediction": self.prediction_valid, "adapt": self.adaptive, "elapsed": self.elapsed,
                "own_queue": self.own_queue, "opponent_queue": self.opponent_queue,
                "own_flow": self.own_flow, "opponent_flow": self.opponent_flow,
                "own_prediction": self.own_prediction_q4, "opponent_prediction": self.opponent_prediction_q4}


BudgetPolicy = Callable[[BudgetContext], int]


def policy_from_kwargs(callback: Callable[..., int]) -> BudgetPolicy:
    """Adapt callback(**kwargs) to the native callback(BudgetContext) API."""
    return lambda context: callback(**context.as_kwargs())


class Controller:
    """One core, its statistics, and its independent unsaturated observer."""
    def __init__(self, ai_enabled: bool = False, mode: int = 0, policy: BudgetPolicy | None = None):
        self.ai_enabled, self.mode, self.policy = ai_enabled, mode, policy
        self.stage, self.phase, self.level, self.plan = ALL_RED, 0, NORMAL, 1
        self.elapsed, self.budget, self.normal_next = 0, 20, 0
        self.pending_priority = self.pending_ped = 0
        self.rr_urgent = self.rr_general = self.rr_ped = 0
        self.ped_block = False
        self.yellow_all, self.flash_on = False, True
        self.saved_queue = [0, 0]
        self.saved_flow = [0, 0]
        self.saved_adapt = False
        self.prediction = [0, 0]
        self.prediction_available = False
        self.prediction_seen, self.prediction_age = False, 2
        self.internal_queue = [0, 0]
        self.true_queue = [0, 0]
        self.arrivals = [0, 0]
        self.departures = [0, 0]
        self.queue_area = [0, 0]
        self.max_queue = [0, 0]
        self.overflow = [0, 0]
        self.seconds = self.prediction_count = self.ready_seconds = 0

    def normal_budget(self, plan: int, phase: int, have_prediction: bool) -> int:
        base = ([30, 20, 20, 15] if plan == 0 else [20, 15, 20, 15])[phase]
        if not self.saved_adapt:
            return base
        direction = int(phase >= 2)
        estimate = self.saved_flow[direction] << 4
        if have_prediction:
            prediction = self.prediction[direction]
            if self.mode == 1:
                estimate = prediction
            elif self.mode == 2:
                estimate = (estimate + prediction + 1) >> 1
            else:
                estimate = max(estimate, prediction)
        length = base + (self.saved_queue[direction] >> 1) + ((2 * estimate + 8) >> 4)
        if self.policy is not None and have_prediction and self.ai_enabled:
            context = BudgetContext(plan, phase, self.saved_adapt, tuple(self.saved_queue), tuple(self.saved_flow),
                                    tuple(self.prediction), have_prediction, self.elapsed, self.mode)
            length = int(self.policy(context))
        return min(45, max(15, length))

    def lamps(self) -> tuple[int, int]:
        if self.stage != GREEN:
            return 0, 0
        if self.phase < 4:
            return 1 << self.phase, 0
        return 0, 1 << (self.phase - 4)

    def countdown(self) -> int:
        if self.stage == GREEN:
            remaining = (self.budget if self.phase < 4 else 8) - self.elapsed
        elif self.stage == YELLOW:
            remaining = 3 - self.elapsed
        else:
            remaining = 1 - self.elapsed if self.stage == ALL_RED else 1
        return min(63, max(0, remaining))

    def _statistics_and_observer(self, incoming: list[int], old_green: int) -> None:
        # The fixed16 prepublication clocks carry max(arrivals-15,0) tokens.
        # Saturation occurs every clock, preceding the tick's service.
        for direction, mask in ((0, 3), (1, 12)):
            # All prepublication additions are nonnegative and no service
            # occurs between them: successive saturation equals one sum+clip.
            pre_tokens = max(0, incoming[direction] - 15)
            remaining = incoming[direction] - pre_tokens
            pre_value = self.internal_queue[direction] + pre_tokens
            self.overflow[direction] += max(0, pre_value - 255)
            self.internal_queue[direction] = min(255, pre_value)
            service = 2 if old_green & mask else 0
            available = self.true_queue[direction] + incoming[direction]
            departed = min(available, service)
            self.true_queue[direction] = available - departed
            self.arrivals[direction] += incoming[direction]
            self.departures[direction] += departed
            self.queue_area[direction] += self.true_queue[direction]
            self.max_queue[direction] = max(self.max_queue[direction], self.true_queue[direction])
            value = self.internal_queue[direction] + remaining - service
            self.overflow[direction] += max(0, value - 255)
            self.internal_queue[direction] = min(255, max(0, value))

    def _second_edge(self, priority: int, pedestrian: int, plan_req: int) -> None:
        # stats_valid is low at this edge. The core uses the PRIOR publication.
        have_prediction = (self.ai_enabled and self.prediction_seen and self.prediction_available
                           and self.prediction_age < 1)
        if self.stage == GREEN and self.phase < 4 and self.level == NORMAL and not have_prediction:
            self.budget = self.normal_budget(self.plan, self.phase, False)
        if self.prediction_age < 2:
            self.prediction_age += 1
        self.pending_priority |= priority
        self.pending_ped |= pedestrian
        if self.stage == GREEN and self.phase >= 4:
            self.pending_ped &= ~(1 << (self.phase - 4))
        plan_req = 1 if plan_req == 3 else plan_req
        if self.stage == GREEN:
            if self.phase >= 4:
                if self.elapsed + 1 >= 8:
                    self.stage, self.elapsed, self.level, self.yellow_all = ALL_RED, 0, NORMAL, False
                else:
                    self.elapsed += 1
            else:
                finish = self.elapsed + 1 >= self.budget
                if self.level == NORMAL and self.elapsed + 1 >= 15 and (
                    self.pending_priority or (self.pending_ped and not self.ped_block)):
                    finish = True
                if self.level == GENERAL and self.elapsed + 1 >= 15 and (self.pending_priority & 12):
                    finish = True
                if self.elapsed + 1 >= 45:
                    finish = True
                if finish and self.elapsed + 1 >= 15:
                    self.stage, self.elapsed, self.yellow_all = YELLOW, 0, False
                else:
                    self.elapsed += 1
        elif self.stage == YELLOW:
            if self.elapsed + 1 >= 3:
                self.stage, self.elapsed = ALL_RED, 0
            else:
                self.elapsed += 1
        elif self.stage == ALL_RED:
            # ALL_RED_SEC is1 in the authoritative RTL.
            self.elapsed, self.plan, self.yellow_all = 0, plan_req, False
            urgent = (self.pending_priority >> 2) & 3
            general = self.pending_priority & 3
            if urgent:
                direction = self.rr_urgent if urgent == 3 else int(bool(urgent & 2))
                self.phase, self.level, self.stage, self.budget = (2 if direction else 0), URGENT, GREEN, 15
                self.pending_priority &= ~(1 << (direction + 2))
                self.rr_urgent, self.ped_block = 1 - direction, False
            elif general:
                direction = self.rr_general if general == 3 else int(bool(general & 2))
                self.phase, self.level, self.stage, self.budget = (2 if direction else 0), GENERAL, GREEN, 30
                self.pending_priority &= ~(1 << direction)
                self.rr_general, self.ped_block = 1 - direction, False
            elif self.pending_ped and not self.ped_block:
                direction = self.rr_ped if self.pending_ped == 3 else int(bool(self.pending_ped & 2))
                self.phase, self.level, self.stage = 4 + direction, NORMAL, GREEN
                self.pending_ped &= ~(1 << direction)
                self.rr_ped, self.ped_block = 1 - direction, True
            elif plan_req == 2:
                self.phase, self.stage, self.level, self.flash_on = 0, NIGHT, NORMAL, True
            else:
                self.phase, self.level, self.stage, self.ped_block = self.normal_next, NORMAL, GREEN, False
                self.normal_next = (self.normal_next + 1) & 3
                self.budget = self.normal_budget(plan_req, self.phase, have_prediction)
        elif self.stage == NIGHT:
            self.elapsed, self.flash_on, self.ped_block = 0, not self.flash_on, False
            if plan_req != 2 or self.pending_priority or self.pending_ped:
                self.stage, self.yellow_all = YELLOW, True

    def step(self, row: np.ndarray | list[int], prediction_q4: np.ndarray | list[int], prediction_ready: bool,
             plan_req: int = 1, adapt_enable: bool = True, return_state: bool = True) -> dict[str, int] | None:
        incoming = [int(row[0]), int(row[1])]
        priority, pedestrian = int(row[2]), int(row[3])
        old_green, _ = self.lamps()
        # Service uses the old lamp. Internal new stats do not reach core yet.
        self._statistics_and_observer(incoming, old_green)
        self._second_edge(priority, pedestrian, plan_req)
        self.seconds += 1
        # At tick+1, stats_valid supplies the new snapshot, suppressing prediction.
        self.saved_queue = self.internal_queue.copy()
        self.saved_flow = incoming.copy()
        self.saved_adapt = bool(adapt_enable)
        if self.stage == GREEN and self.phase < 4 and self.level == NORMAL:
            self.budget = self.normal_budget(self.plan, self.phase, False)
        # Later in the frame, the shared MAC publishes BOTH new predictions.
        self.prediction_available = bool(prediction_ready) and self.ai_enabled
        if prediction_ready and self.ai_enabled:
            self.prediction = [int(prediction_q4[0]), int(prediction_q4[1])]
            self.prediction_seen, self.prediction_age = True, 0
            self.prediction_count += 1
            self.ready_seconds += 1
            if self.stage == GREEN and self.phase < 4 and self.level == NORMAL:
                self.budget = self.normal_budget(self.plan, self.phase, True)
        # Active pedestrian direction is continuously absorbed on later clocks.
        if self.stage == GREEN and self.phase >= 4:
            self.pending_ped &= ~(1 << (self.phase - 4))
        if not return_state:
            return None
        green, ped_green = self.lamps()
        return {"second": self.seconds, "arrival_ew": incoming[0], "arrival_ns": incoming[1],
                "true_queue_ew": self.true_queue[0], "true_queue_ns": self.true_queue[1],
                "internal_queue_ew": self.internal_queue[0], "internal_queue_ns": self.internal_queue[1],
                "stage": self.stage, "phase": self.phase, "service": self.level, "countdown": self.countdown(),
                "green": green, "ped_green": ped_green,
                "predicted_ew_q4": int(prediction_q4[0]), "predicted_ns_q4": int(prediction_q4[1]),
                "prediction_ready": int(prediction_ready), "priority_req": priority, "ped_req": pedestrian,
                "departures_ew": self.departures[0], "departures_ns": self.departures[1]}

    def metrics(self) -> dict:
        answer = {"seconds": self.seconds, "arrivals": sum(self.arrivals), "departures": sum(self.departures),
                  "queue_area": sum(self.queue_area), "maxq": max(self.max_queue), "overflow": sum(self.overflow),
                  "ai_predictions": self.prediction_count, "ai_ready_seconds": self.ready_seconds}
        for direction, name in enumerate(("ew", "ns")):
            for key, values in (("arrivals", self.arrivals), ("departures", self.departures), ("queue_area", self.queue_area),
                                ("maxq", self.max_queue), ("overflow", self.overflow), ("final_queue", self.true_queue),
                                ("internal_queue", self.internal_queue)):
                answer[f"{key}_{name}"] = values[direction]
        return answer


def run_scenario(rows: np.ndarray, parameters: dict | None = None, mode: int = 0, ai_enabled: bool = True,
                 predictions: tuple[np.ndarray, np.ndarray] | None = None, policy: BudgetPolicy | None = None,
                 collect_trace: bool = False, plan_requests: np.ndarray | None = None,
                 adapt_enable: bool = True, budget_callback: Callable[..., int] | None = None) -> dict:
    if policy is not None and budget_callback is not None:
        raise ValueError("Pass either policy(context) or budget_callback(**kwargs), not both")
    if budget_callback is not None:
        policy = policy_from_kwargs(budget_callback)
    if predictions is None:
        if parameters is None:
            if ai_enabled:
                raise ValueError("AI requires parameters or precomputed predictions")
            predictions = np.zeros((len(rows), 2), dtype=np.int64), np.zeros(len(rows), dtype=bool)
        else:
            predictions = predict_sequence(rows[:, :2], parameters)
    values, ready = predictions
    controller = Controller(ai_enabled=ai_enabled, mode=mode, policy=policy)
    trace = []
    for i, row in enumerate(rows):
        state = controller.step(row, values[i], bool(ready[i]),
                                plan_req=1 if plan_requests is None else int(plan_requests[i]), adapt_enable=adapt_enable,
                                return_state=collect_trace)
        if collect_trace:
            trace.append(state)
    return {"metrics": controller.metrics(), "trace": trace}


def verify_rtl(cases: dict[int, np.ndarray], parameters: dict, rtl_trace: Path, mode: int = 0,
               max_mismatches: int = 20, metrics_path: Path | None = None) -> dict:
    simulated = {}
    metric_results = {}
    for case, rows in cases.items():
        prediction = predict_sequence(rows[:, :2], parameters)
        for side in (0, 1):
            result = run_scenario(rows, mode=mode, ai_enabled=bool(side), predictions=prediction, collect_trace=True)
            simulated[case, side] = result["trace"]
            metric_results[case, side] = result["metrics"]
    mismatches, field_checks, row_count = [], 0, 0
    with rtl_trace.open(encoding="utf-8-sig", newline="") as stream:
        for raw in csv.DictReader(stream):
            row = {key: int(value) for key, value in raw.items()}
            key = row["scenario"], row["side"]
            expected = simulated[key][row["second"] - 1]
            row_count += 1
            for field, value in expected.items():
                field_checks += 1
                if row[field] != value:
                    if len(mismatches) < max_mismatches:
                        mismatches.append({"scenario": key[0], "side": key[1], "second": row["second"],
                                           "field": field, "rtl": row[field], "software": value})
    expected_rows = sum(len(rows) * 2 for rows in cases.values())
    if row_count != expected_rows:
        mismatches.append({"field": "row_count", "rtl": row_count, "software": expected_rows})
    if metrics_path is not None:
        with metrics_path.open(encoding="utf-8-sig", newline="") as stream:
            for raw in csv.DictReader(stream):
                row = {key: int(value) for key, value in raw.items()}
                key = row["scenario"], row["side"]
                for field, value in metric_results[key].items():
                    field_checks += 1
                    if row[field] != value and len(mismatches) < max_mismatches:
                        mismatches.append({"scenario": key[0], "side": key[1], "field": field,
                                           "rtl": row[field], "software": value})
    return {"passed": not mismatches, "scenarios": len(cases), "rows": row_count, "field_checks": field_checks,
            "prediction_mode": mode, "mismatches": mismatches, "scope": "Both side0 pure and side1 AI, requests included"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=AI_ROOT / "data/final_control_traces.txt")
    parser.add_argument("--model", type=Path, default=Path(__file__).resolve().parent / "baseline_v1/model/model.json")
    parser.add_argument("--trace", type=Path, default=PROJECT_ROOT / "logs/ai_control_trace.csv")
    parser.add_argument("--metrics", type=Path, default=PROJECT_ROOT / "logs/ai_control_metrics.csv")
    parser.add_argument("--mode", type=int, choices=(0, 1, 2), default=0)
    parser.add_argument("--verify-rtl", action="store_true")
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    cases = load_control_traces(args.input)
    parameters = json.loads(args.model.read_text(encoding="utf-8-sig"))
    if args.verify_rtl:
        result = verify_rtl(cases, parameters, args.trace, args.mode, metrics_path=args.metrics)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        raise SystemExit(0 if result["passed"] else 1)
    if args.summary:
        result = []
        for case, rows in cases.items():
            prediction = predict_sequence(rows[:, :2], parameters)
            for side in (0, 1):
                answer = run_scenario(rows, mode=args.mode, ai_enabled=bool(side), predictions=prediction)
                result.append({"scenario": case, "side": side, **answer["metrics"]})
        print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
