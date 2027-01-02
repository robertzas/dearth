#!/usr/bin/env bash
# Builds every target this host can build into dist/ (SPEC §16.2). iOS,
# macOS and Windows build on their own runners in CI
# (.github/workflows/build.yml).
#
#   tool/build_all.sh                 # web + linux + android + hub
#   tool/build_all.sh web hub         # just these
#   tool/build_all.sh --hub-image     # also the Hub Docker image (dearth-hub:dev)
#
# Targets: web, linux, android, hub. Outputs are named
# dearth-<version>-<target>.* like the GitHub release assets.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/apps/dearth_app"
DIST="$ROOT/dist"
VERSION="$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' "$APP/pubspec.yaml")-local"

targets=()
IMAGE=0
for arg in "$@"; do
  case "$arg" in
    --hub-image) IMAGE=1 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    web|linux|android|hub) targets+=("$arg") ;;
    *) echo "unknown target: $arg" >&2; exit 2 ;;
  esac
done
[[ ${#targets[@]} -eq 0 ]] && targets=(web linux android hub)

step() { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
want() { [[ " ${targets[*]} " == *" $1 "* ]]; }
mkdir -p "$DIST"
cd "$ROOT" && flutter pub get >/dev/null
DEFINES=(--dart-define=DEARTH_VERSION="$VERSION")

if want web || want hub || [[ $IMAGE -eq 1 ]]; then
  step "Web"
  "$ROOT/tool/build_web.sh" "${DEFINES[@]}"
  rm -rf "$DIST/web" && cp -R "$APP/build/web" "$DIST/web"
  (cd "$DIST/web" && rm -f "$DIST/dearth-$VERSION-web.zip" && zip -qr "$DIST/dearth-$VERSION-web.zip" .)
fi

if want linux; then
  step "Linux desktop"
  (cd "$APP" && flutter build linux --release "${DEFINES[@]}")
  tar -czf "$DIST/dearth-$VERSION-linux-x64.tar.gz" -C "$APP/build/linux/x64/release/bundle" .
fi

if want android; then
  if [[ -z "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ]]; then
    echo "Skipping Android: no ANDROID_HOME" >&2
  else
    step "Android APKs (armeabi-v7a for the frame, arm64-v8a, x86_64)"
    (cd "$APP" && flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64,android-x64 "${DEFINES[@]}")
    for abi in armeabi-v7a arm64-v8a x86_64; do
      cp "$APP/build/app/outputs/flutter-apk/app-$abi-release.apk" "$DIST/dearth-$VERSION-android-$abi.apk"
    done
  fi
fi

if want hub; then
  step "Hub bundle (binary + web app)"
  out="$ROOT/tool/.work/hub-build"
  # Build with the same Hub-only workspace and pinned lockfile as CI's Hub job
  # (.github/actions/hub-build) and the Dockerfile (OPS-6). Staging a copy keeps
  # the root Flutter workspace's pubspec.yaml/pubspec.lock and .dart_tool
  # untouched while `dart pub get --enforce-lockfile` resolves exactly the
  # versions the released Hub uses.
  stage="$ROOT/tool/.work/hub-workspace"
  trap 'rm -rf "$stage"' EXIT
  rm -rf "$out" "$stage"
  mkdir -p "$stage/packages" "$stage/hub"
  cp "$ROOT/analysis_options.yaml" "$stage/"
  cp "$ROOT/hub/pubspec.workspace.yaml" "$stage/pubspec.yaml"
  cp "$ROOT/tool/hub-build/pubspec.lock" "$stage/pubspec.lock"
  cp -R "$ROOT/packages/dearth_core" "$ROOT/packages/dearth_integrations" "$stage/packages/"
  cp -R "$ROOT/hub/dearth_hub" "$stage/hub/"
  rm -rf "$stage/packages/dearth_core/.dart_tool" "$stage/packages/dearth_integrations/.dart_tool" "$stage/hub/dearth_hub/.dart_tool"
  (cd "$stage" && dart pub get --enforce-lockfile && cd hub/dearth_hub && dart build cli -o "$out")
  rm -rf "$stage"
  printf '%s\n' "$VERSION" > "$out/bundle/VERSION"
  cp -r "$DIST/web" "$out/bundle/web"
  cp "$ROOT/LICENSE" "$ROOT/compose.yml" "$ROOT/.env.example" "$out/bundle/"
  tar -czf "$DIST/dearth-hub-$VERSION-linux-$(uname -m).tar.gz" -C "$out/bundle" .
fi

if [[ $IMAGE -eq 1 ]]; then
  step "Hub image"
  docker build --build-arg VERSION="$VERSION" -t dearth-hub:dev "$ROOT"
fi

printf '\n\033[1;32mBuilt into %s:\033[0m\n' "$DIST"
for entry in "$DIST"/*; do
  [ -e "$entry" ] || continue
  [ "${entry##*/}" = web ] || printf '  %s\n' "${entry##*/}"
done
