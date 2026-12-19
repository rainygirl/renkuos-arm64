#!/bin/bash
#
# fetch.sh <tag> <dir>
#
# The QEMU with virgl (tools/qemu-virgl/build.sh) that release <tag>
# publishes, qemu-virgl-macos-arm64.tar.gz, unpacked at <dir>/qemu-virgl and
# its path printed: what the launcher takes as RENKU_QEMU_DIR with
# RENKU_GPU=virgl. Taken only as the release's signed SHA256SUMS gives it
# (tools/release-sums.sh), and only once it runs here and has
# virtio-gpu-gl-pci. Downloaded again only when the release's differs from
# the one here (<dir>/qemu-virgl/.release says which that is).
#
# Exits 0 having printed the directory -- the one here kept when the release
# has none, cannot be reached or is not signed; 1 when there is none to use
# (why, on stderr): the caller goes on in 2D. A <dir>/qemu-virgl with no
# .release is a QEMU of one's own (build.sh's, unpacked): used as it is,
# never replaced.
#
# Environment: RENKU_RELEASE_DOWNLOAD (and RENKU_RELEASE_TEST_PUBKEY), as
# tools/release-sums.sh takes them.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${RENKU_REPO:-rainygirl/renkuos-arm64}"
BASE="${RENKU_RELEASE_DOWNLOAD:-https://github.com/$REPO/releases/download}"
ASSET=qemu-virgl-macos-arm64.tar.gz
# the bundle is built on macOS 15 (its binaries' minos)
MIN_MACOS=15

tag="${1:?usage: fetch.sh <tag> <dir>}"
dir="${2:?usage: fetch.sh <tag> <dir>}"
say() { echo "qemu-virgl: $*" >&2; }

[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || { say "a Mac with Apple silicon only"; exit 1; }
macos="$(sw_vers -productVersion 2>/dev/null || echo 0)"
[ "${macos%%.*}" -ge "$MIN_MACOS" ] 2>/dev/null \
	|| { say "needs macOS $MIN_MACOS or later (this Mac: $macos)"; exit 1; }

mkdir -p "$dir"
dir="$(cd "$dir" && pwd)"
q="$dir/qemu-virgl"

# does the QEMU at $1 run here, with virgl
works() {
	local devices
	[ -x "$1/bin/qemu-system-aarch64" ] \
		&& devices="$("$1/bin/qemu-system-aarch64" -device help 2>/dev/null)" \
		&& [[ "$devices" == *'"virtio-gpu-gl-pci"'* ]]
}
# the one here, when there is one that works; else 1
keep() {
	if works "$q"; then
		say "$*; keeping the one here ($(cut -d' ' -f1 "$q/.release" 2>/dev/null || echo 'its own'))"
		echo "$q"
		exit 0
	fi
	say "$*"
	exit 1
}

if [ -e "$q" ] && [ ! -f "$q/.release" ]; then
	works "$q" || { say "$q is not a QEMU with virgl that runs here"; exit 1; }
	echo "$q"
	exit 0
fi

rc=0
want="$(bash "$HERE/../release-sums.sh" "$tag" "$ASSET" 2>/dev/null)" || rc=$?
case "$rc" in
	0) ;;
	2) keep "RenkuOS $tag is from before releases were signed and has no QEMU with virgl" ;;
	*) keep "RenkuOS $tag has no signed $ASSET (or GitHub could not be reached)" ;;
esac

if [ "$(cut -d' ' -f2 "$q/.release" 2>/dev/null)" = "$want" ] && works "$q"; then
	echo "$q"
	exit 0
fi

part="$dir/$ASSET.part"
new="$dir/.qemu-virgl.new"
cleanup() { rm -rf "$part" "$new"; }
trap cleanup EXIT
say "downloading the QEMU with virgl of RenkuOS $tag"
# (macOS's curl 8.14 can end 0 on an HTTP error with --retry: the file says)
rm -f "$part"
if [ -f "$HERE/../progress.pl" ]; then
	# its size, how far, and the time left (tools/progress.pl)
	{ perl "$HERE/../progress.pl" "QEMU with virgl" "$part" "$BASE/$tag/$ASSET" --retry 3 >&2 \
		&& [ -s "$part" ]; } || keep "could not download $ASSET"
else
	progress=-sS
	[ -t 2 ] && progress=--progress-bar
	{ curl -fL --retry 3 $progress -o "$part" "$BASE/$tag/$ASSET" && [ -s "$part" ]; } || keep "could not download $ASSET"
fi
have="$(shasum -a 256 "$part" | cut -d' ' -f1)"
[ "$have" = "$want" ] || keep "the downloaded $ASSET is not the one released (SHA-256 $have, expected $want)"
rm -rf "$new"
mkdir -p "$new"
tar -C "$new" -xzf "$part" || keep "$ASSET does not unpack"
# (curl sets no quarantine; a copy put here by hand might have one)
xattr -dr com.apple.quarantine "$new" 2>/dev/null || true
works "$new/qemu-virgl" || keep "the QEMU in $ASSET does not run on this Mac"
echo "$tag $want" > "$new/qemu-virgl/.release"
rm -rf "$q.old"
[ -e "$q" ] && mv "$q" "$q.old"
mv "$new/qemu-virgl" "$q"
rm -rf "$q.old"
# 100+ MB that is downloaded again anyway: not for Time Machine
tmutil addexclusion "$q" >/dev/null 2>&1 || true
say "RenkuOS $tag's QEMU with virgl, checked against its signed SHA256SUMS"
echo "$q"
