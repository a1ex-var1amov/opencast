#!/bin/zsh -l
# How often do OpenCast's windows stay off screen after a launch? Starts OpenCast many times
# as it is, then with every screenshot read again, which is the launch that failed most. See
# macos/LaunchTrial.swift.
cd "$(dirname "$0")"
APP="$HOME/Applications/OpenCast.app"
[ -d "$APP" ] || { echo "no $APP: run ./build-app.command first"; exit 1; }
OUT="$PWD/target/tests/launch"
mkdir -p "$OUT"
: >"$OUT/hidden.log"
pkill -x OpenCast 2>/dev/null
sleep 1

# Sets RESULT to "shown <pid>" or "hidden <pid>".
launch() {
  : >"$OUT/answer"
  open -W -n --env OPENCAST_WINDOW_TRIAL="omit:$1" --stdout "$OUT/answer" "$APP"
  RESULT=$(tail -1 "$OUT/answer" 2>/dev/null)
  [ -n "$RESULT" ] || RESULT="no-answer 0"
}

count() { # <label> <launches> <parts left out>
  local shown=0 silent=0
  for n in {1..$2}; do
    launch "$3"
    case "${RESULT% *}" in
    shown) shown=$((shown + 1)) ;;
    hidden)
      # Keep what macOS logged for the first launch that failed.
      [ -s "$OUT/hidden.log" ] || /usr/bin/log show --last 8s --info --debug --style compact --predicate \
        "processID == ${RESULT##* } AND subsystem == 'com.apple.AppKit' AND (eventMessage CONTAINS 'deferred IPC' OR eventMessage CONTAINS 'SPRoundedWindow' OR eventMessage CONTAINS 'conditionally')" \
        2>/dev/null | tail -n +2 | cut -c12-230 >"$OUT/hidden.log"
      ;;
    *) silent=$((silent + 1)) ;;
    esac
  done
  echo "  shown in $shown of $2: $1$([ "$silent" -gt 0 ] && echo " ($silent gave no answer)")"
}

echo "== macOS $(sw_vers -productVersion), source $(git log -1 --format=%h 2>/dev/null) =="
count "normal launch" 12 none
count "every screenshot read again" 15 knownshots
count "the same, without the two earlier changes" 15 knownshots,fixtext,fixclip
echo "== What macOS logged in the first launch that failed =="
head -20 "$OUT/hidden.log"
open "$APP"
echo "== Done, OpenCast is open again =="
