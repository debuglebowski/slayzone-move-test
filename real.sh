#!/bin/bash
# real.sh control|dirhelper — the REAL published v0.47.0 updates itself to v0.48.0
# (debuglebowski/slayzone feeds) on a clean CI Mac. `dirhelper` runs macOS's own
# $TMPDIR cleaner after the move is staged, before the quit.
set -uo pipefail
SCENARIO=$1
A=/Applications/SlayZone.app
W=/tmp/move
mkdir -p "$W"
ARCH=$( [ "$(uname -m)" = arm64 ] && echo arm64 || echo x64 )
export TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)"   # what launchd gives a GUI app
echo "TMPDIR=$TMPDIR  macOS $(sw_vers -productVersion)  now $(date)"
PID=
fail() { echo "FAIL: $*"; exit 1; }
state() { echo "--- $A: id=$(plutil -extract CFBundleIdentifier raw "$A/Contents/Info.plist" 2>&1) v=$(plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist" 2>&1) files=$(find "$A" -type f 2>/dev/null | wc -l | tr -d ' ') dirs=$(find "$A" -type d 2>/dev/null | wc -l | tr -d ' ') links=$(find "$A" -type l 2>/dev/null | wc -l | tr -d ' ')"; }
stage_state() { for s in "$TMPDIR"slz-bundle-move-*; do [ -d "$s" ] || { echo "--- no stage dir"; continue; }
  echo "--- stage $s: files=$(find "$s" -type f | wc -l | tr -d ' ') dirs=$(find "$s" -type d | wc -l | tr -d ' ') links=$(find "$s" -type l | wc -l | tr -d ' ')"
  for f in Contents/Info.plist Contents/MacOS/SlayZone; do stat -f "    B=%SB A=%Sa M=%Sm  %N" "$s/SlayZone.app/$f" 2>&1 | sed "s|$s/||"; done; done; }
wait_for() { local i=0
  until grep -q "$2" "$W/$1.log" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -gt "$3" ] && { tail -60 "$W/$1.log"; fail "timeout waiting for '$2'"; }
    kill -0 "$PID" 2>/dev/null || { tail -60 "$W/$1.log"; fail "app exited while waiting for '$2'"; }
    sleep 1
  done; echo "saw: $2"; }
dialog_text() { osascript -e 'tell application "System Events" to tell process "CoreServicesUIAgent" to get value of static texts of every window' 2>&1; }

gh release download v0.47.0 -R debuglebowski/slayzone -p "SlayZone-$ARCH.zip" -D /tmp/start || fail download
ditto -x -k "/tmp/start/SlayZone-$ARCH.zip" /Applications/ || fail unzip
if [ "$SCENARIO" = fixed ]; then
  # Same published app, reading this repo's releases: v0.48.0 here = the published zips
  # re-packed by scripts/release/keep-mac-update-files.mjs.
  sed -i '' 's/^repo: .*/repo: slayzone-move-test/' "$A/Contents/Resources/app-update.yml"
  cat "$A/Contents/Resources/app-update.yml"
fi
state

"$A/Contents/MacOS/SlayZone" > "$W/boot1.log" 2>&1 &
PID=$!
wait_for boot1 'bundle-move {"result":"staged"' 900
echo marker > "$HOME/Library/Application Support/SlayZone/move-test-marker.txt" 2>/dev/null || echo "no userData dir: $(ls "$HOME/Library/Application Support")"
grep "\[updater\]" "$W/boot1.log" | head -20
stage_state

if [ "$SCENARIO" = dirhelper ] || [ "$SCENARIO" = recover ] || [ "$SCENARIO" = fixed ]; then
  echo old > "$TMPDIR/canary-old-file"; touch -t 202612010000 "$TMPDIR/canary-old-file"
  echo "=== running macOS dirhelper (its daily \$TMPDIR clean)"
  launchctl print system/com.apple.bsd.dirhelper 2>&1 | grep -E "state|runs" | head -3
  sudo launchctl kickstart -k system/com.apple.bsd.dirhelper || echo "kickstart failed"
  sleep 30
  launchctl print system/com.apple.bsd.dirhelper 2>&1 | grep -E "state|runs" | head -3
  sudo log show --last 3m --predicate 'process == "dirhelper"' --info --style compact 2>/dev/null | tail -10
  [ -e "$TMPDIR/canary-old-file" ] && echo "CANARY: still there (cleaner did NOT run)" || echo "CANARY: deleted (cleaner ran)"
  stage_state
fi

echo "=== quit by Apple Event (as logout / Migration Assistant quit apps)"
osascript -e 'tell application id "com.slayzone.app" to quit' 2>&1 || true
i=0; while kill -0 "$PID" 2>/dev/null; do i=$((i + 1)); [ "$i" -eq 45 ] && { echo "still running, SIGTERM"; kill -TERM "$PID"; }; [ "$i" -gt 120 ] && fail "app did not quit"; sleep 1; done
echo "app quit after ${i}s"
grep -E '"result":"swap-on|keychain' "$W/boot1.log" | head
sleep 15
echo "=== after quit"
state
find ~/Library/Logs -name bundle-move.log -exec sh -c 'echo "== $1"; cat "$1"' _ {} \;
stage_state
echo "open: $(open "$A" 2>&1 || true)"
sleep 3
osascript -e "tell application \"Finder\" to open (POSIX file \"$A\" as alias)" >/dev/null 2>&1 || true
sleep 4
echo "dialog: $(dialog_text)"
screencapture -x "$W/after-open.png" 2>/dev/null || true
sleep 20
pgrep -fl "SlayZone.app/Contents/MacOS/SlayZone" && echo "RESULT: moved app RUNS" || echo "RESULT: app NOT running"

if [ "$SCENARIO" = recover ]; then
  echo "=== recover: fresh v0.48.0 over the broken app (as a DMG drag-install)"
  pkill -f CoreServicesUIAgent 2>/dev/null || true
  gh release download v0.48.0 -R debuglebowski/slayzone -p "SlayZone-$ARCH.zip" -D /tmp/new || fail download48
  rm -rf "$A" && ditto -x -k "/tmp/new/SlayZone-$ARCH.zip" /Applications/ || fail unzip48
  state
  "$A/Contents/MacOS/SlayZone" > "$W/boot-recover.log" 2>&1 &
  PID=$!
  for t in 5 15 30; do sleep 5; [ $t -gt 5 ] && sleep $((t - 10)); screencapture -x "$W/recover-${t}s.png" 2>/dev/null || true; echo "t~${t}s SecurityAgent: $(pgrep -l SecurityAgent | tr '\n' ' ')"; done
  grep -E "keychain|key cannot be read|new key minted|Safe Storage" "$W/boot-recover.log" | head -10
  kill -0 "$PID" 2>/dev/null && echo "RESULT: reinstalled app RUNS" || { tail -30 "$W/boot-recover.log"; echo "RESULT: reinstalled app died"; }
  [ "$(cat "$HOME/Library/Application Support/SlayZone/move-test-marker.txt" 2>/dev/null)" = marker ] && echo "userData marker kept" || echo "userData marker MISSING"
fi
