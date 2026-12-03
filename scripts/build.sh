#!/usr/bin/env bash
# Builds Encryptboard.
#   scripts/build.sh adhoc  default. No signing key at all: the app's identity is the hash of its
#                           code, so nothing can be signed to impersonate it (docs/DECISIONS.md D7)
#   scripts/build.sh dev    Apple Development certificate + Apple profile (data-protection keychain)
#   scripts/build.sh qa     ad-hoc test build with the fake-input and screen-capture defenses off,
#                           so automated QA can drive the UI. Never install it.
# Output: build/<mode>/<App>.app
set -euo pipefail
mode=${1:-adhoc}
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
xcodegen generate --quiet

case "$mode" in
dev)
  # The team ID is the certificate's OU field (not the ID in its name).
  team=${EB_TEAM_ID:-$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject | sed -nE 's/.*OU=([A-Z0-9]{10}).*/\1/p')}
  [ -n "$team" ] || { echo "No Apple Development certificate found; set EB_TEAM_ID" >&2; exit 1; }
  xcodebuild -project Encryptboard.xcodeproj -scheme Encryptboard -configuration Release \
    -derivedDataPath build/DerivedData-dev -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet \
    DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER=dev.encryptboard.dev PRODUCT_NAME="Encryptboard Dev" build
  app="build/DerivedData-dev/Build/Products/Release/Encryptboard Dev.app"
  ;;
adhoc|qa)
  bundle=dev.encryptboard.app name=Encryptboard flags='$(inherited)'
  if [ "$mode" = qa ]; then bundle=dev.encryptboard.qa name="Encryptboard QA" flags='$(inherited) EB_QA'; fi
  xcodebuild -project Encryptboard.xcodeproj -scheme Encryptboard -configuration Release \
    -derivedDataPath "build/DerivedData-$mode" -quiet \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle" PRODUCT_NAME="$name" EB_KEY_STORE=legacy \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS="$flags" CODE_SIGNING_ALLOWED=NO build
  app="build/DerivedData-$mode/Build/Products/Release/$name.app"
  # QA builds use the Apple Development certificate when present, so the Accessibility grant
  # survives rebuilds during testing (EB_QA_IDENTITY=- to skip it, e.g. while the keychain is
  # locked). Shipping builds stay ad-hoc.
  identity=-
  if [ "$mode" = qa ]; then
    identity=${EB_QA_IDENTITY:-$(security find-certificate -c "Apple Development" >/dev/null 2>&1 && echo "Apple Development" || echo -)}
  fi
  codesign --force --options runtime --timestamp=none --entitlements Encryptboard/None.entitlements -s "$identity" "$app"
  ;;
*)
  echo "usage: $0 adhoc|dev|qa" >&2; exit 2 ;;
esac

out="build/$mode/$(basename "$app")"
mkdir -p "build/$mode"
rm -rf "$out"
ditto "$app" "$out"
refuse() { rm -rf "$out"; echo "refusing: $1" >&2; exit 1; } # never leave an unsafe build behind
codesign --verify --strict "$out" || refuse "signature does not verify"
# Captured into variables, not piped into grep -q: with pipefail, SIGPIPE or a codesign error
# would make a check pass.
entitlements=$(codesign -d --entitlements - --xml "$out" 2>&1) || refuse "cannot read entitlements"
grep -q get-task-allow <<<"$entitlements" && refuse "build has get-task-allow (debuggers could read memory)"
sig=$(codesign -dv "$out" 2>&1) || refuse "cannot read signature"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$sig" || refuse "hardened runtime is off"
binary="$out/Contents/MacOS/$(basename "$out" .app)"
[ -f "$binary" ] || refuse "executable not found"
if [ "$mode" != qa ] && LC_ALL=C grep -qa "EB_QA build" "$binary"; then refuse "this is a QA build (defenses off)"; fi
echo "built $out"
