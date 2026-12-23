#!/usr/bin/env bash
# How heavy the frames of opening Calendar, paging a week and opening Month
# are, on this Linux desktop (docs/performance.md): the app compiled ahead of
# time at the kitchen frame's size and tier, on the perf gate's 300 events, under
# a virtual display. Not the frame's milliseconds, but the same proportions, and
# steadier than the web check: compare two builds side by side.
#
#   tool/calendar_probe.sh build DIR     # compile this tree's probe into DIR (~1.5 min)
#   tool/calendar_probe.sh DIR [DIR2]    # run one build, or two against each other (~1.5 min)
#
# Prints the median and the range of each step's heaviest frame, in ms, then of
# all its frames together (`open_all`: spreading work must not add much to it),
# what the week and the month are made of, and the last round frame by frame.
# The ms are what the UI thread computed, but run it with nothing else going:
# only the numbers of one run compare, and a busy computer widens their ranges.
# "open" and "page" paint a week not seen before, "back" opens the last one again.
# Needs xvfb-run, xdotool and four cores.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ $# -ge 1 && "$1" != -h && "$1" != --help ]] || { sed -n '2,17p' "$0"; exit 0; }
if [[ "$1" == build ]]; then
  out="${2:?where to put the build}"
  [[ ! -e "$out" || -x "$out/dearth" ]] || { echo "$out exists and isn't a probe build" >&2; exit 2; }
  cd "$ROOT/apps/dearth_app"
  flutter build linux --profile -t integration_test/calendar_probe.dart
  rm -rf "$out"
  cp -r build/linux/x64/profile/bundle "$out"
  exit
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dearth-calendar-probe.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
probe() { # bundle cores log: its own home, so it never sees an installed Dearth's data
  local home
  home="$(mktemp -d "$WORK/home.XXXX")"
  env HOME="$home" XDG_DATA_HOME="$home/d" XDG_CONFIG_HOME="$home/c" XDG_CACHE_HOME="$home/k" GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 \
    timeout 100 taskset -c "$2" xvfb-run -a -s '-screen 0 1777x1000x24' bash -c '
      "$0/dearth" & app=$!
      for _ in $(seq 100); do
        sleep 0.1
        for w in $(xdotool search --onlyvisible --name . 2>/dev/null); do xdotool windowmove "$w" 0 0 windowsize "$w" 1777 1000 2>/dev/null; done
      done
      wait $app' "$1" >"$3" 2>&1 || true
  grep -aq PROBE_DONE "$3" || { echo "the probe in $1 didn't finish:" >&2; grep -a -m1 -A25 'EXCEPTION CAUGHT' "$3" >&2 || tail -20 "$3" >&2; return 1; }
}
A="$(realpath "$1")" B="$(realpath "${2:-$1}")"
# Twice, with the cores swapped. The last four: tool/web_perf.sh takes the first two.
n=$(nproc)
[[ $n -ge 4 ]] || { echo "needs four cores" >&2; exit 2; }
one="$((n - 4)),$((n - 3))" two="$((n - 2)),$((n - 1))"
for round in 1 2; do
  [[ $round == 1 ]] && cores=("$one" "$two") || cores=("$two" "$one")
  probe "$A" "${cores[0]}" "$WORK/a$round.log" & first=$!
  sleep 2 # xvfb-run picks its display number by looking for a free one
  probe "$B" "${cores[1]}" "$WORK/b$round.log" & second=$!
  wait $first
  wait $second
done
python3 - "$WORK" "$1" "${2:-}" <<'PY'
import re, sys
work, a, b = sys.argv[1:]
def read(*names):
    steps = {}
    for n in names:
        for step, ms in re.findall(r'PROBE (\w+): ([\d. ]+)', open(f'{work}/{n}.log', errors='replace').read()):
            steps.setdefault(step, []).extend(map(float, ms.split()))
    return steps
def show(v):
    return f'{sorted(v)[len(v) // 2]:.1f} ({min(v):.1f}–{max(v):.1f})'
x, y = (read('a1', 'a2'), read('b1', 'b2')) if b else (read('a1', 'a2', 'b1', 'b2'), None)
print(f'heaviest frame, ms: median (range)\n{"step":<10}{a:<28}{b}')
for k in x:
    print(f'{k:<10}{show(x[k]):<28}{show(y[k]) if y else ""}')
for n in ('a1', 'b1') if b else ('a1',):
    for line in re.findall(r'PROBE ((?:widgets in|frames of) .*)', open(f'{work}/{n}.log', errors='replace').read()):
        print((a if n == 'a1' else b) + ':', line)
PY
