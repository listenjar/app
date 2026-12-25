#!/bin/sh
# `moon run app:release -- <commit>`: sends a commit of master, with all before
# it, to listeners on every platform. It says what goes out (tool/ships.sh) and
# asks .github/workflows/version.yaml for it, which makes a patch or a release
# of that commit and no newer one.
#
# It takes the commit's hash, never a name like master: what goes out is what
# the user said yes to in `moon run app:ships`, whatever was pushed since.
#
#   --full  a release even where a patch would do
set -eu
cd "$(dirname "$0")/.."
. tool/patchable.sh

usage() {
  echo 'moon run app:release -- <commit> [--full], with the hash that moon run app:ships says' >&2
  exit 1
}
asked='' full=false
for argument in "$@"; do
  case $argument in
    --full) full=true ;;
    *) [ -z "$asked" ] || usage; asked=$argument ;;
  esac
done
echo "$asked" | grep -Eq '^[0-9a-f]{7,40}$' || usage

says=$(FULL=$full tool/ships.sh "$asked")
echo "$says"
echo
commit=$(git rev-parse --verify "$asked^{commit}")
git merge-base --is-ancestor "$commit" origin/master || { echo 'Push it to master first.' >&2; exit 1; }
case $says in Nothing*) exit 1 ;; esac
checks=$(last_run check.yaml --commit "$commit")
case $checks in
  success) ;;
  '') echo 'No checks ran on this commit: they run on the last one of each push.' ;;
  running) echo 'Its checks are still running: it goes out once they succeed.' ;;
  *) echo "Its checks ended in $checks: gh run list --workflow check.yaml --commit $commit" >&2; exit 1 ;;
esac

gh workflow run version.yaml --repo "$repository" --ref master -f commit="$commit" -f full="$full"
echo 'Sent. It waits for a build before it, then takes about 25 minutes; moon run app:out says what is out.'
