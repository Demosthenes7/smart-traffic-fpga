#!/usr/bin/env bash
set -euo pipefail
cd /root/autodl-tmp/traffic_smart_v3_capacity_20261206/foundation_benchmark
export PIP_CACHE_DIR="$PWD/pip_cache"
export HF_HOME="$PWD/hf_cache"
export HF_HUB_DISABLE_XET=1
/root/miniconda3/bin/python -m venv --system-site-packages venv
printf 'torch==2.8.0\nnumpy==2.3.2\n' > constraints.txt
./venv/bin/python -m pip install --no-input --index-url https://pypi.org/simple --timeout 25 --retries 2 --constraint constraints.txt chronos-forecasting==3.0.0
./venv/bin/python probe_environment.py
