#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_ROOT"

FLUTTER_BIN="flutter"
if [[ -x "/home/geonix/Build/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/home/geonix/Build/flutter/bin/flutter"
fi

DART_BIN="dart"
if [[ -x "/home/geonix/Build/flutter/bin/dart" ]]; then
  DART_BIN="/home/geonix/Build/flutter/bin/dart"
fi

RUN_LIVE=false
if [[ "${1:-}" == "--live" ]]; then
  RUN_LIVE=true
elif [[ -n "${1:-}" ]]; then
  echo "Usage: $0 [--live]"
  exit 1
fi

echo "=================================================="
echo "🛡️  [VERIFY ALL] Running Full Local Verification"
echo "=================================================="

echo "🎨 1/2: Client Flutter unit & widget tests..."
(cd "$REPO_ROOT/client" && "$FLUTTER_BIN" test)

echo "📡 2/2: Server Dart unit tests..."
(cd "$REPO_ROOT/server" && "$DART_BIN" test)

if [[ "$RUN_LIVE" == true ]]; then
  echo ""
  echo "🌐 [LIVE SMOKE] Verifying live Myou proxy server health..."
  MYOU_PORT="${MYOU_PORT:-8090}" python3 - <<'PYEOF'
import json, os, sys, urllib.error, urllib.request

port = os.environ.get("MYOU_PORT", "8090")
url = f"http://127.0.0.1:{port}/health"
try:
    with urllib.request.urlopen(url, timeout=5) as resp:
        assert resp.status == 200, f"{url} returned HTTP {resp.status}"
        data = json.loads(resp.read().decode("utf-8"))
except urllib.error.URLError as exc:
    print(f"❌ Live health check failed at {url}: {exc}", file=sys.stderr)
    sys.exit(1)

assert data.get("status") == "ok", f"Unexpected /health payload: {data}"
print(f"✅ Myou proxy server /health OK on port {port}: {data}")
PYEOF
fi

echo "=================================================="
echo "✅ [VERIFY ALL] All local verification checks passed!"
echo "=================================================="
