#!/bin/sh
# run the app's exposure-sweep benchmark on an image and print the report
# (DARKROOM_BENCH_MODE=zoom: a pinch and pan gesture sweep instead,
# DARKROOM_BENCH_MODE=curve: a point of tone curve dragged up and down,
# DARKROOM_BENCH_MODE=settle: time to the full-resolution frame after a
# pinch to 100%, a pan there and edits after each).
# DARKROOM_BENCH_WINDOW=full runs it full screen, DARKROOM_BENCH_FILM=1
# with spektrafilm on, DARKROOM_BENCH_ZOOM=actual at 100%,
# DARKROOM_BENCH_DRAG=<op>.<field> that setting dragged instead of exposure
# (contrastntexture.gain_shadows), DARKROOM_BENCH_PANE=adjust|modules with
# the inspector open there (headless only)
# the app pins its canvas to EditorModel.benchViewport (900x600 pt) first,
# and runs are comparable whatever size the window was left at
# the app is launched through run.sh; if it dies before reporting, the
# crashing thread of its newest crash report is printed and this fails, so
# a crash cannot pass for a slow start. timeout in seconds via TIMEOUT
#
# by default it runs headless: the app starts in the background with its
# automation channel (apple/scripts/appstate), never takes the focus, and
# the benchmark runs through the channel. "frames from the engine" is then
# the number to compare; "image updates on screen" depends on whether the
# window could be seen (the report says), since a covered window presents
# little or nothing. `bench.sh --interactive <image>` is the old path, in
# front, for on-screen frame rate and edit-to-screen latency; it takes the
# screen for about 15 s (a minute and more on a cold first launch), and
# full screen (DARKROOM_BENCH_WINDOW=full) needs it
set -e
cd "$(dirname "$0")"
interactive=
if [ "$1" = --interactive ]; then interactive=1; shift; fi
[ -f "$1" ] || { echo "usage: $0 [--interactive] <image>" >&2; exit 64; }
if [ -z "$interactive" ] && [ "$DARKROOM_BENCH_WINDOW" = full ]; then
  echo "full screen takes the screen: run bench.sh --interactive" >&2
  exit 64
fi
# the app writes the user's preferences: all of them are put back at the end
[ -n "$PREFERENCES_KEPT" ] || exec scripts/keep-prefs ./bench.sh ${interactive:+--interactive} "$@"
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

if [ -z "$interactive" ]; then
  appstate=scripts/appstate
  echo "headless: the app runs in the background and does not take the focus" >&2
  # each step checks that the app is still alive, so that a crash shows its
  # stack instead of a timeout
  crashed() {
    running && return 1
    sleep 2
    latest=$(latest_crash || true)
    echo "FAILED: the app exited without a report" >&2
    [ -n "$latest" ] && [ "$latest" != "$before" ] && echo "crash report: $reports/$latest" >&2
    return 0
  }
  if ! APPSTATE_TIMEOUT=$timeout $appstate launch "$1" >"$report.launch"; then
    cat "$report.launch" >&2
    crashed || true
    pkill -f "^$exe" || true
    exit 1
  fi
  args=
  case "$DARKROOM_BENCH_MODE" in zoom|curve|settle) args="$DARKROOM_BENCH_MODE" ;; esac
  if [ "$DARKROOM_BENCH_FILM" = 1 ]; then args="$args film"; fi
  if [ "$DARKROOM_BENCH_ZOOM" = actual ]; then args="$args actual"; fi
  if [ -n "$DARKROOM_BENCH_DRAG" ]; then args="$args $DARKROOM_BENCH_DRAG"; fi
  if [ -n "$DARKROOM_BENCH_PANE" ]; then
    $appstate mode "$DARKROOM_BENCH_PANE" >/dev/null
    # its rows go in over the next second
    sleep 2
    $appstate wait settled --timeout 30 >/dev/null
  fi
  status=0
  $appstate bench $args || status=$?
  if [ $status -ne 0 ]; then crashed || true; fi
  rm -f "$report.launch"
  pkill -f "^$exe" || true
  exit $status
fi

echo "interactive: the app comes to the front and needs the screen for about 15 s; do not use the computer meanwhile" >&2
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
