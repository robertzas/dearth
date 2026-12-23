#!/usr/bin/env bash
# Builds the web app the way the Hub serves it (SPEC §12.10): the renderer and
# the fallback fonts beside the app instead of on Google's servers, and a .br
# and .gz copy of every file worth compressing. CI, tool/e2e.sh and
# tool/build_all.sh all build with it.
#
#   tool/build_web.sh                                     # → apps/dearth_app/build/web
#   tool/build_web.sh --dart-define=DEARTH_VERSION=v1.2.3 # extra arguments go to `flutter build web`
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/tool/web_assets.sh"
cd "$ROOT/apps/dearth_app"
flutter build web --release --no-wasm-dry-run --no-web-resources-cdn "$@"
node "$ROOT/tool/web_finish.mjs" build/web
