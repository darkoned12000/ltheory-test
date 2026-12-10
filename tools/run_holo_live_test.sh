#!/usr/bin/env bash
# Live F10 Holo NodeGraph integration smoke test.
set -euo pipefail
cd "$(dirname "$0")/.."

PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import configure
raise SystemExit(configure.run_holo_live_integration_test())
PY

echo "HOLO LIVE TEST: PASS"
