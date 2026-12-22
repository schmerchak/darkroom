#!/bin/sh
# run the app's exposure-sweep benchmark on an image and print the report
# (DARKROOM_BENCH_MODE=zoom: a pinch and pan gesture sweep instead,
# DARKROOM_BENCH_MODE=curve: a point of tone curve dragged up and down).
# DARKROOM_BENCH_WINDOW=full runs it full screen, DARKROOM_BENCH_FILM=1
# with spektrafilm on, DARKROOM_BENCH_ZOOM=actual at 100%
# the app pins its canvas to EditorModel.benchViewport (900x600 pt) first,
# and runs are comparable whatever size the window was left at
# the app is launched through run.sh; if it dies before reporting, the
# crashing thread of its newest crash report is printed and this fails, so
# a crash cannot pass for a slow start. timeout in seconds via TIMEOUT
set -e
cd "$(dirname "$0")"
[ -f "$1" ] || { echo "usage: $0 <image>" >&2; exit 64; }
timeout=${TIMEOUT:-240}
report=$(mktemp -t darkroom-bench)
rm -f "$report"
reports="$HOME/Library/Logs/DiagnosticReports"
# this build's process and crash reports, by path: other apps are named
# Darkroom too
exe="$PWD/.build/Darkroom.app/Contents/MacOS/Darkroom"
running() { pgrep -f "^$exe" >/dev/null; }
latest_crash() {
  for f in $(ls -t "$reports" | grep '^Darkroom'); do
    grep -q "$exe" "$reports/$f" && { echo "$f"; return; }
  done
}
# with no crash report from this build latest_crash fails, and set -e
# would end the script there without a word
before=$(latest_crash || true)

DARKROOM_BENCH="$report" ./run.sh "$1" >/dev/null
# the app may take a moment to appear after open returns
for i in $(seq 1 50); do running && break; sleep 0.1; done

elapsed=0
while [ ! -s "$report" ]; do
  if ! running; then
    sleep 2 # the crash report is written after the process is gone
    latest=$(latest_crash || true)
    echo "FAILED: the app exited after ${elapsed}s without a report" >&2
    if [ -n "$latest" ] && [ "$latest" != "$before" ]; then
      echo "crash report: $reports/$latest" >&2
      python3 -I - "$reports/$latest" >&2 <<'PY'
import json, sys
text = open(sys.argv[1]).read()
body = json.loads(text[text.index('\n') + 1:])
exc = body.get('exception', {})
print(exc.get('type'), exc.get('subtype', ''), body.get('asi', ''))
images = body['usedImages']
for thread in body['threads']:
    if thread.get('triggered'):
        for f in thread['frames'][:15]:
            print('  ', images[f['imageIndex']].get('name', '?'), f.get('symbol', '?'),
                  f.get('sourceFile', ''), f.get('sourceLine', ''))
PY
    fi
    exit 1
  fi
  if [ "$elapsed" -ge "$timeout" ]; then
    echo "FAILED: no report after ${timeout}s, the app is still running" >&2
    pkill -f "^$exe" || true
    exit 2
  fi
  sleep 1
  elapsed=$((elapsed + 1))
done
cat "$report"
rm -f "$report"
pkill -f "^$exe" || true
