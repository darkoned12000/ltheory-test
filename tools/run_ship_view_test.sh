#!/usr/bin/env bash
# Ship View NodeGraph integration smoke test.
set -euo pipefail
cd "$(dirname "$0")/.."

PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import configure
raise SystemExit(configure.run_ship_view_integration_test())
PY

echo "SHIP VIEW TEST: PASS"
