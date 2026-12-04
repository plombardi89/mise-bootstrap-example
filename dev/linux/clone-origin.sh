#!/usr/bin/env bash
# Make <origin>, the repo a test machine adopts: a clone of the working copy's
# last commit, on a branch named test, with the working copy's uncommitted
# changes to tracked files committed on top. So the tests check what's in the
# working copy, committed or not; a new file counts once `git add` has added
# it. --adopt needs a branch, and CI checks out a detached commit.
#
#   dev/linux/clone-origin.sh <dir>
set -euo pipefail

if [ $# -ne 1 ]; then
	echo "usage: $0 <dir>" >&2
	exit 2
fi
dest=$1
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

git clone --quiet --no-hardlinks "$root" "$dest"
git -C "$dest" switch --quiet -c test
git -C "$root" diff HEAD --binary | git -C "$dest" apply --index --allow-empty
if ! git -C "$dest" diff --cached --quiet; then
	git -C "$dest" -c user.name=test -c user.email=test@example.invalid \
		commit --quiet -m "The working copy's uncommitted changes"
	echo "<origin> includes the working copy's uncommitted changes."
fi
