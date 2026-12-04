#!/usr/bin/env bash
# Test the machine set check in conf.d/base/mise.toml: a bootstrap that
# doesn't select one of this config's Linux sets must stop, with a message
# that says why, and one that does must pass. It needs no container: mise
# runs with a config folder that holds only miserc.toml and the check, and
# with --dry-run, which renders the check but changes nothing. Needs mise.
#
#   dev/linux/guard-test.sh
set -euo pipefail
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
work=$root/dev/.cache/test/guard-test-$$
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/config/conf.d/base" "$work/cwd"
cp "$root/miserc.toml" "$work/config/"
cp "$root/conf.d/base/mise.toml" "$work/config/conf.d/base/"

failed=0
check() {
	local what=$1
	shift
	if "$@"; then echo "ok: $what"; else
		echo "FAILED: $what" >&2
		printf '%s\n' "$out" | sed 's/^/    /' >&2
		failed=1
	fi
}

out=
# Runs the check with the given features, or none, and sets $out.
guard() {
	local selection=()
	if [ -n "$1" ]; then selection=(-E "$1"); fi
	(
		cd "$work/cwd"
		unset MISE_ENV
		export MISE_CONFIG_DIR=$work/config MISE_CEILING_PATHS=$work/cwd \
			MISE_DATA_DIR=$work/data MISE_STATE_DIR=$work/state MISE_CACHE_DIR=$work/cache
		mise "${selection[@]}" bootstrap --only packages --dry-run 2>&1
	)
}
passes() { out=$(guard "$1"); }
stops() { # stops <features> <text the message must contain>...
	local features=$1
	shift
	if out=$(guard "$features"); then return 1; fi
	grep -qF "this bootstrap doesn't select one of this config's Linux machine sets." <<<"$out" &&
		grep -qF 'The Linux sets in miserc.toml are: example-laptop, linux-dev, wsl-dev.' <<<"$out" &&
		grep -qF 'mise -E <set> bootstrap --save-env' <<<"$out" || return 1
	for text in "$@"; do
		grep -qF -- "$text" <<<"$out" || return 1
	done
}

# A set plus an extra feature that another Linux set names passes too.
for selection in example-laptop linux-dev wsl-dev test-linux linux-dev,wsl-guest linux-dev,example-laptop; do
	check "-E $selection passes" passes "$selection"
done

check "no feature stops" stops "" "Active features: none." "No whole Linux set is active."
check "-E no-such-set stops" stops no-such-set "Not in any Linux set: no-such-set." "No whole Linux set is active."
check "-E no-such-set,wsl-guest stops" stops no-such-set,wsl-guest "Not in any Linux set: no-such-set."
check "-E wsl-guest alone stops" stops wsl-guest "No whole Linux set is active."
check "a set plus a misspelled feature stops" stops linux-dev,devtols "Not in any Linux set: devtols."
check "a Windows host role's set stops" stops windows-dev "Not in any Linux set: windows-desktop, wsl-host." "No whole Linux set is active."
check "a CI Windows host set stops" stops test-windows-ubuntu "Not in any Linux set: wsl-host-test-ubuntu."
check "a Linux set plus a Windows host's feature stops" stops linux-dev,wsl-host "Not in any Linux set: wsl-host."
# A machine's own feature has the machine's name, so -E with that name brings
# in the machine's whole set.
check "a Windows machine's set stops" stops example-workstation "Not in any Linux set: windows-desktop, wsl-host, example-workstation." "No whole Linux set is active."
check "a Linux set plus a Windows machine's set stops" stops linux-dev,example-workstation "Not in any Linux set: windows-desktop, wsl-host, example-workstation."

if [ "$failed" -ne 0 ]; then
	echo "Some checks failed." >&2
	exit 1
fi
echo "Passed: the machine set check"
