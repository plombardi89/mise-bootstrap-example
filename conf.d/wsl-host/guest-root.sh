#!/bin/sh
# Runs as root inside a new WSL distro, from wsl-distro.ps1:
#
#   guest-root.sh <user>
#
# Checks the account, then creates it with UID 1000, gives it passwordless
# sudo, and writes /etc/wsl.conf. The sudo rule is the one every Linux
# machine's user gets (conf.d/base/), written now so that the distro's first
# bootstrap can use sudo. The account has no password: WSL signs it in, and
# sudo doesn't ask; `wsl -d <distro> -u root passwd <user>` sets one. Safe to
# run again: an existing user with UID 1000 is reused.
set -eu
# Ubuntu's `wsl --exec` leaves /usr/sbin, where useradd and visudo live, off
# PATH.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

user=$1

mkdir -p /var/lib/mise-config
[ -e /var/lib/mise-config/created ] || date -u +%Y-%m-%dT%H:%M:%SZ >/var/lib/mise-config/created

# Check the account before granting it anything. UID 1000 is the one each
# image's first-run setup looks for, so an account that has it already
# counts as set up, and the image doesn't ask for a user of its own.
uid=$(id -u "$user" 2>/dev/null || true)
owner=$(getent passwd 1000 | cut -d: -f1 || true)
if [ -n "$uid" ] && [ "$uid" != 1000 ]; then
	echo "error: the account $user already exists with UID $uid, not 1000" >&2
	exit 1
fi
if [ -z "$uid" ] && [ -n "$owner" ]; then
	echo "error: UID 1000 already belongs to $owner, so $user can't have it" >&2
	exit 1
fi

# sudo for the first bootstrap, and curl, tar and awk for mise's installer.
# Distros' WSL images can lack some of these: Fedora's has no awk. Only
# errors are shown: the task streams this script's output.
missing=
for cmd in sudo visudo curl tar awk; do
	command -v "$cmd" >/dev/null || missing=yes
done
if [ -n "$missing" ]; then
	if command -v dnf >/dev/null; then
		dnf -y -q install sudo curl tar gawk >/dev/null
	else
		apt-get update -qq >/dev/null
		DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sudo curl tar gawk >/dev/null
	fi
fi

if [ -z "$uid" ]; then
	group=wheel
	getent group wheel >/dev/null || group=sudo
	useradd --create-home --uid 1000 --groups "$group" --shell /bin/bash "$user"
fi

rule=/etc/sudoers.d/mise-config-nopasswd
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
echo "$user ALL=(ALL) NOPASSWD: ALL" >"$tmp"
visudo -cqf "$tmp" >/dev/null
install -m 0440 -o root -g root "$tmp" "$rule"

printf '[boot]\nsystemd=true\n\n[user]\ndefault=%s\n' "$user" >/etc/wsl.conf
