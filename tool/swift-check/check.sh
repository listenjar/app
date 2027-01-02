#!/usr/bin/env bash
# Type-checks the Apple runners' app delegates on Linux, against stubs of the
# Flutter, UIKit, AppKit and IOKit API they use (ios/, macos/ here): Swift on
# Linux has none of those frameworks, nor Objective-C, so `@objc` is dropped
# first; a stub module has no submodules, so `import IOKit.pwr_mgt` is IOKit's;
# and Foundation there may or may not have Core Foundation's CFString, so
# `as CFString` goes and the stubs take Strings.
# It catches syntax, types and calls the stubs know; Xcode still has the last
# word. Update a stub when a runner uses more of the API.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=$here/../../packages/desktop
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

module() { # platform name [file]
  swiftc -parse-as-library -emit-module -module-name "$2" -I "$out/$1" -o "$out/$1/$2.swiftmodule" "$here/$1/$2.swift"
}
check() { # platform files...
  local platform=$1; shift
  local sources=()
  for file in "$@"; do
    sed -E -e 's/@objc(\([A-Za-z]+\))? //' -e 's/^import IOKit\.pwr_mgt$/import IOKit/' -e 's/ as CFString//g' "$app/$file" > "$out/$platform-$(basename "$file")"
    sources+=("$out/$platform-$(basename "$file")")
  done
  # A runner's own file that Linux can't check, as the others see it.
  if [ -f "$here/$platform/Transfers.swift" ]; then sources+=("$here/$platform/Transfers.swift"); fi
  swiftc -typecheck -parse-as-library -I "$out/$platform" "${sources[@]}"
  echo "$platform: ${*}"
}

mkdir -p "$out/ios" "$out/macos"
module ios UIKit
module ios Flutter
module ios WebKit
module ios BackgroundTasks
module ios UserNotifications
module ios webview_flutter_wkwebview
module macos Cocoa
module macos FlutterMacOS
module macos IOKit
module macos Sparkle
module macos passkeys_darwin
check ios ios/Runner/AppDelegate.swift ios/Runner/SceneDelegate.swift ios/Runner/SharedLinks.swift \
  ios/Runner/YouTubeSignIn.swift ios/Runner/Notifications.swift ios/Runner/BackgroundRefresh.swift \
  ios/Runner/Pushes.swift ios/Runner/Duo.swift ios/Runner/Workarounds.swift
check macos macos/Runner/AppDelegate.swift
