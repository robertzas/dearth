#!/usr/bin/env bash
# Runs the Playwright web E2E suite (SPEC §16.1) against a fresh test Hub.
#
#   tool/e2e.sh                       # build web (if stale) + all projects
#   tool/e2e.sh --project=wall-l      # extra args go to `playwright test`
#   SKIP_BUILD=1 tool/e2e.sh          # reuse apps/dearth_app/build/web
#   CHROME_PATH=/usr/bin/google-chrome-stable tool/e2e.sh   # use a system Chrome
#   tool/e2e.sh --shard=2/16          # a sixteenth of the suite (CI runs sixteen)
#   DEARTH_HUB_BIN=…/bin/dearth_hub   # a compiled Hub instead of `dart run` (CI)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  "$ROOT/tool/build_web.sh"
fi
cd "$ROOT/e2e"
[[ -d node_modules ]] || npm ci --no-audit --no-fund
if [[ -z "${CHROME_PATH:-}" ]]; then npx playwright install chromium >/dev/null; fi
# Locally pick a free port so two runs (or another Hub on 18400) don't collide.
if [[ -z "${DEARTH_E2E_PORT:-}" && -z "${DEARTH_E2E_URL:-}" ]]; then
  DEARTH_E2E_PORT="$(node -e 'const net=require("net");const s=net.createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close();});')"
  export DEARTH_E2E_PORT
fi
exec npx playwright test "$@" 
