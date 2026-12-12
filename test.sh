#!/bin/bash
# test.sh mover|straggler — install a SlayZone test build, let it update itself through
# this repo's releases, check the result. Runs on a clean CI Mac.
set -uo pipefail
SCENARIO=$1
A=/Applications/SlayZone.app
W=/tmp/move
mkdir -p "$W"
ARCH=$( [ "$(uname -m)" = arm64 ] && echo arm64 || echo x64 )
ZIP=$( [ "$ARCH" = arm64 ] && echo SlayZone-arm64.zip || echo SlayZone-x64.zip )
PID=
fail() { echo "FAIL: $*"; exit 1; }
id_of() { plutil -extract CFBundleIdentifier raw "$A/Contents/Info.plist"; }
ver_of() { plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist"; }
state() { echo "--- installed: $(id_of) v$(ver_of)"; }

launch() { # launch <log name>
  "$A/Contents/MacOS/SlayZone" > "$W/$1.log" 2>&1 &
  PID=$!
  echo "launched pid $PID -> $1.log"
}
wait_for() { # wait_for <log> <pattern> <seconds>
  local i=0
  until grep -q "$2" "$W/$1.log" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -gt "$3" ] && { tail -40 "$W/$1.log"; fail "timeout waiting for '$2' in $1.log"; }
    kill -0 "$PID" 2>/dev/null || { tail -40 "$W/$1.log"; fail "app exited while waiting for '$2'"; }
    sleep 1
  done
  echo "saw: $2"
}
quit_app() { # graceful quit (SIGTERM → Electron app.quit → will-quit)
  kill -TERM "$PID"
  local i=0
  while kill -0 "$PID" 2>/dev/null; do i=$((i + 1)); [ "$i" -gt 60 ] && fail "app did not quit"; sleep 1; done
  echo "app quit"
}
wait_installed() { # wait_installed <id> <version> <seconds>
  local i=0
  until [ "$(id_of 2>/dev/null)" = "$1" ] && [ "$(ver_of 2>/dev/null)" = "$2" ]; do
    i=$((i + 1)); [ "$i" -gt "$3" ] && { state; fail "expected $1 v$2"; }
    sleep 1
  done
  state
}

gh release download "$( [ "$SCENARIO" = straggler ] && echo v98.0.0 || echo v99.0.0 )" -p "$ZIP" -D /tmp/movestart || fail download
ditto -x -k "/tmp/movestart/$ZIP" /Applications/ || fail unzip
state
xattr -l "$A" | head -3

# 1. First boot of the starting version: creates its data + keychain items.
launch boot1
sleep 25
kill -0 "$PID" 2>/dev/null || { cat "$W/boot1.log"; fail "first boot died"; }
echo "marker" > "$HOME/Library/Application Support/SlayZone/move-test-marker.txt" || true
ls "$HOME/.slayzone/stable" > "$W/slayzone-stable-before.txt" 2>&1 || true

if [ "$SCENARIO" = straggler ]; then
  # Old app (no mover) reads latest-mac.yml = bridge → v99.0.0 (same id, Squirrel).
  wait_for boot1 "squirrel: staged and ready" 600
  quit_app
  wait_installed com.slayzone.app 99.0.0 120
  launch boot2
  STEP=boot2
else
  STEP=boot1
fi

# 2. The mover release finds the new-id build in zone-latest-mac.yml and stages it.
wait_for "$STEP" 'bundle-move {"result":"staged"' 600
grep -q "squirrel error\|Could not locate update bundle" "$W/$STEP.log" && fail "Squirrel saw the new-id update"
quit_app
grep -q '"result":"swap-on-quit"' "$W/$STEP.log" || { tail -40 "$W/$STEP.log"; fail "no swap-on-quit"; }
grep "quit did not reach will-quit" "$W/$STEP.log" && echo "note: quit watchdog fired (force exit)"
grep "keychain-handover\|\"keychain\":" "$W/$STEP.log"
grep -q '"keychain":"done"' "$W/$STEP.log" || fail "keychain not handed over"
wait_installed zone.slay.app 99.0.1 120

# 3. The moved app: signature, passkeys, boots, same data.
codesign --verify --deep --strict "$A" || fail "signature"
codesign -d --entitlements - --xml "$A" 2>/dev/null | grep -q "zone.slay.app.webauthn" || fail "no passkeys group"
acl() { security dump-keychain -a ~/Library/Keychains/login.keychain-db 2>/dev/null | grep -A40 '"SlayZone Safe Storage"' | head -60 > "$W/acl-$1.txt"; echo "acl-$1: $(grep -c . "$W/acl-$1.txt") lines"; }
acl before-new
launch boot-new
for t in 5 12 20 30; do sleep $((t - ${last:-0})); last=$t
  screencapture -x "$W/boot-new-${t}s.png" 2>/dev/null || true
  echo "t=${t}s SecurityAgent: $(pgrep -l SecurityAgent | tr '\n' ' ')"
done
grep -q "keychain has not answered" "$W/boot-new.log" && fail "keychain prompt in the moved app"
ls "$W"/*.png >/dev/null 2>&1 && pgrep -q SecurityAgent && echo "note: SecurityAgent running (see screenshots)"
grep -q "key cannot be read\|new key minted" "$W/boot-new.log" && fail "moved app lost the old key"
echo "keychain: answered, no prompt, old key read"
sleep 10
acl after-new
kill -0 "$PID" 2>/dev/null || { cat "$W/boot-new.log"; fail "moved app died at boot"; }
grep -q "Touch ID authenticator on" "$W/boot-new.log" && echo "passkeys: Touch ID authenticator on" || echo "WARN: no passkeys line"
grep -c "\[updater\]" "$W/boot-new.log" || true
[ "$(cat "$HOME/Library/Application Support/SlayZone/move-test-marker.txt" 2>/dev/null)" = marker ] || fail "userData marker lost"
ls "$HOME/.slayzone/stable" > "$W/slayzone-stable-after.txt" 2>&1 || true
diff "$W/slayzone-stable-before.txt" "$W/slayzone-stable-after.txt" && echo "~/.slayzone/stable: same entries"
security dump-keychain -a ~/Library/Keychains/login.keychain-db 2>/dev/null | grep -B2 -A2 "zone.slay.app\"" | head -20 > "$W/keychain-acl.txt" || true
pgrep -fl "SlayZone" > "$W/processes.txt" || true
cat "$W/processes.txt"
kill -TERM "$PID"; sleep 70; kill -0 "$PID" 2>/dev/null && { echo "WARN: moved app still running 70s after quit"; kill -9 "$PID"; }
ls -d "$TMPDIR"slz-bundle-move-* 2>/dev/null && fail "stage dir left behind"
echo "PASS: $SCENARIO"
