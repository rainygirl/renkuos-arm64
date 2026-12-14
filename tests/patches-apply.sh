#!/bin/bash
#
# Checks that arm64-patch/patches/ applies, in order, to the RenkuOS/Source
# commit build-renku-arm64-iso.sh builds -- the first thing a build does,
# minutes into it, and the first thing to break when either side moves.
#
#   tests/patches-apply.sh [checkout]
#
# Fetches only that one commit (shallow) into a temporary directory, or
# into `checkout` if given (reused if it is already a clone; it is reset).
# HAIKU_TREE_GIT_URL / HAIKU_TREE_GIT_REF override what to check against,
# as they do for the build -- e.g. a newer upstream commit, to see what a
# rebase would run into.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The build script's own defaults, so the two never disagree.
default_of() {
	sed -n "s/^$1=\"\${$1:-\(.*\)}\"\$/\1/p" "$DIR/build-renku-arm64-iso.sh" | head -1
}
URL="${HAIKU_TREE_GIT_URL:-$(default_of HAIKU_TREE_GIT_URL)}"
REF="${HAIKU_TREE_GIT_REF:-$(default_of HAIKU_TREE_GIT_REF)}"
[ -n "$URL" ] && [ -n "$REF" ] || { echo "could not read the tree's URL/ref from build-renku-arm64-iso.sh" >&2; exit 1; }

TREE="${1:-}"
if [ -z "$TREE" ]; then
	TREE="$(mktemp -d)"
	trap 'rm -rf "$TREE"' EXIT
fi
mkdir -p "$TREE"
if [ ! -d "$TREE/.git" ]; then
	git -C "$TREE" init -q
	git -C "$TREE" remote add origin "$URL"
fi
echo "fetching $URL $REF"
git -C "$TREE" fetch -q --depth 1 origin "$REF"
git -C "$TREE" checkout -q --force --detach FETCH_HEAD
git -C "$TREE" reset -q --hard FETCH_HEAD
git -C "$TREE" clean -qfdx
git -C "$TREE" log -1 --oneline

failed=0
for p in "$DIR"/arm64-patch/patches/*.patch; do
	name="$(basename "$p")"
	if git -C "$TREE" apply --whitespace=nowarn --check "$p" 2>"$TREE/.apply-error"; then
		git -C "$TREE" apply --whitespace=nowarn "$p"
		echo "ok    $name"
	else
		echo "FAIL  $name"
		sed 's/^/      /' "$TREE/.apply-error"
		failed=1
		break	# later patches build on this one
	fi
done
rm -f "$TREE/.apply-error"
[ "$failed" = 0 ] && echo "all patches apply" || exit 1
