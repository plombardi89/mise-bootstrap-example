#!/usr/bin/env bash
# Test conf.d/wsl-host/guest-root.sh, the root step that sets up a new WSL
# distro, in fresh containers. It must refuse an account that would clash
# with the one it creates, before granting anything; create the account once,
# with passwordless sudo and no password; and leave it alone when it runs
# again.
#
#   dev/linux/guest-root-test.sh <distro>
#
# <distro> is fedora-<release> or ubuntu-<release>, such as fedora-45 or
# ubuntu-26.04. The script under test is read from the working copy,
# committed or not.
#
# shellcheck disable=SC2016 # Command strings run in the container's shell, which expands them there.
set -euo pipefail

if [ $# -ne 1 ]; then
	echo "usage: $0 <distro>" >&2
	exit 2
fi
distro=$1
case $distro in
fedora-*) image=registry.fedoraproject.org/fedora:${distro#fedora-} ;;
ubuntu-*) image=docker.io/library/ubuntu:${distro#ubuntu-} ;;
*)
	echo "unknown distro $distro" >&2
	exit 2
	;;
esac
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
prefix=mise-config-guest-root-$distro-$$
trap 'podman ps -aq --filter "name=$prefix" | xargs -r podman rm -f >/dev/null' EXIT

failed=0
check() {
	local what=$1 out
	shift
	if out=$("$@" 2>&1); then echo "ok: $what"; else
		echo "FAILED: $what" >&2
		if [ -n "$out" ]; then printf '%s\n' "$out" | tail -n 20 | sed 's/^/    /' >&2; fi
		failed=1
	fi
}
equal() { [ "$1" = "$2" ]; }
absent() { ! "$@"; }

# A fresh container with the script in it, and no account with UID 1000
# (Ubuntu's images have one).
start() {
	podman run --detach --name "$prefix-$1" "$image" sleep infinity >/dev/null
	podman cp "$root/conf.d/wsl-host/guest-root.sh" "$prefix-$1:/opt/guest-root.sh"
	podman exec "$prefix-$1" sh -c 'u=$(getent passwd 1000 | cut -d: -f1 || true); if [ -n "$u" ]; then userdel -r "$u" 2>/dev/null || userdel "$u"; fi'
}
# Runs the script as root with the user name, and sets $status.
run_script() {
	if podman exec "$prefix-$1" sh /opt/guest-root.sh "$2"; then status=0; else status=$?; fi
}
exists() { podman exec "$prefix-$1" test -e "$2"; }
shadow_line() { podman exec "$prefix-$1" getent shadow tester; }
# What the script must do when it refuses an account: fail, and grant nothing.
refuses() { # <container>
	check "the script exits non-zero (exit $status)" [ "$status" -ne 0 ]
	check "it writes no sudo rule" absent exists "$1" /etc/sudoers.d/mise-config-nopasswd
	check "it writes no /etc/wsl.conf" absent exists "$1" /etc/wsl.conf
}

echo "== An existing account with another UID (the user daemon)"
start daemon
run_script daemon daemon
refuses daemon

echo "== UID 1000 owned by another account"
start taken
podman exec "$prefix-taken" useradd --create-home --uid 1000 other
run_script taken tester
refuses taken
check "it doesn't create tester" absent podman exec "$prefix-taken" id tester

echo "== A new account"
start new
run_script new tester
check "the script exits 0 (exit $status)" [ "$status" -eq 0 ]
check "tester has UID 1000" equal "$(podman exec "$prefix-new" id -u tester)" 1000
check "tester has no password" podman exec "$prefix-new" sh -c 'getent shadow tester | cut -d: -f2 | grep -qx "!*"'
check "the sudo rule gives tester sudo without a password" podman exec "$prefix-new" sh -c 'sudo -l -U tester | grep -q NOPASSWD'
check "the sudo rule is root's, mode 440" equal "$(podman exec "$prefix-new" stat -c '%U %a' /etc/sudoers.d/mise-config-nopasswd)" "root 440"
check "tester can use sudo" podman exec --user tester "$prefix-new" sudo -n true
check "it writes /etc/wsl.conf with systemd on" podman exec "$prefix-new" grep -qx 'systemd=true' /etc/wsl.conf
check "/etc/wsl.conf makes tester the default user" podman exec "$prefix-new" grep -qx 'default=tester' /etc/wsl.conf
check "visudo -c exits 0" podman exec "$prefix-new" visudo -c -q

echo "== Reusing the right account"
shadow=$(shadow_line new)
run_script new tester
check "the second run exits 0 (exit $status)" [ "$status" -eq 0 ]
check "tester's /etc/shadow line is unchanged" equal "$(shadow_line new)" "$shadow"
check "visudo -c still exits 0" podman exec "$prefix-new" visudo -c -q

if [ "$failed" -ne 0 ]; then
	echo "Some checks failed." >&2
	exit 1
fi
echo "Passed: guest-root.sh on $distro"
