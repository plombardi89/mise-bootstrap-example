#!/usr/bin/env bash
# Test a new WSL distro's first setup, guest-root.sh then guest-user.sh, in a
# container made from the image WSL itself installs. The container starts with
# exactly the tools a new distro has, which a distro's container image may not
# match: Fedora's container image has awk, for example, and its WSL image
# doesn't. The image comes from Microsoft's list of WSL distributions, checked
# against the sha256 listed there.
#
#   dev/linux/wsl-guest-test.sh <image>
#
# <image> is a name from `wsl --list --online`, such as FedoraLinux-45 or
# Ubuntu-26.04. Like run.sh, it tests the working copy, uncommitted changes
# included. Images are kept in dev/.cache/wsl-images.
#
# shellcheck disable=SC2016,SC2088 # Command strings run in the container's shell, which expands $ and ~ there.
set -euo pipefail

if [ $# -ne 1 ]; then
	echo "usage: $0 <image>" >&2
	exit 2
fi
image=$1
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cache=$root/dev/.cache/wsl-images
name=mise-config-wsl-guest-$image-$$
work=$root/dev/.cache/test/$name
mkdir -p "$cache" "$work"
trap 'podman rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

failed=0
check() {
	local what=$1
	shift
	if "$@"; then echo "ok: $what"; else
		echo "FAILED: $what" >&2
		failed=1
	fi
}

echo "== Getting the $image WSL image"
curl -fsSL https://raw.githubusercontent.com/microsoft/WSL/master/distributions/DistributionInfo.json >"$work/distributions.json"
read -r url sha < <(
	python3 - "$work/distributions.json" "$image" <<'PY'
import json
import sys

with open(sys.argv[1]) as f:
    families = json.load(f)["ModernDistributions"]
for family in families.values():
    for distribution in family:
        if distribution["Name"] == sys.argv[2]:
            print(distribution["Amd64Url"]["Url"], distribution["Amd64Url"]["Sha256"])
            sys.exit(0)
sys.exit(f"{sys.argv[2]} isn't in Microsoft's list of WSL distributions")
PY
)
file=$cache/$image-${sha:0:12}.wsl
if [ ! -f "$file" ]; then
	curl -fsSL --retry 3 -o "$file.part" "$url"
	echo "$sha  $file.part" | sha256sum -c --quiet -
	mv "$file.part" "$file"
fi
tag=localhost/mise-config-wsl-$(tr '[:upper:]' '[:lower:]' <<<"$image"):${sha:0:12}
podman image exists "$tag" || podman import "$file" "$tag" >/dev/null

echo "== Making <origin> from the working copy"
"$root/dev/linux/clone-origin.sh" "$work/origin"

echo "== Starting $image as $name"
podman run --detach --name "$name" "$tag" sleep infinity >/dev/null
podman cp "$root/conf.d/wsl-host/guest-root.sh" "$name:/opt/guest-root.sh"
podman cp "$root/conf.d/wsl-host/guest-user.sh" "$name:/opt/guest-user.sh"
podman cp "$work/origin" "$name:/srv/origin"
as_tester() { podman exec --user tester --workdir /home/tester --env HOME=/home/tester "$name" sh -c "$1"; }

echo "== guest-root.sh, as root"
if podman exec "$name" sh /opt/guest-root.sh tester; then status=0; else status=$?; fi
check "guest-root.sh exits 0 (exit $status)" [ "$status" -eq 0 ]
# On Windows, the distro reaches <origin> through /mnt, where its files
# belong to the distro's user.
podman exec "$name" chown -R tester: /srv/origin

echo "== guest-user.sh, as tester"
if as_tester 'sh /opt/guest-user.sh test-wsl-guest "/srv/origin?ref=test"'; then status=0; else status=$?; fi
check "guest-user.sh exits 0 (exit $status)" [ "$status" -eq 0 ]
check "mise bootstrap status --missing exits 0" as_tester '~/.local/bin/mise bootstrap status --missing >/dev/null'
check "miserc.local.toml saves the set" as_tester 'grep -qx "env = \[\"test-wsl-guest\"\]" ~/.config/mise/miserc.local.toml'
pin=$(awk '$0 == "[[tools.ripgrep]]" { found = 1; next } found && /^version = / { gsub(/^version = "|"$/, ""); print; exit }' "$root/mise.test-machine.lock")
check "a login zsh runs ripgrep $pin" as_tester "zsh -lic 'rg --version' 2>/dev/null | head -n 1 | grep -q '^ripgrep $pin '"

echo "== guest-user.sh again, as the host's next bootstrap runs it"
if as_tester 'sh /opt/guest-user.sh test-wsl-guest "/srv/origin?ref=test"'; then status=0; else status=$?; fi
check "the update exits 0 (exit $status)" [ "$status" -eq 0 ]
check "mise bootstrap status --missing still exits 0" as_tester '~/.local/bin/mise bootstrap status --missing >/dev/null'

if [ "$failed" -ne 0 ]; then
	echo "Some checks failed." >&2
	exit 1
fi
echo "Passed: a new $image distro's first setup"
