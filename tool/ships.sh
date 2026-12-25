#!/bin/sh
# `moon run app:ships`: says what waits on master, and how a release of it would
# reach listeners: as a patch of the release that's out, or as the next release
# and what takes one (tool/patchable.sh, as tool/release-tag.sh decides it in
# CI), with the release notes. A release is a new build for every platform and
# one more for Apple to review; a patch is neither. Its first line says it all,
# for `moon run app:out`.
#
# `-- HEAD` says it of a commit that isn't on master yet. FULL=true asks for a
# release even where a patch would do (tool/send.sh's --full).
set -eu
cd "$(dirname "$0")/.."
. tool/patchable.sh

git fetch --quiet --tags origin '+refs/heads/master:refs/remotes/origin/master'
commit=$(git rev-parse --verify --quiet "${1:-origin/master}^{commit}") || { echo "There is no commit $1." >&2; exit 1; }
newer=$(newer_than "$commit" | head -n 1)
[ -z "$newer" ] || { echo "$(git rev-parse --short "$commit") lacks changes that $newer has: a release only goes forward." >&2; exit 1; }

# What the newest release has to come yet, if it is of this very commit: another
# would only be the same again, and end the retries of this one
# (.github/workflows/retry.yaml). What failed by itself does take another.
release=$(newest_release)
if [ -n "$release" ] && [ "$(git rev-parse "$release^")" = "$commit" ]; then
  coming=$(still_coming "$release") || { echo "GitHub doesn't say how $release went." >&2; exit 1; }
  if [ -n "$coming" ]; then echo "Nothing new waits: $release has all that ships, and $coming."; exit; fi
fi

how=$(verdict "$commit" "${FULL-}") || { echo "GitHub doesn't say what's out." >&2; exit 1; }
out=$(published)
out=${out% *}
# What installs have already: the newest patch that went out, or the release.
sent=$out
for tag in $(git tag --list "$out-patch.*" | sort -rV); do
  if [ "$(last_run release.yaml --branch "$tag")" = success ]; then sent=$tag; break; fi
done
count=$(git rev-list --count --no-merges "$sent..$commit")
commits="$count commit$([ "$count" = 1 ] || echo s)"

case $how in
  nothing) echo "Nothing waits: $sent has all that ships."; exit ;;
  patch) echo "A patch of $out waits, with $commits since $sent." ;;
  *) echo "A full release waits, with $commits since $sent." ;;
esac

if [ "$how" != patch ]; then
  printf '\nIt takes a full release, with a new TestFlight build, for:\n'
  echo "$how" | sed -e 1d -e 's/^/  /'
fi
# GitHub's release has the notes since the last one, those of its patches too
# (tool/release.ts). A patch has no page: the next release says its notes.
[ "$how" = patch ] && since=$sent || since=$out
printf '\nRelease notes since %s:\n' "$since"
git log --reverse --no-merges --format='%(trailers:key=Release-note,valueonly,unfold)' "$since..$commit" \
  | awk 'NF && !seen[$0]++ { print "  - " $0; found = 1 } END { if (!found) print "  none" }'
printf '\nCommits since %s:\n' "$sent"
git log --no-merges --format='  %h %s' "$sent..$commit" | cut -c1-120

if git merge-base --is-ancestor "$commit" origin/master; then
  printf '\nOnce the user says yes to this: moon run app:release -- %s\n' "$(git rev-parse --short=10 "$commit")"
else
  printf "\nIt isn't on master yet.\n"
fi
[ -z "${1-}" ] || [ -z "$(git status --porcelain --untracked-files=no)" ] || echo 'Uncommitted changes are not counted.'
