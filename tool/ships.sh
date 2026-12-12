#!/bin/sh
# `moon run app:ships`: says, before a push to master, how HEAD would reach
# listeners: as a patch of the release that's out, as the next release, or not
# at all, and for a release which paths take one (tool/patchable.sh, as
# tool/release-tag.sh decides it in CI). A release is a new build for every
# platform and one more for Apple to review; a patch is neither.
#
# CI releases, too, while the newest release's run hasn't succeeded, when a
# patch fails to build, and 60 days after the last release: this can't tell.
set -eu
cd "$(dirname "$0")/.."
. tool/patchable.sh

tag=$(git ls-remote --tags origin 'refs/tags/v*' \
  | sed -nE 's#^.*refs/tags/(v[0-9]+\.[0-9]+\.[0-9]+)$#\1#p' | sort -V | tail -n 1)
[ -n "$tag" ] || { echo 'No release yet: a push makes the first.'; exit; }
git fetch --quiet --no-tags origin "refs/tags/$tag:refs/tags/$tag"

[ -z "$(git status --porcelain --untracked-files=no)" ] || echo 'Uncommitted changes are not counted.'

# iOS builds are X.Y.0 for all of X.Y (tool/build.ts), so a new one waits for a full review.
minor() { git show "$1:$manifest" | sed -nE 's/^version: ([0-9]+\.[0-9]+)\..*/\1/p'; }
[ "$(minor HEAD)" = "$(minor "$tag")" ] \
  || echo "pubspec.yaml starts $(minor HEAD), a new version to TestFlight, which Apple reviews in full. Was that asked for?"
paths=$(takes_release "$tag" HEAD)
if [ -n "$paths" ]; then
  echo "A push makes the release after $tag, with a new TestFlight build, for:"
  echo "$paths" | sed 's/^/  /'
elif git diff --quiet "$tag" HEAD -- packages/desktop/lib packages/youtubei/lib pricing public.yaml duckfunnel.yaml diagnostics.yaml; then
  echo "A push ships nothing: no Dart has changed since $tag."
else
  echo "A push patches $tag."
fi
