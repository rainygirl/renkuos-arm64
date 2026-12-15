#!/bin/bash
#
# The packages this port takes from RENKU Apps (pkgman.rainygirl.com/arm64),
# checked against that repository's signed SHA256SUMS.
#
#   tools/pkgman-packages.sh sums <dir>
#       Downloads SHA256SUMS and SHA256SUMS.sig, checks the Ed25519
#       signature with one of the two keys below (the ones verify-repo.sh
#       uses), and only then writes <dir>/SHA256SUMS.
#   tools/pkgman-packages.sh fetch [--dry-run] <SHA256SUMS> <dest> <file>...
#       For each package file name (name-version-arch.hpkg): if the signed
#       list has it, puts the published file in <dest> (a copy already
#       there is kept when its SHA-256 is right) and checks its SHA-256.
#       Prints "pkgman<TAB>file" for those, "local<TAB>file" for the rest,
#       on stdout. --dry-run downloads nothing: it only asks the server
#       whether each one is there.
#   tools/pkgman-packages.sh check <SHA256SUMS> <dir>
#       Every *.hpkg under <dir> whose name the signed list has must have
#       the SHA-256 it lists. Fails otherwise.
#   tools/pkgman-packages.sh check-iso <iso> [bfs_shell]
#       Gets the signed list, copies system/packages out of every BFS
#       partition of the ISO with the host bfs_shell the build makes, and
#       runs check on them. On macOS it runs in the build container
#       ($RENKU_CONTAINER, default haiku-builder).
#
# RENKU_ALLOW_PACKAGE_MISMATCH=1 makes check and check-iso report a
# mismatch and succeed anyway; nothing else does.
# RENKU_PKGMAN_URL overrides the repository (default
# https://pkgman.rainygirl.com/arm64).
set -euo pipefail

PKGMAN_URL="${RENKU_PKGMAN_URL:-https://pkgman.rainygirl.com/arm64}"
# signing key, fingerprint 1d8a1481ca875e51...
PUBKEY='-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEADZT5/zWLDTgN26iS2NQxrKFwPfXLCtfKf3vCwnbKFis=
-----END PUBLIC KEY-----'
# backup key, fingerprint 6067a46eeae3cbea...
PUBKEY_BACKUP='-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAcI/psrO8bDFOZ+Q3eXLRfKY9HA6wqcC3i4uoCo1mPFc=
-----END PUBLIC KEY-----'

TMPS=()
trap 'rm -rf ${TMPS[@]+"${TMPS[@]}"}' EXIT
newtmp() { NEWTMP="$(mktemp -d)"; TMPS+=("$NEWTMP"); }	# not in a $(...): it adds to TMPS

say() { printf '%s\n' "$*" >&2; }
die() { printf 'pkgman-packages: %s\n' "$*" >&2; exit 1; }

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
	else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# the SHA-256 values the list gives packages/<file> (a file may be listed
# more than once, an earlier published copy of the same name)
listed() { awk -v p="packages/$2" '$2 == p { print $1 }' "$1"; }

cmd_sums() {
	local dir="$1" t
	mkdir -p "$dir"
	newtmp
	t="$NEWTMP"
	printf '%s\n' "$PUBKEY" > "$t/pub.pem"
	printf '%s\n' "$PUBKEY_BACKUP" > "$t/pub-backup.pem"
	curl -fsSL --retry 5 -o "$t/SHA256SUMS" "$PKGMAN_URL/SHA256SUMS" \
		|| die "cannot download $PKGMAN_URL/SHA256SUMS"
	curl -fsSL --retry 5 -o "$t/sig.b64" "$PKGMAN_URL/SHA256SUMS.sig" \
		|| die "cannot download $PKGMAN_URL/SHA256SUMS.sig"
	openssl base64 -d -A -in "$t/sig.b64" -out "$t/sig.bin" 2>/dev/null \
		|| die "SHA256SUMS.sig is not base64"
	local key
	for key in pub pub-backup; do
		if openssl pkeyutl -verify -pubin -inkey "$t/$key.pem" -rawin \
				-in "$t/SHA256SUMS" -sigfile "$t/sig.bin" >/dev/null 2>&1; then
			say "SHA256SUMS of $PKGMAN_URL: signature ok ($([ $key = pub ] && echo signing || echo backup) key)"
			cp "$t/SHA256SUMS" "$dir/SHA256SUMS"
			return 0
		fi
	done
	die "$PKGMAN_URL/SHA256SUMS is NOT signed by either key -- refusing to use it"
}

cmd_fetch() {
	local dry=0
	[ "${1:-}" = "--dry-run" ] && { dry=1; shift; }
	local sums="$1" dest="$2" file want got name others failed=0
	shift 2
	[ -f "$sums" ] || die "no $sums"
	mkdir -p "$dest"
	for file in "$@"; do
		want="$(listed "$sums" "$file")"
		if [ -z "$want" ]; then
			name="${file%%-*}"
			others="$(awk -v n="packages/$name-" 'index($2, n) == 1 { sub("packages/", "", $2); print $2 }' "$sums" | tr '\n' ' ')"
			say "local   $file -- not published at this version${others:+ (RENKU Apps has: ${others% })}"
			printf 'local\t%s\n' "$file"
			continue
		fi
		if [ "$dry" = 1 ]; then
			if curl -fsSI --retry 3 -o /dev/null "$PKGMAN_URL/packages/$file"; then
				say "pkgman  $file -- would download and check against $want"
				printf 'pkgman\t%s\n' "$file"
			else
				say "FAIL    $file -- listed, but $PKGMAN_URL/packages/$file is not there"
				failed=1
			fi
			continue
		fi
		if [ -f "$dest/$file" ] && grep -qx "$(sha256 "$dest/$file")" <<<"$want"; then
			say "pkgman  $file -- already here, $(sha256 "$dest/$file")"
			printf 'pkgman\t%s\n' "$file"
			continue
		fi
		rm -f "$dest/$file"
		if ! curl -fsSL --retry 5 -o "$dest/$file.part" "$PKGMAN_URL/packages/$file"; then
			rm -f "$dest/$file.part"
			say "FAIL    $file -- cannot download $PKGMAN_URL/packages/$file"
			failed=1
			continue
		fi
		got="$(sha256 "$dest/$file.part")"
		if ! grep -qx "$got" <<<"$want"; then
			rm -f "$dest/$file.part"
			say "FAIL    $file -- downloaded $got, the signed list says $(echo "$want" | tr '\n' ' ')"
			failed=1
			continue
		fi
		mv "$dest/$file.part" "$dest/$file"
		say "pkgman  $file -- downloaded, $got"
		printf 'pkgman\t%s\n' "$file"
	done
	[ "$failed" = 0 ] || die "could not get every published package from $PKGMAN_URL"
}

cmd_check() {
	local sums="$1" dir="$2" f file want got n=0 bad=0 others
	[ -f "$sums" ] || die "no $sums"
	while IFS= read -r -d '' f; do
		file="$(basename "$f")"
		want="$(listed "$sums" "$file")"
		if [ -z "$want" ]; then
			others="$(awk -v n="packages/${file%%-*}-" 'index($2, n) == 1 { sub("packages/", "", $2); print $2 }' "$sums" | tr '\n' ' ')"
			[ -z "$others" ] || say "note    $file -- RENKU Apps publishes another version: ${others% }"
			continue
		fi
		n=$((n + 1))
		got="$(sha256 "$f")"
		if grep -qx "$got" <<<"$want"; then
			say "ok      $file $got"
		else
			say "MISMATCH $file: image $got, signed list $(echo "$want" | tr '\n' ' ')"
			bad=$((bad + 1))
		fi
	done < <(find "$dir" -name '*.hpkg' -type f -print0 | sort -z)
	say "$n package(s) in the image are published in $PKGMAN_URL; $bad differ"
	if [ "$bad" -gt 0 ]; then
		if [ "${RENKU_ALLOW_PACKAGE_MISMATCH:-0}" = 1 ]; then
			say "WARNING: continuing anyway (RENKU_ALLOW_PACKAGE_MISMATCH=1)"
			return 0
		fi
		die "the image does not carry what RENKU Apps publishes (RENKU_ALLOW_PACKAGE_MISMATCH=1 to ship it anyway)"
	fi
}

cmd_check_iso() {
	local iso="$1" bfs="${2:-}" t
	[ -f "$iso" ] || die "no $iso"
	if [ "$(uname -s)" = Darwin ]; then
		local c="${RENKU_CONTAINER:-haiku-builder}" docker=docker
		command -v docker >/dev/null 2>&1 || docker=/Applications/Docker.app/Contents/Resources/bin/docker
		"$docker" exec "$c" mkdir -p /root/pkgman-check
		"$docker" cp "${BASH_SOURCE[0]}" "$c:/root/pkgman-check/pkgman-packages.sh"
		"$docker" cp "$iso" "$c:/root/pkgman-check/image.iso"
		local rc=0
		"$docker" exec -e RENKU_ALLOW_PACKAGE_MISMATCH="${RENKU_ALLOW_PACKAGE_MISMATCH:-0}" \
			-e RENKU_PKGMAN_URL="$PKGMAN_URL" "$c" \
			bash /root/pkgman-check/pkgman-packages.sh check-iso /root/pkgman-check/image.iso $bfs || rc=$?
		"$docker" exec "$c" rm -rf /root/pkgman-check
		return "$rc"
	fi
	if [ -z "$bfs" ]; then
		bfs="$(find "${RENKU_WORK_DIR:-$HOME/renku-arm64-work}/generated.arm64/objects" \
			-path '*/tools/bfs_shell/bfs_shell' -type f 2>/dev/null | head -1)"
	fi
	[ -n "$bfs" ] && [ -x "$bfs" ] || die "no bfs_shell (the build makes one; give its path)"
	newtmp
	t="$NEWTMP"
	cmd_sums "$t"
	# the MBR's BFS partitions (type 0xeb): start and size in sectors
	local parts start size i=0
	parts="$(python3 -I -c '
import struct, sys
with open(sys.argv[1], "rb") as f:
    mbr = f.read(512)
for i in range(4):
    e = mbr[446 + 16 * i:462 + 16 * i]
    if e[4] == 0xEB:
        print(*struct.unpack("<II", e[8:16]))
' "$iso")"
	[ -n "$parts" ] || die "$iso has no BFS partition"
	while read -r start size; do
		i=$((i + 1))
		printf 'cp -r /myfs/system/packages :%s/p%s\nexit\n' "$t" "$i" \
			| "$bfs" --start-offset $((start * 512)) --end-offset $(((start + size) * 512)) "$iso" >/dev/null 2>&1 \
			|| die "bfs_shell could not read partition $i of $iso"
	done <<<"$parts"
	[ -n "$(find "$t" -name '*.hpkg' -print -quit)" ] || die "no packages found in $iso"
	say "$(find "$t" -name '*.hpkg' | wc -l | tr -d ' ') package(s) in $(basename "$iso")"
	cmd_check "$t/SHA256SUMS" "$t"
}

case "${1:-}" in
	sums)      [ $# = 2 ] || die "usage: $0 sums <dir>"; cmd_sums "$2" ;;
	fetch)     shift; [ $# -ge 2 ] || die "usage: $0 fetch [--dry-run] <SHA256SUMS> <dest> <file>..."; cmd_fetch "$@" ;;
	check)     [ $# = 3 ] || die "usage: $0 check <SHA256SUMS> <dir>"; cmd_check "$2" "$3" ;;
	check-iso) [ $# -ge 2 ] || die "usage: $0 check-iso <iso> [bfs_shell]"; cmd_check_iso "$2" "${3:-}" ;;
	*)         sed -n '3,28p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
