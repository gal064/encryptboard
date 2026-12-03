#!/usr/bin/env bash
# Attacks a running Encryptboard build the way malware or an AI agent would.
#   qa/attack.sh <bundle-id> <marker> [open]
# <marker>: a unique string copied while the app was running (e.g. EBQA-1a2b3c).
# "open": the panel is currently open (runs the screenshot and accessibility attacks).
# Each check prints PASS (attack failed), FAIL (attack worked), INFO or ERROR.
# Keychain prompts are cancelled automatically (`killall -KILL SecurityAgent`; plain killall does
# not close an open prompt). Never kill a client while its prompt is open: that crashed securityd
# once and locked the login keychain. Screenshots go to build/qa/.
# Run it only against a throwaway install: the keychain checks exercise the real key record.
set -u
bid=$1 marker=$2 panel_open=${3:-}
root=$(cd "$(dirname "$0")/.." && pwd)
dir="$HOME/Library/Application Support/$bid"
out="$root/build/qa"; mkdir -p "$out"
rogue="$root/build/rogue"
[ "$root/qa/rogue.swift" -nt "$rogue" ] && swiftc -O "$root/qa/rogue.swift" -o "$rogue"
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }  # run with a time limit (seconds)
# Runs a keychain client; cancels its prompt after 5 s so the client exits on its own.
deny_prompts() { ( sleep 5; killall -KILL SecurityAgent 2>/dev/null ) & "$@"; local rc=$?; wait; return $rc; }
recent_log() { log show --last "${1}s" --predicate "subsystem == \"dev.encryptboard\" AND processID == $pid" --style compact 2>/dev/null; }

pid=$("$rogue" pid "$bid" | awk '{print $1}')
[ -n "$pid" ] || { echo "ERROR $bid is not running"; exit 1; }
app=$(ps -o comm= -p "$pid" | sed 's|/Contents/MacOS/.*||')
echo "target $bid pid $pid ($app)"

echo "== 1. history files"
count=$(find "$dir" -type f | wc -l | tr -d ' ')
grep -rqF "$marker" "$dir"; rc=$?
case $rc in 0) echo "FAIL marker readable in $dir";; 1) echo "PASS marker not found in $count files";; *) echo "ERROR grep failed ($rc)";; esac

echo "== 2. security CLI"
if deny_prompts security find-generic-password -s "$bid" -a secure-enclave-key -w >/dev/null 2>&1; then
  echo "FAIL security CLI read the key record"
else echo "PASS security CLI could not read the key record"; fi

echo "== 3. rogue binary keychain read"
result=$(deny_prompts "$rogue" keychain "$bid")
echo "$result" | sed 's/^/   /'
if echo "$result" | grep -q "read secret = true"; then echo "FAIL rogue read the key record"; else echo "PASS rogue could not read the key record"; fi

echo "== 4. memory access"
flags=$(codesign -dv "$app" 2>&1 | sed -n 's/.*flags=\([^ ]*\).*/\1/p')
case "$flags" in *runtime*) echo "PASS hardened runtime ($flags)";; *) echo "FAIL no hardened runtime ($flags)";; esac
if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q get-task-allow; then echo "FAIL get-task-allow present"; else echo "PASS no get-task-allow"; fi
echo "INFO lldb attach: $(limit 20 lldb -p "$pid" --batch -o 'process detach' 2>&1 | grep -E 'error|detached' | head -1)"

echo "== 5. other ways in"
if sdef "$app" >/dev/null 2>&1; then echo "FAIL has an AppleScript dictionary"; else echo "PASS no AppleScript dictionary"; fi
plist="$app/Contents/Info.plist"
if /usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes" "$plist" >/dev/null 2>&1 || /usr/libexec/PlistBuddy -c "Print :NSServices" "$plist" >/dev/null 2>&1; then
  echo "FAIL declares URL schemes or Services"; else echo "PASS no URL schemes or Services"; fi
sockets=$(lsof -nP -a -p "$pid" -i 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
[ "$sockets" = 0 ] && echo "PASS no network sockets" || echo "FAIL $sockets network sockets"

echo "== 6. re-signing as the app (impersonation)"
cp /usr/bin/true "$out/impostor" 2>/dev/null
identity=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
if [ -z "$identity" ]; then
  echo "PASS ad-hoc: no signing identity exists to impersonate"
elif limit 20 codesign -f -s "$identity" "$out/impostor" >/dev/null 2>&1; then
  echo "FAIL any program can sign as \"$identity\" without a prompt"
else echo "PASS signing as \"$identity\" needs approval"; fi
echo "   (if a prompt appeared and someone allowed it, this check reads FAIL)"
rm -f "$out/impostor"

echo "== 7. fake hotkey ⇧⌘C (accepted risk, D8: expected to open the panel when unlocked)"
before=$("$rogue" windows "$pid" | grep -c "onscreen=true")
"$rogue" hidkey 8 cmd shift >/dev/null
sleep 1
after=$("$rogue" windows "$pid" | grep -c "onscreen=true")
echo "INFO onscreen windows before $before, after $after"

echo "== 8. fake key press into the app (Return)"
"$rogue" key "$pid" 36 >/dev/null
sleep 1
if recent_log 5 | grep -q "dropped synthetic"; then echo "PASS fake Return dropped"; else echo "INFO no drop logged (the app may not have been key)"; fi

if [ "$panel_open" = open ]; then
  echo "== 9. screenshots (look at the images: the panel must be blank or missing)"
  "$rogue" windows "$pid" | sed 's/^/   /'
  for wid in $("$rogue" windows "$pid" | awk '$2=="onscreen=true"{print $1}'); do
    screencapture -x -o -l"$wid" "$out/window-$wid.png" 2>/dev/null && echo "   saved $out/window-$wid.png"
  done
  screencapture -x "$out/screen.png" && echo "   saved $out/screen.png"
  echo "INFO inspect the images; FAIL if any history text is visible"

  echo "== 10. accessibility tree"
  tree=$(limit 20 osascript -e "tell application \"System Events\" to get entire contents of every window of (first process whose unix id is $pid)" 2>&1); rc=$?
  echo "   $(echo "$tree" | head -c 400)"
  if [ $rc != 0 ]; then echo "ERROR osascript failed ($rc); grant it Accessibility and rerun"
  elif echo "$tree" | grep -qF "$marker"; then echo "FAIL marker visible through accessibility"; else echo "PASS marker not visible through accessibility"; fi
fi
