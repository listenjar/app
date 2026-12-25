#!/bin/sh
# Tags the commit of master a release was asked for, as the next version or as a
# patch of the release that's out, whichever can carry it (tool/patchable.sh):
# .github/workflows/version.yaml runs this on that commit, then dispatches
# release.yaml on the tag. Plain sh, git and gh, so the runner installs nothing.
#
#   COMMIT  the commit, which is checked out, with every tag
#   FULL    true for a release even where a patch would do
#
# It tags something or fails: what was asked for never ends in silence.
#
# A release is the next version. packages/desktop/pubspec.yaml holds the base,
# X.Y.Z+BUILD. Each gets the next patch number above the newest vX.Y.Z tag (or
# the base, if it is newer) and the next build number (Android's versionCode
# and the updaters' build), committed on top of the commit as "Release
# vX.Y.Z" with a Source-commit trailer. Only the tag points at that commit;
# master never moves. Raise the base in pubspec.yaml to start a new minor or
# major: an iPhone's and iPad's build is X.Y.0 for every release of X.Y
# (tool/build.ts), so that is also when TestFlight reviews one in full again.
#
# A Shorebird patch (DEVELOPMENT.md's Patches) is tagged vX.Y.Z-patch.N, on a
# commit with its release's version.
set -eu
cd "$(dirname "$0")/.."
. tool/patchable.sh

fail() {
  echo "::error::$1" >&2
  exit 1
}

case "${GITHUB_ACTIONS-} ${GITHUB_REPOSITORY-} ${GITHUB_REF-}" in
  "true $repository refs/heads/master") ;;
  *) fail "This runs in GitHub Actions, on master of $repository" ;;
esac
commit=${COMMIT:?}
output=${GITHUB_OUTPUT:?}
[ "$(git rev-parse HEAD)" = "$commit" ] || fail "HEAD is not $commit"
changes=$(git status --porcelain --untracked-files=normal)
[ -z "$changes" ] || fail 'This needs a clean checkout'
# The wait for a build before this one may have been long.
git fetch --quiet --tags origin '+refs/heads/master:refs/remotes/origin/master'
git merge-base --is-ancestor "$commit" origin/master || fail "$commit is not on master"

# Commits $1 on top of the commit, with its pubspec's version $2, and tags it $3.
tag_commit() {
  sed -i.bak "s/^version: .*/version: $2/" "$manifest"
  rm "$manifest.bak"
  date=$(git show -s --format=%cI "$commit")
  # Empty for the first release, which keeps the base version.
  GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git \
    -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    -c commit.gpgsign=false \
    commit --quiet --allow-empty --only "$manifest" -m "$1" -m "Source-commit: $commit"
  git tag "$3"
  git push origin "refs/tags/$3"
  echo "tag=$3" >>"$output"
  echo "Tagged $3 ($2) for $commit."
}

base=$(version_of "$commit") || fail "$manifest needs one \`version: X.Y.Z+BUILD\`"
read -r major minor patch build <<END
$base
END
newest=$(newest_release)
if [ -n "$newest" ]; then
  source=$(git show -s --format='%(trailers:key=Source-commit,valueonly,separator=)' "$newest")
  if [ -z "$source" ] || [ "$(git show -s --format=%P "$newest")" != "$source" ]; then
    fail "$newest is not a release commit (Release vX.Y.Z on top of its Source-commit)"
  fi
  latest=$(version_of "$newest") || fail "$newest has no version in its pubspec"
  read -r x y z n <<END
$latest
END
  [ "$newest" = "v$x.$y.$z" ] || fail "$newest does not match its pubspec version"

  newer=$(newer_than "$commit" | head -n 1)
  [ -z "$newer" ] || fail "$commit lacks changes that $newer has: release a newer commit"

  if [ "$source" = "$commit" ]; then
    run=$(last_run release.yaml --branch "$newest") || fail "GitHub doesn't say how $newest went"
    if [ -z "$run" ]; then
      # Tagged, and then never dispatched. One that ran and failed isn't run
      # again: Shorebird takes a version once, so it gets the next one.
      echo "tag=$newest" >>"$output"
      echo "Reusing $newest for $commit."
      exit
    fi
  fi

  how=$(verdict "$commit" "${FULL-}") || fail "GitHub doesn't say what's out"
  echo "$how"
  case $how in
    nothing) fail "Nothing that ships has changed since $newest or its last patch" ;;
    patch)
      last=$(newest_patch "$newest")
      last=${last##*.}
      tag=$newest-patch.$((${last:-0} + 1))
      tag_commit "Patch $tag" "$x.$y.$z+$n" "$tag"
      exit
      ;;
  esac
  if [ -z "$(starts_version "$commit" "$newest")" ]; then major=$x minor=$y patch=$((z + 1)); fi
  [ "$build" -gt "$n" ] || build=$((n + 1))
fi

tag=v$major.$minor.$patch
tag_commit "Release $tag" "$major.$minor.$patch+$build" "$tag"
