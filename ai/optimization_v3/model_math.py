"""NumPy-only reference arithmetic for generic single-hidden-layer V3 MLPs."""
from __future__ import annotations

import numpy as np

HORIZONS = (8, 16, 32, 64)


def dimensions(p: dict) -> tuple[int, int, int]:
    w1, b1, w2, b2 = (np.asarray(p[k]) for k in ("w1", "b1", "w2", "b2"))
    if w1.ndim != 2 or w2.ndim != 2 or b1.shape != (w1.shape[0],) or b2.shape != (w2.shape[0],) or w2.shape[1] != w1.shape[0]:
        raise ValueError("Inconsistent one-hidden-layer parameter dimensions")
    inputs, hidden, outputs = w1.shape[1], w1.shape[0], w2.shape[0]
    c = p.get("contract", {})
    for key, observed in (("inputs", inputs), ("hidden", hidden), ("outputs", outputs)):
        if key in c and int(c[key]) != observed:
            raise ValueError(f"Contract {key} differs from parameter dimensions")
    if inputs < 1 or hidden < 1 or outputs < 1:
        raise ValueError("All layer dimensions must be positive")
    if "horizons" in c and len(c["horizons"]) != outputs:
        raise ValueError("Horizon count differs from output dimension")
    return inputs, hidden, outputs


def quantize_parameters(p: dict) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    dimensions(p)
    return tuple(np.clip(np.floor(np.asarray(p[k], dtype=np.float64) * 256.0 + .5), -2048, 2047).astype(np.int64)
                 for k in ("w1", "b1", "w2", "b2"))


def generic_fixed_predict(x: np.ndarray, p: dict) -> tuple[np.ndarray, np.ndarray, tuple[np.ndarray, ...]]:
    """Return (physical real output[N,K], Q4 int64[N,K], quantized params).

    Features contain raw arrival counts, oldest first. Both network input and
    target are divided by four. The returned real output reconstructs the
    output-layer Q8 value; Q4 additionally saturates to the eight-bit interface.
    All sums use int64 here, independently of GPU and RTL implementations.
    K is inferred from w2, so the earlier one-output V2 model also works.
    """
    inputs, _, _ = dimensions(p)
    x = np.asarray(x, dtype=np.float64)
    if x.ndim != 2 or x.shape[1] != inputs or not np.isfinite(x).all():
        raise ValueError(f"Expected finite raw feature matrix [N,{inputs}]")
    w1, b1, w2, b2 = qparams = quantize_parameters(p)
    activation = np.clip(np.floor(x * 64.0 + .5), 0, 4095).astype(np.int64)
    hidden = np.clip((activation @ w1.T + (b1 << 8) + 128) >> 8, 0, 4095)
    out_q8 = np.clip((hidden @ w2.T + (b2 << 8) + 128) >> 8, 0, 4095)
    q4 = np.clip((out_q8 + 2) >> 2, 0, 255).astype(np.int64)
    return out_q8.astype(np.float64) / 64.0, q4, qparams


def generic_float_predict(x: np.ndarray, p: dict) -> np.ndarray:
    inputs, _, _ = dimensions(p)
    x = np.asarray(x, dtype=np.float64)
    if x.ndim != 2 or x.shape[1] != inputs:
        raise ValueError(f"Expected raw feature matrix [N,{inputs}]")
    w1, b1, w2, b2 = (np.asarray(p[k], dtype=np.float64) for k in ("w1", "b1", "w2", "b2"))
    h = np.maximum((x / 4.0) @ w1.T + b1, 0)
    return np.clip(h @ w2.T + b2, 0, 4095.0 / 256.0) * 4.0


def sequence_predict(flows: np.ndarray, p: dict, batch_size: int = 2048) -> tuple[np.ndarray, np.ndarray]:
    """Causal streaming Q4 forecasts and ready state for complete second rows.

    Input is [T,2] raw counts; output is [T,2,K] uint8 plus ready[T] bool.
    K is four for V3 and may be one for an older model. A flow above15 in
    either direction clears BOTH histories. That row does not seed a new
    history; cold/invalid rows hold the last numerical outputs with ready low.
    Returned values describe each sample after inference completes within its
    control second. No future input enters any feature window.
    """
    inputs, _, outputs = dimensions(p)
    raw = np.asarray(flows)
    if raw.ndim != 2 or raw.shape[1] != 2 or not np.isfinite(raw).all():
        raise ValueError("Expected finite raw flow sequence [T,2]")
    if batch_size < 1 or np.any(raw < 0) or np.any(raw > 255) or np.any(raw != np.floor(raw)):
        raise ValueError("Flows must be integer8bit counts; batch size must be positive")
    raw = raw.astype(np.uint8)
    forecasts = np.zeros((len(raw), 2, outputs), dtype=np.uint8)
    ready = np.zeros(len(raw), dtype=np.bool_)
    if not len(raw):
        return forecasts, ready
    valid = np.all(raw <= 15, axis=1)
    transitions = np.diff(np.r_[False, valid, False].astype(np.int8))
    starts, ends = np.flatnonzero(transitions == 1), np.flatnonzero(transitions == -1)
    for start, end in zip(starts, ends):
        if end - start < inputs:
            continue
        first_output = int(start) + inputs - 1
        ready[first_output:int(end)] = True
        for direction in (0, 1):
            windows = np.lib.stride_tricks.sliding_window_view(raw[int(start):int(end), direction], inputs)
            for offset in range(0, len(windows), batch_size):
                _, q4, _ = generic_fixed_predict(windows[offset:offset + batch_size], p)
                at = first_output + offset
                forecasts[at:at + len(q4), direction] = q4.astype(np.uint8)
    # Forward filling holds result registers without granting validity.
    last_published = np.maximum.accumulate(np.where(ready, np.arange(len(raw)), -1))
    held = np.flatnonzero(~ready & (last_published >= 0))
    forecasts[held] = forecasts[last_published[held]]
    return forecasts, ready
