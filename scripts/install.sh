#!/usr/bin/env bash
# Builds the ad-hoc app and installs it as /Applications/Encryptboard.app.
#
# Each ad-hoc build has a new code identity, so macOS treats an update as a new app:
# - the old Accessibility entry would stay listed but stop working. This script removes it,
#   so System Settings only ever shows one Encryptboard; allow it again on the first paste.
# - the keychain asks once whether Encryptboard may use "Encryptboard key". Click Always Allow
#   only when that prompt names Encryptboard and appears right after you ran this script.
# History is kept across updates.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bundle=dev.encryptboard.app
target=/Applications/Encryptboard.app

"$root/scripts/build.sh" adhoc
osascript -e "tell application id \"$bundle\" to quit" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$target/Contents/MacOS/" >/dev/null || break; sleep 0.5; done
# Still running means a prompt or alert is open. Killing it with a keychain prompt open once crashed
# securityd and locked the login keychain, so stop instead.
if pgrep -f "$target/Contents/MacOS/" >/dev/null; then
  echo "Encryptboard is still running: answer its open prompt or alert, quit it, then run this again" >&2; exit 1
fi
tccutil reset Accessibility "$bundle" >/dev/null 2>&1 || true
rm -rf "$target"
ditto "$root/build/adhoc/Encryptboard.app" "$target"
open "$target"
echo "installed $target"
