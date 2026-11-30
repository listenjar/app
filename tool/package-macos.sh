#!/usr/bin/env bash
# Builds the release macOS app with Sparkle's update key and packages it as
# build/release/Listenjar-X.Y.Z-macos.dmg, the download and
# the update payload both (`moon run app:package-macos`).
#
#   LISTENJAR_UPDATE_PUBLIC_KEY  the Ed25519 public key updates are signed
#                                with (Info.plist's SUPublicEDKey); required
#   LISTENJAR_SIGNING_IDENTITY   "Developer ID Application: … (TEAM)": sign
#                                the app (tool/sign-macos.sh), then notarize
#                                and staple the app and the DMG
#   LISTENJAR_NOTARY_PROFILE     notarytool's keychain profile for that
#   LISTENJAR_SIGNING_KEYCHAIN   the keychain holding both (tool/macos-signing.sh)
#   LISTENJAR_PROVISIONING_PROFILE  embedded for listenjar.com's passkeys
#                                (tool/sign-macos.sh)
#   SHOREBIRD_TOKEN              build with Shorebird, to take patches
#                                (tool/build.ts)
#
# Without an identity the app keeps its ad-hoc signature: enough to try the
# DMG and updates on this Mac, not to hand out.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

key="${LISTENJAR_UPDATE_PUBLIC_KEY:?Set LISTENJAR_UPDATE_PUBLIC_KEY, the Ed25519 public key updates are signed with}"
identity="${LISTENJAR_SIGNING_IDENTITY:-}"
keychain="${LISTENJAR_SIGNING_KEYCHAIN:-}"
version="$(node tool/release.ts identity | node -p 'JSON.parse(require("fs").readFileSync(0)).version')"
app=packages/desktop/build/macos/Build/Products/Release/Listenjar.app
out=build/release
dmg="$out/Listenjar-$version-macos.dmg"

node tool/build.ts release macos
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist")" != "$key" ]]; then
  echo "The built app does not carry LISTENJAR_UPDATE_PUBLIC_KEY: run flutter clean and package again." >&2
  exit 1
fi

sign() {
  codesign --force --timestamp --options runtime --sign "$identity" ${keychain:+--keychain "$keychain"} "$@"
}
notary() {
  xcrun notarytool "$@" --keychain-profile "${LISTENJAR_NOTARY_PROFILE:?Set LISTENJAR_NOTARY_PROFILE}" \
    ${keychain:+--keychain "$keychain"}
}
# Fails, with the notary service's log, unless it accepts $1.
notarize() {
  local result id status
  result="$(notary submit "$1" --wait --timeout 30m --output-format json)"
  id="$(node -p 'JSON.parse(process.argv[1]).id' "$result")"
  status="$(node -p 'JSON.parse(process.argv[1]).status' "$result")"
  echo "Notarization $id of $(basename "$1"): $status"
  if [[ "$status" != Accepted ]]; then
    notary log "$id" >&2 || true
    return 1
  fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [[ -n "$identity" ]]; then
  tool/sign-macos.sh "$app"
  ditto -c -k --keepParent "$app" "$work/Listenjar.zip"
  notarize "$work/Listenjar.zip"
  xcrun stapler staple "$app"
fi
codesign --verify --deep --strict "$app"

mkdir -p "$out"
staging="$(mktemp -d)"
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname Listenjar -srcfolder "$staging" -fs APFS -format ULFO "$dmg"
rm -rf "$staging"

if [[ -n "$identity" ]]; then
  sign "$dmg"
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
  spctl --assess --type execute --verbose=2 "$app"
fi
echo "$dmg"
