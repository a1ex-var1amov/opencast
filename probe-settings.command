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
  macos/WindowTrial.swift macos/IslandPanel.swift macos/OverlayPanelPolicy.swift macos-tests/window-trial.swift -o target/tests/window-trial &&
  ./target/tests/window-trial
echo "== The same, with a launcher panel opened first =="
./target/tests/window-trial panel-first
echo "== Running before =="
running || echo "  none"

pkill -x OpenCast 2>/dev/null
sleep 1
trial() {
  rm -f target/tests/launch-trial.txt
  open -W -n --env OPENCAST_WINDOW_TRIAL="$1" --stdout "$PWD/target/tests/launch-trial.txt" "$APP"
  cat target/tests/launch-trial.txt 2>/dev/null || echo "  no answer"
}
echo "== OpenCast, launcher as its first window (4 launches) =="
for n in 1 2 3 4; do trial launcher-first; done
echo "== OpenCast with the fix (4 launches) =="
for n in 1 2 3 4; do trial fixed; done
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
echo "== Slow steps and errors since the restart =="
cat "$LOGS"/opencast.log*(N) /dev/null | tail -n +"$((BEFORE + 1))" | grep -E 'WARN|ERROR' | cut -c1-420 | tail -40
echo "== Done. Is the Settings window visible on your screen now? =="
