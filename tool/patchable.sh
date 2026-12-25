# How a commit of master reaches listeners: as a patch of the release that's
# out, as the next release, or not at all. For tool/ships.sh, which says it,
# tool/send.sh, which asks for it, and tool/release-tag.sh, which does it in
# CI. Sourced, in plain sh, from the root of a checkout with every tag.
#
# A Shorebird patch (DEVELOPMENT.md's Patches) changes the Dart of the release
# that's out where it is installed. So a commit patches it when all that changed
# since that release is Dart, or ships in no build: what isn't excluded below
# takes a release. pricing/, public.yaml, duckfunnel.yaml and diagnostics.yaml are in the app as
# the Dart generated from them. What makes and sends a release (.github, and
# the tools named below) is in none. A newer Shorebird
# (tool/mise-shorebird/lib/pin.lua and its version in mise.toml and mise.lock)
# changes nothing the release runs, only what builds its patch, which Shorebird
# may refuse to build with one too old for the release's Flutter.
#
# An asset takes a release too: Shorebird patches assets on Android and iOS
# alone, and a patch goes to every platform.
#
# Dart that is hot takes a release too: iOS runs what a patch changed in an
# interpreter, and these work through a byte, a sample, a pixel, a row or an
# XML element at a time, or on every frame of a gesture. A changed string is a
# changed function, so there is no edit of these a patch can carry.
#
# Everything is compared with the release that's out, not with the patch before:
# a patch carries all the Dart since the release.
repository=listenjar/app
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
    ':(exclude)tool/ships.sh' ':(exclude)tool/send.sh' ':(exclude)tool/out.ts' ':(exclude)tool/testflight.ts' \
    ':(exclude)tool/mise-shorebird/lib/pin.lua' ':(exclude)mise.toml' ':(exclude)mise.lock'
  for pins in mise.toml mise.lock; do
    [ "$(without_shorebird "$1" "$pins")" = "$(without_shorebird "$2" "$pins")" ] || echo "$pins"
  done
  [ -z "$(git diff -I'^version: ' "$1" "$2" -- "$manifest")" ] || echo "$manifest"
}

# Whether Dart that ships differs between the commits $1 and $2.
dart_differs() {
  ! git diff --quiet "$1" "$2" -- packages/desktop/lib packages/youtubei/lib \
    pricing public.yaml duckfunnel.yaml diagnostics.yaml
}

# "X Y Z BUILD" of the pubspec of the commit $1, which has one version line.
version_of() {
  git show "$1:$manifest" | awk '
    /^version: / { lines++; line = $0 }
    END {
      if (lines != 1 || line !~ /^version: (0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+[1-9][0-9]*[ \t]*$/) exit 1
      split(line, v, /[ .+]+/)
      print v[2], v[3], v[4], v[5]
    }'
}

# The commit $1's X.Y.Z, if it's newer than the commit $2's: the start of a new
# minor or major.
starts_version() {
  mine=$(version_of "$1") && theirs=$(version_of "$2") || return 1
  mine=$(echo "${mine% *}" | tr ' ' .) theirs=$(echo "${theirs% *}" | tr ' ' .)
  [ "$mine" = "$theirs" ] || [ "$(printf '%s\n' "$mine" "$theirs" | sort -V | tail -n 1)" = "$theirs" ] || echo "$mine"
}

# The newest release's tag, whether it's out or not, and the newest of a release's patches.
newest_release() { git tag --list 'v*' | grep -E '^v(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}$' | sort -V | tail -n 1; }
newest_patch() { git tag --list "$1-patch.*" | sort -V | tail -n 1; }

# The tag, of the newest release or its newest patch, with changes that the
# commit $1 lacks: sending that would take them back.
newer_than() {
  for tag in $(newest_release) $(newest_patch "$(newest_release)"); do
    git merge-base --is-ancestor "$tag^" "$1" || echo "$tag"
  done
}

# How the last run of the workflow $1 ended for what follows (--branch <tag>,
# --commit <hash>): "success", "failure"..., "running", or nothing without one.
last_run() {
  workflow=$1
  shift
  gh run list --repo "$repository" --workflow "$workflow" "$@" --limit 1 \
    --json status,conclusion --jq '.[] | if .status == "completed" then .conclusion else "running" end'
}

# What the release $1 has to come yet by itself: "is still building", or that it
# waits for a machine of GitHub's for the builds that were dropped, which
# .github/workflows/retry.yaml runs again, 40 times at most. Nothing if all of
# it is built, or if some of it failed by itself.
still_coming() {
  id=$(gh run list --repo "$repository" --workflow release.yaml --branch "$1" --limit 1 --json databaseId --jq '.[].databaseId') || return 1
  [ -n "$id" ] || return 0
  gh run view "$id" --repo "$repository" --json status,attempt,jobs --jq '
    .attempt as $attempt
    | if .status != "completed" then "is still building"
      else [.jobs[] | select(.conclusion | IN("success", "skipped", "neutral") | not)]
        | select(length > 0 and $attempt < 40 and all(.conclusion == "cancelled" and (.steps | length) == 0))
        | "waits for a machine of GitHub\u0027s to build: " + (map(.name) | join(", "))
      end'
}

# The release published last, and how many days ago.
published() {
  gh release view --repo "$repository" --json tagName,publishedAt \
    --jq '"\(.tagName) \((now - (.publishedAt | fromdate)) / 86400 | floor)"'
}

# How the commit $1 reaches listeners: "nothing" if they have all of it, "patch"
# or "release", and below that why it takes a release, a reason a line. $2 is
# true for a release even where a patch would do.
#
# A release that isn't the one out is on its way or failed, and then the next is
# one too. So it is until all of the newest one's run has succeeded, as what's
# published doesn't wait for iOS on its way to TestFlight. After 60 days one is
# due anyway, as TestFlight's builds last 90.
verdict() {
  release=$(newest_release)
  if [ -z "$release" ]; then printf 'release\nIt is the first.\n'; return; fi
  out=$(published) && run=$(last_run release.yaml --branch "$release") || return 1
  starts=$(starts_version "$1" "$release") || return 1
  reasons=$(
    if [ "$run" = running ]; then
      echo "$release is still building: once it's out, this may be a patch of it"
    elif [ "${out% *}" != "$release" ] || [ "$run" != success ]; then
      echo "$release isn't on every platform (its run: ${run:-none})"
    fi
    if [ "${out#* }" -ge 60 ]; then echo "${out% *} is ${out#* } days old, and TestFlight's builds last 90"; fi
    if [ -n "$starts" ]; then echo "pubspec.yaml starts $starts, a new version to TestFlight, which Apple reviews in full"; fi
  )
  if [ -z "$reasons" ]; then
    if [ "$(git rev-parse "$release^")" = "$1" ]; then echo nothing; return; fi
    reasons=$(takes_release "$release" "$1")
  else
    paths=$(takes_release "$release" "$1")
    reasons="$reasons${paths:+
$paths}"
  fi
  if [ -z "$reasons" ] && [ "${2-}" = true ]; then reasons='It was asked for.'; fi
  if [ -n "$reasons" ]; then printf 'release\n%s\n' "$reasons"; return; fi

  last=$(newest_patch "$release")
  if ! dart_differs "${last:-$release}" "$1"; then
    [ -n "$last" ] || { echo nothing; return; }
    # The last patch, unless it was cancelled or failed, has this already.
    run=$(last_run release.yaml --branch "$last") || return 1
    case $run in success | running) echo nothing; return ;; esac
  fi
  echo patch
}
