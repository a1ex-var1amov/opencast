#!/bin/zsh -l
# Which part of a launch makes macOS keep OpenCast's windows off screen? It happens in some
# launches only, so each variant leaves one part out and is started until a window stays
# hidden. A variant whose windows always show points at the part it leaves out.
cd "$(dirname "$0")"
APP="$HOME/Applications/OpenCast.app"
[ -d "$APP" ] || { echo "no $APP: run ./build-app.command first"; exit 1; }
OUT="$PWD/target/tests/launch"
rm -rf "$OUT" && mkdir -p "$OUT"
TRIES=10
pkill -x OpenCast 2>/dev/null
sleep 1

# Sets RESULT to "shown <pid>" or "hidden <pid>".
launch() {
  rm -f "$OUT/answer"
  open -W -n --env OPENCAST_WINDOW_TRIAL="omit:$1" --stdout "$OUT/answer" "$APP"
  RESULT=$(tail -1 "$OUT/answer" 2>/dev/null)
  [ -n "$RESULT" ] || RESULT="no-answer 0"
}

# What macOS logged for one launch, without times, addresses and numbers, so two compare.
messages() {
  /usr/bin/log show --last 6s --info --debug --style compact --predicate \
    "processID == $1 AND subsystem BEGINSWITH 'com.apple'" 2>/dev/null |
    tail -n +2 | sed -E 's/^[^[]*\[[^]]*\] //; s/0x[0-9a-f]+/X/g; s/[0-9]+/N/g' | cut -c1-200 | sort -u
}

echo "== macOS $(sw_vers -productVersion), source $(git log -1 --format=%h 2>/dev/null) =="
echo "== Whole launch, 8 times =="
line=""
for n in {1..8}; do
  launch none
  line+=" ${RESULT% *}"
  file="$OUT/${RESULT% *}.log"
  [ -s "$file" ] || messages "${RESULT##* }" >"$file"
done
echo " $line"

echo "== One part left out, until a window stays hidden (at most $TRIES launches each) =="
for part in launcher content focus material ax settings awake switcher clipboard menubar search icons \
  "settings,clipboard,menubar,search,icons,ax"; do
  shown=0
  for n in {1..$TRIES}; do
    launch "$part"
    [ "${RESULT% *}" = shown ] || break
    shown=$((shown + 1))
  done
  if [ "$shown" -eq "$TRIES" ]; then
    echo "  ALWAYS SHOWN ($shown of $TRIES) without $part"
  else
    echo "  ${RESULT% *} on launch $((shown + 1)) without $part"
  fi
done

if [ -s "$OUT/shown.log" ] && [ -s "$OUT/hidden.log" ]; then
  echo "== Logged only when the window was hidden =="
  comm -13 "$OUT/shown.log" "$OUT/hidden.log" | head -25
  echo "== Logged only when it was shown =="
  comm -23 "$OUT/shown.log" "$OUT/hidden.log" | head -25
fi
open "$APP"
echo "== Done, OpenCast is open again =="
