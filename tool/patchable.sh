# What takes a release, for tool/release-tag.sh, which decides it on every push
# to master, and tool/ships.sh, which says it before one. Sourced, in plain sh,
# from the repository's root.
#
# A Shorebird patch (DEVELOPMENT.md's Patches) changes the Dart of the release
# that's out where it is installed. So a push patches it when all that changed
# since that release is Dart, or ships in no build: what isn't excluded below
# takes a release. pricing/, public.yaml, duckfunnel.yaml and diagnostics.yaml are in the app as
# the Dart generated from them. What makes and sends a release (.github, and
# the tools named below) is in none. A newer Shorebird
# (tool/mise-shorebird/lib/pin.lua and its version in mise.toml and mise.lock)
# changes nothing the release runs, only what builds its patch, which Shorebird
# may refuse to build with one too old for the release's Flutter.
#
# An asset takes a release too: Shorebird patches assets on Android and iOS
# only, and a patch goes to every platform or none. Once it patches them on
# macOS, Windows and Linux, packages/desktop/assets can join the Dart above.
#
# Dart that is hot takes a release too: iOS runs what a patch changed in an
# interpreter, and these work through a byte, a sample, a pixel, a row or an
# XML element at a time, or on every frame of a gesture. A changed string is a
# changed function, so there is no edit of these a patch can carry.
manifest=packages/desktop/pubspec.yaml
hot='
  packages/desktop/lib/faststart.dart
  packages/desktop/lib/library_rows.dart
  packages/desktop/lib/media_chapters.dart
  packages/desktop/lib/rss.dart
  packages/desktop/lib/sleeve.dart
  packages/desktop/lib/stream_server.dart
  packages/desktop/lib/transfer.dart
  packages/desktop/lib/zoom.dart
  packages/youtubei/lib/src/engine.dart
'

# $2 of the commit $1 without Shorebird's version: mise.toml's line, and
# mise.lock's entry.
without_shorebird() {
  git show "$1:$2" | awk '
    /^\[\[tools\.shorebird\]\]$/ { skip = 1; next }
    /^\[/ { skip = 0 }
    !skip && !/^shorebird = "[0-9.]+"$/'
}

# The paths that differ between the commits $1 and $2 and take a release, one a
# line; nothing if a patch carries all that changed.
takes_release() {
  # shellcheck disable=SC2086
  git diff --name-only "$1" "$2" -- $hot | sed 's/$/ (hot Dart)/'
  git diff --name-only "$1" "$2" -- . ":(exclude)$manifest" \
    ':(exclude)packages/desktop/lib' ':(exclude)packages/youtubei/lib' \
    ':(exclude)pricing' ':(exclude)public.yaml' ':(exclude)duckfunnel.yaml' ':(exclude)diagnostics.yaml' \
    ':(exclude,glob)**/*.md' ':(exclude)LICENSE' ':(exclude).impeccable' ':(exclude)resources' \
    ':(exclude)packages/desktop/ui_test' ':(exclude)packages/desktop/test_driver' \
    ':(exclude)tool/dev.dart' ':(exclude)tool/diagnose-macos.sh' ':(exclude)tool/reinstall-macos.sh' \
    ':(exclude)tool/swift-check' ':(exclude)tool/windows-check' \
    ':(exclude).github' ':(exclude).gitignore' ':(exclude)tool/kaput.ts' \
    ':(exclude)tool/release-tag.sh' ':(exclude)tool/patchable.sh' \
    ':(exclude)tool/ships.sh' ':(exclude)tool/testflight.ts' \
    ':(exclude)tool/mise-shorebird/lib/pin.lua' ':(exclude)mise.toml' ':(exclude)mise.lock'
  for pins in mise.toml mise.lock; do
    [ "$(without_shorebird "$1" "$pins")" = "$(without_shorebird "$2" "$pins")" ] || echo "$pins"
  done
  [ -z "$(git diff -I'^version: ' "$1" "$2" -- "$manifest")" ] || echo "$manifest"
}
