#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LEAN_NUM_THREADS="${LEAN_NUM_THREADS:-4}"
lake build
lake env lean -DwarningAsError=true tests/Examples.lean
lake env lean -DwarningAsError=true tests/Audit.lean
lake env leanchecker Prague Main
python3 tests/test_cli.py
python3 tests/test_certificates.py
python3 tests/test_production.py
python3 tests/test_electra.py
python3 tests/test_queue.py
python3 -S tests/test_fork.py
