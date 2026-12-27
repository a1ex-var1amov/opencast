#!/bin/zsh -l
# Why Settings does not show: restarts the build in ~/Applications, asks it for
# Settings, then prints which copies exist, which one runs, its windows, and the
# slow steps and errors it logged meanwhile.
cd "$(dirname "$0")"
command -v swiftc >/dev/null || { echo "swiftc not found (Xcode command-line tools)"; exit 1; }
APP="$HOME/Applications/OpenCast.app"
[ -d "$APP" ] || { echo "no $APP: run ./build-app.command first"; exit 1; }
mkdir -p target/tests
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  macos-tests/window-probe.swift -o target/tests/window-probe || exit 1

running() { ps -axo pid=,lstart=,comm= | grep '/OpenCast.app/Contents/MacOS/OpenCast$'; }

echo "== macOS $(sw_vers -productVersion), source $(git log -1 --format=%h 2>/dev/null) =="
echo "== Copies on this Mac =="
{ mdfind "kMDItemCFBundleIdentifier == 'dev.opencast.launcher'"; ls -d /Applications/OpenCast.app "$APP" 2>/dev/null; } |
  grep -v "/dist/\|/target/" | sort -u | while read -r copy; do
    echo "  $copy, built $(stat -f %Sm "$copy/Contents/MacOS/OpenCast" 2>/dev/null)"
  done
echo "== Window managers and menu bar tools running =="
ps -axo comm= | sed 's|.*/||' | sort -u |
  grep -iE '^(aerospace|yabai|amethyst|rectangle|hammerspoon|magnet|moom|bettertouchtool|swish|loop|raycast|alttab|borders|sketchybar|bartender|ice|thaw|hidden bar|stay|lasso|divvy|spaceman|omniwm|glazewm|swindler|phoenix|contexts|witch|displaylink)' |
  sed 's/^/  /' || true
echo "  Stage Manager: $(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null || echo 0)"
echo "== Windows a separate test program can show =="
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  macos/WindowTrial.swift macos-tests/window-trial.swift -o target/tests/window-trial &&
  ./target/tests/window-trial
echo "== Running before =="
running || echo "  none"

pkill -x OpenCast 2>/dev/null
sleep 1
echo "== Windows OpenCast can show, one launch step at a time (about 15 s) =="
rm -f target/tests/launch-trial.txt
open -W -n --env OPENCAST_WINDOW_TRIAL=1 --stdout "$PWD/target/tests/launch-trial.txt" "$APP"
cat target/tests/launch-trial.txt
echo "== What macOS logged about those windows =="
/usr/bin/log show --last 40s --style compact --predicate \
  '(process == "OpenCast" OR process == "WindowServer" OR process == "WindowManager") AND eventMessage CONTAINS[c] "opencast" AND eventMessage CONTAINS[c] "window"' 2>/dev/null |
  tail -n +2 | tail -20 | cut -c1-260
LOGS="$HOME/Library/Logs/OpenCast"
BEFORE=$(cat "$LOGS"/opencast.log*(N) /dev/null | wc -l)
open "$APP"
sleep 4
echo "== Running now =="
running || { echo "  OpenCast did not stay open"; tail -5 "$LOGS/panic.log" 2>/dev/null; exit 1; }
PID=$(running | awk 'NR == 1 { print $1 }')
echo "== Windows before Settings =="
./target/tests/window-probe "$PID"
open -a "$APP" "opencast://run/builtin:settings"
for after in 2 4 6 8; do
  sleep 2
  [ "$after" -lt 8 ] || continue # the check inside OpenCast needs the time
  echo "== Windows ${after}s later =="
  ./target/tests/window-probe "$PID"
done
echo "== Where the main thread is =="
sample "$PID" 1 -file target/tests/settings-sample.txt >/dev/null 2>&1
grep -m1 -A12 'com.apple.main-thread' target/tests/settings-sample.txt | cut -c1-150
echo "== Slow steps and errors since the restart =="
cat "$LOGS"/opencast.log*(N) /dev/null | tail -n +"$((BEFORE + 1))" | grep -E 'WARN|ERROR' | tail -30
echo "== Done. Is the Settings window visible on your screen now? =="
