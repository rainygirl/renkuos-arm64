#!/bin/bash
#
# The RENKU Apps packages this port pins on its image, against what RENKU Apps
# (pkgman.rainygirl.com/arm64) publishes now.
#
#   tools/renku-pins.sh check
#       Prints "<name> <pinned> <published>" for each pinned package RENKU
#       Apps publishes a newer version of (version-revision, sort -V), and
#       nothing when all are current. Exits 0 either way.
#   tools/renku-pins.sh bump [<name>...]
#       Moves those (or only the ones named) to the newest version: the
#       committed copy in arm64-patch/packages replaced by the published
#       file (checked against the signed SHA256SUMS), and every mention of
#       the old version -- the patches' repository lists, the READMEs --
#       changed. Prints what it changed; `git status` shows it.
#
# The pinned packages: every arm64-patch/packages/*.hpkg RENKU Apps
# publishes some version of, and R Chromium, which 0042's repository list
# names (the build downloads it; nothing is committed). Each one's version
# appears as "<name>-<version>" in the patches and arm64-patch's READMEs,
# and after its label in README.md and README.ko.md (labels_of below).
set -euo pipefail

cd "$(dirname "$0")/.."
TOOL=tools/pkgman-packages.sh
PATCHES=arm64-patch/patches
PACKAGES=arm64-patch/packages

# the labels the top READMEs put before a package's version, "|" between
labels_of() {
	case "$1" in
		rappmarket) echo "R AppMarket" ;;
		koreanime) echo "(koreanime)" ;;
		renku_imagetranslators) echo "image translators|이미지 트랜슬레이터" ;;
		rchromium) echo "R Chromium" ;;
	esac
}

die() { printf 'renku-pins: %s\n' "$*" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
bash "$TOOL" sums "$WORK" 2>/dev/null || die "no signed SHA256SUMS"

# "<name> <version-revision>" of every published arm64 package
published() {
	sed -nE 's#^[0-9a-f]{64}  packages/(.+)-([^-]+-[0-9]+)-arm64\.hpkg$#\1 \2#p' "$WORK/SHA256SUMS"
}

# "<name> <version-revision>" of each pinned one
pinned() {
	local f base
	for f in "$PACKAGES"/*.hpkg; do
		base="$(basename "$f" -arm64.hpkg)"
		printf '%s %s\n' "${base%-*-*}" "${base#"${base%-*-*}"-}"
	done
	grep -hoE '^[+][[:space:]]*rchromium-[0-9][^[:space:]]*' "$PATCHES"/0042-*.patch | head -1 \
		| sed -E 's/^[+][[:space:]]*rchromium-/rchromium /'
}

newest() {	# $1 = name
	published | awk -v n="$1" '$1 == n { print $2 }' | sort -V | tail -1
}

outdated() {	# "<name> <pinned> <newest>" for each that has a newer one
	local name version latest
	while read -r name version; do
		latest="$(newest "$name")"
		[ -n "$latest" ] || continue	# not RENKU Apps' (curl, wget, ...)
		[ "$latest" = "$version" ] && continue
		[ "$(printf '%s\n%s\n' "$version" "$latest" | sort -V | tail -1)" = "$latest" ] || continue
		echo "$name $version $latest"
	done < <(pinned)
}

bump_one() {	# $1 = name, $2 = old, $3 = new
	local name="$1" old="$2" new="$3" label file
	if [ -f "$PACKAGES/$name-$old-arm64.hpkg" ]; then
		bash "$TOOL" fetch "$WORK/SHA256SUMS" "$WORK" "$name-$new-arm64.hpkg" >/dev/null \
			|| die "could not get $name-$new-arm64.hpkg"
		git rm -q "$PACKAGES/$name-$old-arm64.hpkg"
		cp "$WORK/$name-$new-arm64.hpkg" "$PACKAGES/"
		git add "$PACKAGES/$name-$new-arm64.hpkg"
	fi
	# "<name>-<old>" wherever it is (not the imagetranslators build notes,
	# which tell how 1.0.0-1 was made)
	while IFS= read -r file; do
		perl -pi -e "s/\\Q$name-$old\\E(?![\\w.])/$name-$new/g" "$file"
	done < <(grep -rlF -- "$name-$old" "$PATCHES" arm64-patch/README.md arm64-patch/README.ko.md || true)
	IFS='|' read -ra labels <<<"$(labels_of "$name")"
	for label in ${labels[@]+"${labels[@]}"}; do
		perl -pi -e "s/\\Q$label $old\\E(?![\\w.])/$label $new/g" README.md README.ko.md
	done
	echo "$name: $old -> $new"
}

case "${1:-}" in
	check)
		outdated ;;
	bump)
		shift
		changed=0
		while read -r name old new; do
			if [ "$#" -gt 0 ] && ! printf '%s\n' "$@" | grep -qx "$name"; then
				continue
			fi
			bump_one "$name" "$old" "$new"
			changed=1
		done < <(outdated)
		[ "$changed" = 1 ] || echo "all pinned RENKU Apps packages are current"
		;;
	*)
		sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
		exit 2 ;;
esac
