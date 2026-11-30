#!/bin/sh
# Reserves the next version for the pushed master commit, and tags it:
# .github/workflows/version.yaml runs this on every push to master, then
# dispatches release.yaml on the tag. Plain sh and git, in a checkout of
# nothing but that commit, so the runner installs nothing.
#
# packages/desktop/pubspec.yaml holds the base version, X.Y.Z+BUILD. Each push
# gets the next patch above the newest vX.Y.Z tag (or the base, if it is newer)
# and the next build number (Android's versionCode and the updaters' build),
# committed on top of the pushed commit as "Release vX.Y.Z" with a
# Source-commit trailer. Only the tag points at that commit; master never
# moves. Raise the base in pubspec.yaml to start a new minor or major.
set -eu
cd "$(dirname "$0")/.."
manifest=packages/desktop/pubspec.yaml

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
  *) fail 'This runs in GitHub Actions, on a push to master of listenjar/app' ;;
esac
pushed=${GITHUB_SHA:?}
output=${GITHUB_OUTPUT:?}
head=$(git rev-parse HEAD)
[ "$head" = "$pushed" ] || fail "HEAD is not $pushed"
changes=$(git status --porcelain --untracked-files=normal)
[ -z "$changes" ] || fail 'This needs a clean checkout'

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
    major=$x minor=$y patch=$((z + 1))
  fi
  [ "$build" -gt "$n" ] || build=$((n + 1))
fi

tag=v$major.$minor.$patch
sed -i.bak "s/^version: .*/version: $major.$minor.$patch+$build/" "$manifest"
rm "$manifest.bak"
date=$(git show -s --format=%cI "$pushed")
# Empty for the first release, which keeps the base version.
GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git \
  -c user.name='github-actions[bot]' \
  -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
  -c commit.gpgsign=false \
  commit --quiet --allow-empty --only "$manifest" -m "Release $tag" -m "Source-commit: $pushed"
git tag "$tag"
git push origin "refs/tags/$tag"
echo "tag=$tag" >>"$output"
echo "Reserved $tag ($major.$minor.$patch+$build) for $pushed."
