#!/bin/bash
# kc-test.sh — can the old-id app let the new-id app read its keychain item without a prompt?
# A = old id (creates the item like Electron safeStorage), B = new id, C = another binary signed with A's id.
set -uo pipefail
W=/tmp/kc; mkdir -p "$W" /tmp/kcstage
ditto -x -k A.zip /Applications/ && ditto -x -k C.zip /tmp/kcother/ && ditto -x -k B.zip /tmp/kcstage/
A=/Applications/A.app/Contents/MacOS/kc
C=/tmp/kcother/C.app/Contents/MacOS/kc
BSTAGE=/tmp/kcstage/B.app; BFINAL=/Applications/B.app
n=0
run() { # run <label> <binary> <args...>
  local label=$1; shift; n=$((n + 1))
  "$@" > "$W/out" 2>&1 &
  local pid=$! i=0
  while kill -0 $pid 2>/dev/null && [ $i -lt 30 ]; do sleep 0.5; i=$((i + 1)); done
  if kill -0 $pid 2>/dev/null; then
    screencapture -x "$W/$n-$label.png" 2>/dev/null || true
    kill -9 $pid; killall SecurityAgent 2>/dev/null; sleep 2
    echo "RESULT $label: BLOCKED (prompt) — screenshot $n-$label.png"
  else
    wait $pid; echo "RESULT $label: done in ~$((i / 2))s: $(cat "$W/out" | tr '\n' ' ')"
  fi
}
security show-keychain-info ~/Library/Keychains/login.keychain-db 2>&1 | head -2

EXP=${1:-all}
if [ "$EXP" = all ] || [ "$EXP" = e1 ]; then
echo "== E0 control: B reads A's item"
run e0-create $A create s0
run e0-B-read "$BSTAGE/Contents/MacOS/kc" read s0

echo "== E1: A adds B (at stage path) to the item's ACL; B moved to /Applications; B reads"
run e1-create $A create s1
run e1-acl-before $A acl s1
run e1-grant $A grant s1 "$BSTAGE"
run e1-acl-after $A acl s1
mv "$BSTAGE" "$BFINAL"
run e1-B-read "$BFINAL/Contents/MacOS/kc" read s1
run e1-A-read $A read s1

fi
mv "$BSTAGE" "$BFINAL" 2>/dev/null || true
if [ "$EXP" = all ] || [ "$EXP" = e2 ]; then
echo "== E2: A re-creates the item with access [A, B]; B reads"
run e2-create $A create s2
run e2-recreate $A recreate s2 "$BFINAL"
run e2-acl $A acl s2
run e2-B-read "$BFINAL/Contents/MacOS/kc" read s2
run e2-A-read $A read s2

fi
if [ "$EXP" = all ] || [ "$EXP" = e3 ]; then
echo "== E3: C (other binary, A's id) reads A's item"
run e3-create $A create s3
run e3-C-read $C read s3
run e3-C-grant $C grant s3 "$BFINAL"
run e3-B-read "$BFINAL/Contents/MacOS/kc" read s3
fi
