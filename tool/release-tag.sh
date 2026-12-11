#!/bin/sh
# Decides how the pushed master commit reaches listeners, and tags it for that:
# .github/workflows/version.yaml runs this on every push to master, then
# dispatches release.yaml on the tag. Plain sh, git and gh, in a checkout of
# nothing but that commit, so the runner installs nothing.
#
# A release is the next version. packages/desktop/pubspec.yaml holds the base,
# X.Y.Z+BUILD. Each gets the next patch number above the newest vX.Y.Z tag (or
# the base, if it is newer) and the next build number (Android's versionCode
# and the updaters' build), committed on top of the pushed commit as "Release
# vX.Y.Z" with a Source-commit trailer. Only the tag points at that commit;
# master never moves. Raise the base in pubspec.yaml to start a new minor or
# major.
#
# A Shorebird patch (DEVELOPMENT.md's Patches) changes the newest release where
# it is installed, so it takes one that is out, and no change since but to
# Dart that isn't hot, or to the Shorebird that builds the patch. It is tagged
# vX.Y.Z-patch.N, on a commit with that release's version.
# Everything is compared with that release, not with the push before, whose
# patch or release this push may be taking the place of: a patch carries all the Dart
# since the release, and one change that needs a release makes one of the
# pushes after it too, until a release is out. With no change that ships,
# nothing is tagged.
#
# RELEASE=true always releases: how version.yaml runs when a patch failed.
set -eu
cd "$(dirname "$0")/.."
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

fail() {
  echo "$1" >&2
  exit 1
}

# "X Y Z BUILD" of the pubspec on stdin, which has one version line.
version() {
  awk '
    /^version: / { lines++; line = $0 }
    END {
      if (lines != 1 || line !~ /^version: (0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+[1-9][0-9]*[ \t]*$/) exit 1
      split(line, v, /[ .+]+/)
      print v[2], v[3], v[4], v[5]
    }'
}

case "${GITHUB_ACTIONS-} ${GITHUB_REPOSITORY-} ${GITHUB_REF-}" in
  'true listenjar/app refs/heads/master') ;;
  *) fail 'This runs in GitHub Actions, on master of listenjar/app' ;;
esac
pushed=${GITHUB_SHA:?}
output=${GITHUB_OUTPUT:?}
head=$(git rev-parse HEAD)
[ "$head" = "$pushed" ] || fail "HEAD is not $pushed"
changes=$(git status --porcelain --untracked-files=normal)
[ -z "$changes" ] || fail 'This needs a clean checkout'

# Commits $1 on top of the pushed commit, with its pubspec's version $2, and
# tags it $3.
tag_commit() {
  sed -i.bak "s/^version: .*/version: $2/" "$manifest"
  rm "$manifest.bak"
  date=$(git show -s --format=%cI "$pushed")
  # Empty for the first release, which keeps the base version.
  GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git \
    -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    -c commit.gpgsign=false \
    commit --quiet --allow-empty --only "$manifest" -m "$1" -m "Source-commit: $pushed"
  git tag "$3"
  git push origin "refs/tags/$3"
  echo "tag=$3" >>"$output"
}

# Whether the pushed commit differs from $1 in the paths after it.
differs() {
  from=$1
  shift
  ! git diff --quiet "$from" "$pushed" -- "$@"
}

# $2 of the commit $1 without Shorebird's version: mise.toml's line, and
# mise.lock's entry.
without_shorebird() {
  git show "$1:$2" | awk '
    /^\[\[tools\.shorebird\]\]$/ { skip = 1; next }
    /^\[/ { skip = 0 }
    !skip && !/^shorebird = "[0-9.]+"$/'
}

# Whether all that changed since the release $1 is Dart, or ships in no build:
# what isn't named here takes a release. pricing/, public.yaml and duckfunnel.yaml
# are in the app as the Dart generated from them. So does Dart that is hot: iOS runs what a
# patch changed in an interpreter, and these work through a byte, a sample, a
# pixel, a row or an XML element at a time, or on every frame of a gesture.
# A newer Shorebird (tool/mise-shorebird/lib/pin.lua and its version in
# mise.toml and mise.lock) changes nothing the release runs, only what builds
# its patch, which Shorebird may refuse to build with one too old for the
# release's Flutter.
patchable() {
  # shellcheck disable=SC2086
  differs "$1" $hot && return 1
  differs "$1" . ":(exclude)$manifest" \
    ':(exclude)packages/desktop/lib' ':(exclude)packages/youtubei/lib' \
    ':(exclude)pricing' ':(exclude)public.yaml' ':(exclude)duckfunnel.yaml' \
    ':(exclude,glob)**/*.md' ':(exclude)LICENSE' ':(exclude).impeccable' ':(exclude)resources' \
    ':(exclude)packages/desktop/ui_test' ':(exclude)packages/desktop/test_driver' \
    ':(exclude)tool/dev.dart' ':(exclude)tool/diagnose-macos.sh' ':(exclude)tool/reinstall-macos.sh' \
    ':(exclude)tool/swift-check' ':(exclude)tool/windows-check' \
    ':(exclude)tool/mise-shorebird/lib/pin.lua' ':(exclude)mise.toml' ':(exclude)mise.lock' && return 1
  for pins in mise.toml mise.lock; do
    [ "$(without_shorebird "$1" "$pins")" = "$(without_shorebird "$pushed" "$pins")" ] || return 1
  done
  [ -z "$(git diff -I'^version: ' "$1" "$pushed" -- "$manifest")" ]
}
dart_differs() {
  differs "$1" packages/desktop/lib packages/youtubei/lib pricing public.yaml duckfunnel.yaml
}

# How the last release.yaml run on the tag $1 ended, or "running".
run_of() {
  gh run list --repo "$GITHUB_REPOSITORY" --workflow release.yaml --branch "$1" --limit 1 \
    --json status,conclusion --jq '.[] | if .status == "completed" then .conclusion else "running" end'
}

# Patches the release $1, whose version is $2, and exits, unless this push takes
# a release. A release that isn't the one out is on its way or failed: the
# pushes after it release too. So do they until all of its run has succeeded, as
# what's published doesn't wait for iOS on its way to TestFlight (version.yaml
# waits for the whole run before this decides). After 60 days one is due anyway, as TestFlight's builds
# last 90.
patch_release() {
  out=$(gh release view --repo "$GITHUB_REPOSITORY" --json tagName,publishedAt \
    --jq '"\(.tagName) \((now - (.publishedAt | fromdate)) / 86400 | floor)"') || return 0
  [ "${out% *}" = "$1" ] && [ "${out#* }" -lt 60 ] && patchable "$1" || return 0
  run=$(run_of "$1") && [ "$run" = success ] || return 0

  last=$(printf '%s\n' "$refs" | sed -nE "s#^.*refs/tags/$1-patch\\.([1-9][0-9]*)\$#\\1#p" | sort -n | tail -n 1)
  if [ -z "$last" ]; then
    if ! dart_differs "$1"; then
      echo "Nothing that ships has changed since $1."
      exit
    fi
  else
    # The last patch, unless it was cancelled or failed, has this already.
    git fetch --quiet --no-tags --depth=1 origin "refs/tags/$1-patch.$last:refs/tags/$1-patch.$last"
    if ! dart_differs "$1-patch.$last"; then
      run=$(run_of "$1-patch.$last") || run=
      case $run in
        success | running)
          echo "Nothing that ships has changed since $1-patch.$last."
          exit
          ;;
      esac
    fi
  fi
  tag_commit "Patch $1-patch.$((${last:-0} + 1))" "$2" "$1-patch.$((${last:-0} + 1))"
  echo "Reserved $1-patch.$((${last:-0} + 1)) for $pushed."
  exit
}

refs=$(git ls-remote origin refs/heads/master 'refs/tags/v*')
if ! printf '%s\n' "$refs" | grep -q "^${pushed}[[:blank:]]refs/heads/master\$"; then
  echo "Skipping $pushed: master has moved on."
  exit
fi

base=$(version <"$manifest") || fail "$manifest needs one \`version: X.Y.Z+BUILD\`"
read -r major minor patch build <<EOF
$base
EOF
newest=$(printf '%s\n' "$refs" | sed -nE 's#^.*refs/tags/(v(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2})$#\1#p' | sort -V | tail -n 1)
if [ -n "$newest" ]; then
  git fetch --quiet --no-tags --depth=1 origin "refs/tags/$newest:refs/tags/$newest"
  source=$(git show -s --format='%(trailers:key=Source-commit,valueonly,separator=)' "$newest")
  # As the commit says: in a checkout this shallow, its parent isn't here.
  parents=$(git cat-file -p "$newest^{commit}" | sed -n -e '/^$/q' -e 's/^parent //p')
  if [ -z "$source" ] || [ "$parents" != "$source" ]; then
    fail "$newest is not a release commit (Release vX.Y.Z on top of its Source-commit)"
  fi
  latest=$(git show "$newest:$manifest" | version) || fail "$newest has no version in its pubspec"
  read -r x y z n <<EOF
$latest
EOF
  [ "$newest" = "v$x.$y.$z" ] || fail "$newest does not match its pubspec version"

  if [ "$source" = "$pushed" ]; then
    # A rerun: release the tag this commit already has.
    echo "tag=$newest" >>"$output"
    echo "Reusing $newest for $pushed."
    exit
  fi

  if [ $((major != x ? major > x : minor != y ? minor > y : patch > z)) -eq 0 ]; then
    [ "${RELEASE-}" = true ] || patch_release "$newest" "$x.$y.$z+$n"
    major=$x minor=$y patch=$((z + 1))
  fi
  [ "$build" -gt "$n" ] || build=$((n + 1))
fi

tag=v$major.$minor.$patch
tag_commit "Release $tag" "$major.$minor.$patch+$build" "$tag"
echo "Reserved $tag ($major.$minor.$patch+$build) for $pushed."
