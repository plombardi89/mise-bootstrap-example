#!/usr/bin/env bash
# The checks run.sh makes inside the container, as tester, after the first
# bootstrap. Each failed check is reported; the script fails if any did.
#
#   verify.sh <set>
set -uo pipefail
set=$1
cfg=$HOME/.config/mise
failed=0

pass() { echo "ok: $*"; }
fail() {
	echo "FAILED: $*" >&2
	failed=1
}
check() { # check <description> <command...>
	local what=$1
	shift
	if "$@"; then pass "$what"; else fail "$what"; fi
}
# check runs its arguments as a command, where `!` isn't the shell's "not".
absent() { ! "$@"; }
# The version a lock in the adopted config records for a tool.
locked() { awk -v t="$2" '$0 == "[[tools." t "]]" || $0 == "[[tools.\"" t "\"]]" { found = 1; next } found && /^version = / { gsub(/^version = "|"$/, ""); print; exit }' "$cfg/$1"; }
contains() { [[ $1 == *"$2"* ]]; }

check "mise bootstrap status --missing exits 0" mise bootstrap status --missing
check "a second mise bootstrap exits 0" mise bootstrap --yes
check "mise bootstrap status --missing still exits 0" mise bootstrap status --missing
check "miserc.local.toml saves the set" grep -qx "env = \[\"$set\"\]" "$cfg/miserc.local.toml"
shell=$(getent passwd "$(id -un)" | cut -d: -f7)
check "the login shell is zsh ($shell)" contains "$shell" /zsh

case $set in
test-linux)
	lock=mise.devtools.lock
	node_pin=$(locked $lock node)
	fd_pin=$(locked $lock fd)
	uv_pin=$(locked $lock uv)
	codespell_pin=$(locked $lock pypi:codespell)
	# An empty version would make the checks below pass whatever the tool
	# prints, so each must be found.
	for tool in node fd uv codespell; do
		var=${tool}_pin
		check "the config locks $tool (${!var:-nothing})" [ -n "${!var}" ]
	done
	declare -A want=(
		["node --version"]="v$node_pin"
		["fd --version"]="fd $fd_pin"
		["uv --version"]="uv $uv_pin"
		["codespell --version"]="$codespell_pin"
	)
	for sh in "bash -lic" "zsh -lic"; do
		for cmd in "${!want[@]}"; do
			out=$($sh "$cmd" 2>/dev/null)
			check "$sh '$cmd' prints ${want[$cmd]}" contains "$out" "${want[$cmd]}"
		done
		# mise gives each Python tool its own interpreter; the shell's python3
		# stays the distro's.
		prefix=$($sh 'python3 -c "import sys; print(sys.base_prefix)"' 2>/dev/null | tail -n 1)
		check "$sh's python3 is the distro's ($prefix)" [ "$prefix" = /usr ]
	done

	out=$(zsh -ic 'print -r -- "theme=$ZSH_THEME plugins=$plugins"' 2>/dev/null)
	check "zsh loads oh-my-zsh's robbyrussell theme" contains "$out" "theme=robbyrussell"
	check "zsh loads oh-my-zsh's git plugin" contains "$out" "plugins=git"
	# A machine's own pre.d snippet can choose another theme.
	echo 'ZSH_THEME=agnoster' >~/.config/zsh/pre.d/zz-verify-theme.zsh
	out=$(zsh -ic 'print -r -- "theme=$ZSH_THEME"' 2>/dev/null)
	rm -f ~/.config/zsh/pre.d/zz-verify-theme.zsh
	check "a pre.d snippet sets zsh's theme instead" contains "$out" "theme=agnoster"

	check "git user.name is the test machine's" [ "$(git config --global user.name)" = "Test Machine" ]
	check "git user.email is the test machine's" [ "$(git config --global user.email)" = tester@example.invalid ]
	check "the SSH config has mode 600" [ "$(stat -c %a ~/.ssh/config)" = 600 ]
	check "make is installed" command -v make
	check "shellcheck is installed" command -v shellcheck
	check "gh is installed from the distro" [ -x /usr/bin/gh ]
	# gh isn't signed in here, so its hook leaves Git's sign-in alone.
	check "Git has no GitHub sign-in before gh signs in" absent git config --global --get-all credential.https://github.com.helper
	check "zsh has the mup alias" contains "$(zsh -ic 'alias mup' 2>/dev/null)" 'mise bootstrap --self-update --update'
	check "bash has the mup alias" contains "$(bash -ic 'alias mup' 2>/dev/null)" 'mise bootstrap --self-update --update'
	# /etc/sudoers.d is readable only by root.
	check "/etc/sudoers.d/mise-config-nopasswd is root's, mode 440" [ "$(sudo -n stat -c '%U %a' /etc/sudoers.d/mise-config-nopasswd)" = "root 440" ]
	check "sudo visudo -c exits 0" sudo -n visudo -c -q

	check "the dev tools install from their lock" env MISE_TRUSTED_CONFIG_PATHS="$cfg/dev" mise -C "$cfg/dev" install
	;;
esac

if [ "$failed" -ne 0 ]; then
	echo "Some checks failed." >&2
	exit 1
fi
