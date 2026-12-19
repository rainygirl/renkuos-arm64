#!/bin/bash
#
# release-sums.sh <tag> <file>
#
# Prints the SHA-256 that release <tag>'s signed SHA256SUMS gives <file>
# (renku-arm64-live-current.iso, ...). The release workflow signs that
# list with this project's key (ECDSA P-256, `openssl dgst -sha256 -sign`)
# and uploads it as SHA256SUMS and SHA256SUMS.sig; this checks the
# signature against the two keys below (the signing key and a backup kept
# off GitHub) with nothing but the openssl every Mac has. A GitHub account
# or token taken over can replace a release's files and the SHA-256 GitHub
# shows for them, but not sign them.
#
# Exits 0 having printed it; 2 when the release is from before releases
# were signed (older than RELEASES_SIGNED_FROM) and has no list -- the
# caller then goes by the SHA-256 GitHub gives, as before; 1 otherwise (no
# list, a bad signature, the file not in it): the image is not to be used.
#
# RENKU_RELEASE_DOWNLOAD replaces https://github.com/<repo>/releases/download
# (a test's file:// copy). With a file:// one only, RENKU_RELEASE_TEST_PUBKEY
# (a PEM file) is a third key a list may be signed with: a test's own, for
# a "release" it made on the disk (tests/virgl-fetch.sh). A release from
# GitHub is taken only as this project's two keys sign it.
set -euo pipefail

REPO="${RENKU_REPO:-rainygirl/renkuos-arm64}"
BASE="${RENKU_RELEASE_DOWNLOAD:-https://github.com/$REPO/releases/download}"
RELEASES_SIGNED_FROM="2026.12.16"
# signing key, fingerprint 02dbdadd2fa5a93f... (its private half a secret
# of the release workflow, RELEASE_SIGNING_KEY)
PUBKEY='-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEffkQWyXI8InjUAx5d43MmHYZN3m5
R7CdKfXywG0nyKoURymiqurrz6OT+LfSHeFgnocn4L3VcrtbxFcM16StNA==
-----END PUBLIC KEY-----'
# backup key, fingerprint 8895eb5a95a35245... (kept off GitHub)
PUBKEY_BACKUP='-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEEtIfR5BvbZaqy467G9crMzLklw6+
FXVyLClILwSZyABWuNxWnaSUIPLulZIv1tgs3i1G9G2IDQGqvBot1jhDUA==
-----END PUBLIC KEY-----'

tag="${1:?usage: release-sums.sh <tag> <file>}"
file="${2:?usage: release-sums.sh <tag> <file>}"
case "$tag" in
	*[!0-9.]*|"") echo "release-sums: not a release: $tag" >&2; exit 1 ;;
esac

t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
signed_era() {	# is $tag RELEASES_SIGNED_FROM or newer
	[ "$(printf '%s\n%s\n' "$tag" "$RELEASES_SIGNED_FROM" | sort -V | head -1)" = "$RELEASES_SIGNED_FROM" ]
}
get() {	# (curl --retry can end 0 on a file:// it could not read)
	curl -fsSL --retry 3 --max-time 30 -o "$t/$1" "$2" 2>/dev/null && [ -s "$t/$1" ]
}
if ! get SHA256SUMS "$BASE/$tag/SHA256SUMS" || ! get sig "$BASE/$tag/SHA256SUMS.sig"; then
	if signed_era; then
		echo "release-sums: $tag has no signed SHA256SUMS -- not using it" >&2
		exit 1
	fi
	exit 2
fi
printf '%s\n' "$PUBKEY" > "$t/signing.pem"
printf '%s\n' "$PUBKEY_BACKUP" > "$t/backup.pem"
keys="signing backup"
case "$BASE" in
	file://*)
		if [ -n "${RENKU_RELEASE_TEST_PUBKEY:-}" ]; then
			cp "$RENKU_RELEASE_TEST_PUBKEY" "$t/test.pem"
			keys="$keys test"
		fi ;;
esac
ok=""
for key in $keys; do
	if openssl dgst -sha256 -verify "$t/$key.pem" -signature "$t/sig" "$t/SHA256SUMS" >/dev/null 2>&1; then
		ok="$key"
		break
	fi
done
[ -n "$ok" ] || { echo "release-sums: $tag's SHA256SUMS is NOT signed by this project's key -- not using it" >&2; exit 1; }
sha="$(awk -v f="$file" '$2 == f || $2 == "*" f { print $1; exit }' "$t/SHA256SUMS")"
case "$sha" in
	[0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
	*) echo "release-sums: $file is not in $tag's signed SHA256SUMS" >&2; exit 1 ;;
esac
[ "${#sha}" = 64 ] || { echo "release-sums: $file: not a SHA-256 in $tag's list" >&2; exit 1; }
echo "$sha"
