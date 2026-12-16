#!/bin/bash
#
# C++ exceptions in a program linked by the arm64 cross-compiler the way a
# port outside Haiku's own build links one (R SMB's tools/cross-build.sh,
# anything built with tools/fetch-devel-sdk.sh): the driver's own libraries,
# against the build's haiku_devel and gcc_syslibs.
#
#   tests/cxx-exceptions.sh <work-dir> <output>
#
# <work-dir> is build-renku-arm64-iso.sh's work directory, after a build.
# Builds the program into <output> and fails if it carries an unwinder of
# its own: one linked in from the cross-compiler's libgcc.a, with which the
# program registers its frames where libgcc_s.so.1 -- what unwinds a throw --
# never looks, so that every throw ends in std::terminate (see the build's
# "link programs against libgcc_s" step). tests/desktop-e2e.sh runs the
# program in the guest (E2E_CXX_BIN): it throws and catches, and says
# "cxx-exceptions: ok".
#
# On a Mac the build is in the haiku-builder container: give the work
# directory's path there (/root/renku-arm64-work) and this runs in the
# container (RENKU_CONTAINER, default haiku-builder), <output> on the Mac.
set -euo pipefail
WORK="${1:?usage: tests/cxx-exceptions.sh <work-dir> <output>}"
OUT="${2:?usage: tests/cxx-exceptions.sh <work-dir> <output>}"
CONTAINER="${RENKU_CONTAINER:-haiku-builder}"

if [ ! -d "$WORK/generated.arm64" ]; then
	command -v docker >/dev/null 2>&1 && docker exec "$CONTAINER" test -d "$WORK/generated.arm64" 2>/dev/null \
		|| { echo "no build in $WORK (nor in container $CONTAINER)" >&2; exit 1; }
	inside="/tmp/cxx-exceptions.$$"
	status=0
	docker exec -i "$CONTAINER" bash -s -- "$WORK" "$inside" <"${BASH_SOURCE[0]}" || status=$?
	if [ "$status" = 0 ]; then
		docker cp "$CONTAINER:$inside" "$OUT" >/dev/null || status=$?
	fi
	docker exec "$CONTAINER" rm -f "$inside" || true
	exit "$status"
fi

GEN="$WORK/generated.arm64"
CROSS="$GEN/cross-tools-arm64/bin/aarch64-unknown-haiku"
PACKAGES="$GEN/objects/haiku/arm64/packaging/packages_build/minimum"
SYSLIBS="$(ls -d "$GEN"/build_packages/gcc_syslibs-*-arm64/lib 2>/dev/null | head -1)"
[ -x "$CROSS-g++" ] || { echo "no cross-compiler in $GEN" >&2; exit 1; }
[ -d "$PACKAGES/hpkg_-haiku_devel.hpkg/contents/develop" ] || { echo "no haiku_devel in $PACKAGES" >&2; exit 1; }
[ -n "$SYSLIBS" ] || { echo "no gcc_syslibs in $GEN/build_packages" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/sysroot/boot/system"
ln -s "$PACKAGES/hpkg_-haiku_devel.hpkg/contents/develop" "$TMP/sysroot/boot/system/develop"

cat > "$TMP/cxx-exceptions.cpp" <<'EOF'
// Throws and catches: in main, through frames whose destructors must run,
// from inside libstdc++.so, and a rethrow. Without a working unwinder the
// first throw ends the program (std::terminate).
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

static int sDestroyed;
struct Guard {
	~Guard() { sDestroyed++; }
};

__attribute__((noinline)) static void Deep(int depth)
{
	Guard guard;
	if (depth == 0)
		throw std::runtime_error("deep");
	Deep(depth - 1);
}

int main()
{
	int caught = 0;
	try {
		throw 42;
	} catch (int value) {
		caught += value == 42;
	}
	try {
		Deep(3);
	} catch (const std::exception& error) {
		caught += std::string(error.what()) == "deep" && sDestroyed == 4;
	}
	try {
		std::vector<int> empty;
		empty.at(1);
	} catch (const std::out_of_range&) {
		caught++;
	}
	try {
		try {
			throw 1;
		} catch (...) {
			throw;
		}
	} catch (int) {
		caught++;
	}
	if (caught != 4) {
		printf("cxx-exceptions: FAIL, %d of 4 caught as expected\n", caught);
		return 1;
	}
	puts("cxx-exceptions: ok");
	return 0;
}
EOF

"$CROSS-g++" --sysroot="$TMP/sysroot" -O2 -o "$TMP/cxx-exceptions" "$TMP/cxx-exceptions.cpp" \
	-L"$PACKAGES/hpkg_-haiku.hpkg/contents/lib" -L"$PACKAGES/hpkg_-haiku_devel.hpkg/contents/develop/lib" \
	-L"$SYSLIBS"

own="$("$CROSS-nm" "$TMP/cxx-exceptions" | awk '$2 ~ /^[tT]$/ && ($3 == "_Unwind_Find_FDE" || $3 == "__register_frame_info" || $3 == "_Unwind_RaiseException")' || true)"
if [ -n "$own" ]; then
	echo "FAIL  the cross-compiler linked an unwinder into the program (from its libgcc.a):" >&2
	echo "$own" >&2
	exit 1
fi
echo "ok    the program has no unwinder of its own (needs: $("$CROSS-readelf" -d "$TMP/cxx-exceptions" \
	| sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' '))"
mkdir -p "$(dirname "$OUT")"
cp "$TMP/cxx-exceptions" "$OUT"
