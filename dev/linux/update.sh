#!/usr/bin/env bash
# The update check run.sh makes for test-linux, inside the container as
# tester: commit a change B to <origin>, then check that the documented
# update command brings the machine to B.
set -euo pipefail
origin=$HOME/origin
cfg=$HOME/.config/mise

# The version a lock records for a tool.
locked() { awk -v t="$2" '$0 == "[[tools." t "]]" { found = 1; next } found && /^version = / { gsub(/^version = "|"$/, ""); print; exit }' "$1"; }

test_cfg=$origin/conf.d/test/mise.test-machine.toml
old=$(locked "$origin/mise.test-machine.lock" ripgrep)
new=$(sed -n 's/^ripgrep = "\(.*\)"/\1/p' "$origin/dev/fixtures/update.toml")
if [ -z "$old" ] || [ -z "$new" ] || [ "$new" = "$old" ]; then
	echo "dev/fixtures/update.toml must give ripgrep a version other than the one mise.test-machine.lock records (${old:-none})" >&2
	exit 1
fi

# B: another tool version with its lock, and a changed managed file. B asks
# for the version itself: mise won't lock an older release in place of a
# newer one with stronger provenance under the same request.
sed -i "s/^ripgrep = .*/ripgrep = \"$new\"/" "$test_cfg"
echo "Changed by commit B." >"$origin/conf.d/test/marker.txt"
(
	work=$(mktemp -d)
	cd "$work"
	MISE_CONFIG_DIR=$origin MISE_AUTO_ENV=false MISE_CEILING_PATHS=$work \
		mise -E linux,test-linux lock --global --platform linux-x64,linux-arm64
	rm -rf "$work"
)
git -C "$origin" add -A
git -C "$origin" -c user.name=test -c user.email=test@example.invalid commit --quiet -m "B: update ripgrep and the marker"
b=$(git -C "$origin" rev-parse HEAD)

mise bootstrap --self-update --update --yes

failed=0
check() {
	local what=$1
	shift
	if "$@"; then echo "ok: $what"; else
		echo "FAILED: $what" >&2
		failed=1
	fi
}
check "the adopted config is at B" [ "$(git -C "$cfg" rev-parse HEAD)" = "$b" ]
out=$(zsh -lic 'rg --version' 2>/dev/null | head -n 1)
# shellcheck disable=SC2329 # check runs it.
starts_with() { [[ "$1 " == "$2 "* ]]; }
check "a login zsh runs ripgrep $new ($out)" starts_with "$out" "ripgrep $new"
check "the marker has B's content" [ "$(cat ~/.config/test-machine/marker.txt)" = "Changed by commit B." ]
check "mise bootstrap status --missing exits 0" mise bootstrap status --missing

exit "$failed"
