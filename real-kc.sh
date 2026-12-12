#!/bin/bash
# real-kc.sh — real SlayZone: old app makes its "slayzone Safe Storage" item; helper H (signed
# as com.slayzone.app) re-creates it with access [old app, staged new app]; move; boot new app.
set -uo pipefail
W=/tmp/kc; mkdir -p "$W" /tmp/rstage
A=/Applications/SlayZone.app
fail() { echo "FAIL: $*"; exit 1; }
gh release download v99.0.0 -p SlayZone-arm64.zip -D /tmp/rold || fail dl-old
gh release download v99.0.1 -p SlayZone-arm64.zip -D /tmp/rnew || fail dl-new
ditto -x -k /tmp/rold/SlayZone-arm64.zip /Applications/ || fail unzip-old
"$A/Contents/MacOS/SlayZone" > "$W/old.log" 2>&1 & PID=$!
sleep 30; kill -TERM $PID; for i in $(seq 1 40); do kill -0 $PID 2>/dev/null || break; sleep 1; done; kill -9 $PID 2>/dev/null
pkill -9 -f /Applications/SlayZone.app 2>/dev/null; sleep 2
security find-generic-password -s "slayzone Safe Storage" 2>&1 | grep -E '"acct"|"svce"' | tee "$W/item.txt"
ACCT=$(grep '"acct"' "$W/item.txt" | sed 's/.*="\(.*\)"/\1/')
[ -n "$ACCT" ] || fail "no Safe Storage item"
ditto -x -k /tmp/rnew/SlayZone-arm64.zip /tmp/rstage/ || fail unzip-new
chmod +x ./H
run() { # run <label> <cmd...>: BLOCKED if it waits >15s (a prompt)
  local label=$1; shift
  "$@" > "$W/out-$label" 2>&1 & local p=$! i=0
  while kill -0 $p 2>/dev/null && [ $i -lt 30 ]; do sleep 0.5; i=$((i + 1)); done
  if kill -0 $p 2>/dev/null; then screencapture -x "$W/$label.png"; kill -9 $p; echo "RESULT $label: BLOCKED (prompt)"; return 1; fi
  echo "RESULT $label: $(tr '\n' ' ' < "$W/out-$label")"
}
KC_ACCOUNT="$ACCT" run acl-before ./H acl "slayzone Safe Storage"
KC_ACCOUNT="$ACCT" run H-recreate ./H recreate "slayzone Safe Storage" "$A" /tmp/rstage/SlayZone.app || fail "helper prompted"
KC_ACCOUNT="$ACCT" run acl-after ./H acl "slayzone Safe Storage"
mv "$A" /tmp/rprev.app && mv /tmp/rstage/SlayZone.app "$A" || fail swap
echo "installed: $(plutil -extract CFBundleIdentifier raw "$A/Contents/Info.plist")"
"$A/Contents/MacOS/SlayZone" > "$W/new.log" 2>&1 & PID=$!
for t in 5 12 20 30; do sleep $((t - ${last:-0})); last=$t
  screencapture -x "$W/new-${t}s.png" 2>/dev/null || true
  echo "t=${t}s SecurityAgent: $(pgrep -l SecurityAgent | tr '\n' ' ')"
done
grep -E "hub-credentials-key|passkeys|safeStorage|keychain" "$W/new.log"
if grep -q "keychain has not answered" "$W/new.log"; then echo "RESULT new-app: KEYCHAIN BLOCKED"; else echo "RESULT new-app: keychain answered (no prompt)"; fi
kill -9 $PID 2>/dev/null
