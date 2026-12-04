#!/bin/sh
# Runs as the distro's user inside a WSL distro, from wsl-distro.ps1:
#
#   guest-user.sh <machine> <config-url>
#
# Installs mise if it's missing, then runs mise bootstrap with the machine
# set. The first run adopts the config repo as ~/.config/mise and saves the
# set; each later one, when the host is bootstrapped again, fast-forwards the
# checkout, saves the set again, and lets mise update itself first, as
# `mise bootstrap --self-update --update` does on every other machine.
set -eu
machine=$1
url=$2
mise=$HOME/.local/bin/mise
# WSL starts this in the Windows folder wsl.exe ran in, under /mnt, where mise
# would read the host's own ~/.config/mise as a project config.
cd "$HOME"

[ -x "$mise" ] || curl -fsSL https://mise.run | sh
"$mise" --version

set -- -E "$machine" bootstrap --adopt "$url" --update --save-env --yes
# Only once the config is adopted: its settings make mise wait a week before
# taking a new release.
if [ -e "$HOME/.config/mise/miserc.toml" ]; then
	set -- "$@" --self-update
fi
"$mise" "$@"

# mise ignores a machine set the repo doesn't declare, and applies only the
# base config, so a --config-url pointing at a different repo could leave the
# distro half set up without saying so.
if ! "$mise" config get -f "$HOME/.config/mise/miserc.toml" "env_sets.$machine" >/dev/null 2>&1; then
	echo "error: $url doesn't declare the machine set $machine in its miserc.toml" >&2
	exit 1
fi
