#!/usr/bin/env bash
# Test the config on a fresh Linux machine: a container with a user, sudo and
# nothing else, set up with only the two commands a new machine runs.
#
#   dev/linux/run.sh <distro> <set>
#
# <distro> is fedora-<release> or ubuntu-<release>, such as fedora-45 or
# ubuntu-26.04; <set> is a machine set in miserc.toml, such as test-linux. The
# container runs on the host's own architecture. It tests the working copy,
# uncommitted changes included (clone-origin.sh). KEEP=1 leaves the container
# running afterwards.
#
# shellcheck disable=SC2016,SC2088 # Command strings run in the container's shell, which expands $ and ~ there.
set -euo pipefail

if [ $# -ne 2 ]; then
	echo "usage: $0 <distro> <set>" >&2
	exit 2
fi
distro=$1
set=$2
case $distro in
fedora-*) image=registry.fedoraproject.org/fedora:${distro#fedora-} ;;
ubuntu-*) image=docker.io/library/ubuntu:${distro#ubuntu-} ;;
*)
	echo "unknown distro $distro" >&2
	exit 2
	;;
esac

root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
name=mise-config-test-$distro-$set-$$
work=$root/dev/.cache/test/$name
mkdir -p "$work"
cleanup() {
	if [ "${KEEP:-}" = 1 ]; then
		echo "Left the container $name running."
	else
		podman rm -f "$name" >/dev/null 2>&1 || true
	fi
	rm -rf "$work"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }
as_root() { podman exec "$name" bash -c "$1"; }
as_tester() { podman exec --user tester --workdir /home/tester --env HOME=/home/tester "$name" bash -c "$1"; }

# The machine adopts <origin>, made here from the working copy and copied
# in, so the container has no git until --adopt installs it.
step "Making <origin> from the working copy"
"$root/dev/linux/clone-origin.sh" "$work/origin"

step "Starting $image as $name"
podman run --detach --name "$name" "$image" sleep infinity >/dev/null

step "Creating tester (UID 1000) with passwordless sudo"
as_root '
set -eu
if command -v apt-get >/dev/null; then
	apt-get update -qq
	DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sudo curl ca-certificates >/dev/null
else
	dnf -y -q install sudo >/dev/null
fi
# Ubuntu images already have a user with UID 1000.
existing=$(getent passwd 1000 | cut -d: -f1 || true)
if [ -n "$existing" ]; then
	userdel -r "$existing" 2>/dev/null || userdel "$existing"
fi
useradd --create-home --uid 1000 --shell /bin/bash tester
echo "tester ALL=(ALL) NOPASSWD: ALL" >/etc/sudoers.d/00-test
chmod 0440 /etc/sudoers.d/00-test
'
podman cp "$work/origin" "$name:/home/tester/origin"
podman cp "$root/dev/linux" "$name:/opt/dev-linux"
as_root 'chown -R tester: /home/tester/origin'

step "The two commands a new machine runs"
as_tester 'curl -fsSL https://mise.run | sh && ~/.local/bin/mise --version'
as_tester "~/.local/bin/mise -E $set bootstrap --adopt /home/tester/origin --save-env --yes"

step "Checking the machine"
as_tester "PATH=\$HOME/.local/bin:\$PATH bash /opt/dev-linux/verify.sh $set"

if [ "$set" = test-linux ]; then
	step "Committing change B to <origin>, then updating the machine"
	as_tester 'PATH=$HOME/.local/bin:$PATH bash /opt/dev-linux/update.sh'
fi

step "Passed: $distro with $set"
