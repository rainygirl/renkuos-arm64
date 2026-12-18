#!/bin/bash
#
# Cross-compiles Mesa's "Virgl" OpenGL renderer add-on for RenkuOS arm64:
# OpenGL drawn by the Mac's GPU through virtio_gpu's virgl (docs/virgl-plan.md,
# arm64-patch 0113). Also glprobe, a GL test program.
#
#   tools/mesa-virgl/build.sh <cross-tools-dir> <haiku-sdk-dir> <out-dir>
#
# <cross-tools-dir>  build-renku-arm64-iso.sh's generated.arm64/cross-tools-arm64
#                    (with gcc_syslibs in ../build_packages)
# <haiku-sdk-dir>    develop/ of haiku_devel and lib/ of haiku, as Build ISO's
#                    "Haiku SDK" step keeps them
# <out-dir>          gets "Virgl" (the add-on), glprobe and SOURCES
#
# Mesa 22.0.5 -- the version of the image's own mesa package, whose libGL
# the add-on plugs into -- with HaikuPorts' patchset for it and
# tools/mesa-virgl/patches. virgl and softpipe only (no LLVM); zlib and expat
# built in (meson's fallbacks). Mesa is MIT licensed.
#
# Needs: meson, ninja, python3 with mako, bison, flex, curl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CROSS_DIR="$(cd "${1:?usage: build.sh <cross-tools-dir> <haiku-sdk-dir> <out-dir>}" && pwd)"
SDK="$(cd "${2:?haiku-sdk-dir}" && pwd)"
OUT="${3:?out-dir}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

MESA_VERSION=22.0.5
MESA_URL="https://archive.mesa3d.org/older-versions/22.x/mesa-$MESA_VERSION.tar.xz"
MESA_SHA256=5ee2dc06eff19e19b2867f12eb0db0905c9691c07974f6253f2f1443df4c7a35
HAIKUPORTS_REV=49102f3a00919b533ca4df9b409e0045df36f504
PATCHSET_URL="https://raw.githubusercontent.com/haikuports/haikuports/$HAIKUPORTS_REV/sys-libs/mesa/patches/mesa-$MESA_VERSION.patchset"

CROSS="$CROSS_DIR/bin/aarch64-unknown-haiku"
[ -x "$CROSS-g++" ] || { echo "no cross-compiler at $CROSS-g++" >&2; exit 1; }
SYSLIBS="$(ls -d "$CROSS_DIR"/../build_packages/gcc_syslibs-*-arm64/lib 2>/dev/null | head -1)"
[ -n "$SYSLIBS" ] || { echo "no gcc_syslibs next to $CROSS_DIR" >&2; exit 1; }
[ -d "$SDK/develop/headers" ] && [ -f "$SDK/lib/libbe.so" ] \
	|| { echo "no develop/headers or lib/libbe.so in $SDK" >&2; exit 1; }

WORK="${MESA_WORK:-$(mktemp -d)}"
mkdir -p "$WORK"
echo "work: $WORK"

# A sysroot as the compiler expects it: /boot/system/{develop,lib}
SYSROOT="$WORK/sysroot"
rm -rf "$SYSROOT"
mkdir -p "$SYSROOT/boot/system"
cp -a "$SDK/develop" "$SYSROOT/boot/system/develop"
cp -a "$SDK/lib" "$SYSROOT/boot/system/lib"
cp -a "$SYSLIBS"/. "$SYSROOT/boot/system/lib/"
# (haiku_devel's develop/lib entries are links to ../../lib, which is now there)
for f in "$SYSLIBS"/lib*.so*; do
	ln -sf "../../lib/$(basename "$f")" "$SYSROOT/boot/system/develop/lib/$(basename "$f")"
done

# The sources
SRC="$WORK/mesa-$MESA_VERSION"
if [ ! -d "$SRC" ]; then
	curl -fsSL --retry 3 -o "$WORK/mesa.tar.xz" "$MESA_URL"
	echo "$MESA_SHA256  $WORK/mesa.tar.xz" | sha256sum -c -
	tar -C "$WORK" -xJf "$WORK/mesa.tar.xz"
	curl -fsSL --retry 3 -o "$WORK/haikuports.patchset" "$PATCHSET_URL"
	(cd "$SRC" && patch -p1 --quiet < "$WORK/haikuports.patchset")
	for p in "$HERE"/patches/*.patch; do
		echo "applying $(basename "$p")"
		(cd "$SRC" && patch -p1 --quiet < "$p")
	done
	# the private headers some targets take from the running system's
	# /boot or /system, from the sysroot
	grep -rl --include=meson.build -e "'/boot/system/develop" -e "'/system/develop" "$SRC" \
		| while read -r f; do
			sed -i -e "s|'/boot/system/develop/|'$SYSROOT/boot/system/develop/|g" \
				-e "s|'/system/develop/|'$SYSROOT/boot/system/develop/|g" "$f"
		done
fi

cat > "$WORK/cross.ini" <<EOF
[binaries]
c = '$CROSS-gcc'
cpp = '$CROSS-g++'
ar = '$CROSS-ar'
strip = '$CROSS-strip'
pkgconfig = 'false'

[built-in options]
c_args = ['--sysroot=$SYSROOT']
cpp_args = ['--sysroot=$SYSROOT']
c_link_args = ['--sysroot=$SYSROOT', '-L$SYSROOT/boot/system/lib']
cpp_link_args = ['--sysroot=$SYSROOT', '-L$SYSROOT/boot/system/lib']

[host_machine]
system = 'haiku'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF

BUILD="$WORK/build"
rm -rf "$BUILD"
meson setup "$BUILD" "$SRC" --cross-file "$WORK/cross.ini" \
	--buildtype=release --prefix=/boot/system --wrap-mode=default \
	--force-fallback-for=zlib,expat -Dzlib:default_library=static \
	-Dexpat:default_library=static \
	-Dplatforms=haiku -Dgallium-drivers=swrast,virgl -Dvulkan-drivers= \
	-Ddri-drivers= -Dllvm=disabled -Dosmesa=false -Degl=disabled \
	-Dglx=disabled -Dgbm=disabled -Dzstd=disabled -Dvalgrind=disabled \
	-Dlibunwind=disabled -Dlmsensors=disabled -Dbuild-tests=false \
	-Dshared-glapi=enabled -Dgles1=disabled -Dgles2=enabled
# (the add-on and libGL, which it links against: their target names as
# this meson writes them)
targets="$(ninja -C "$BUILD" -t targets all | cut -d: -f1 \
	| grep -E '^src/(gallium/targets/haiku-softpipe/libvirglhgl|hgl/libGL)\.so[.0-9]*$' | sort -u)"
echo "targets: $targets"
[ -n "$targets" ] || { echo "no libvirglhgl/libGL targets" >&2; exit 1; }
# shellcheck disable=SC2086
ninja -C "$BUILD" $targets

ADDON="$(find "$BUILD/src/gallium/targets/haiku-softpipe" -maxdepth 1 -name 'libvirglhgl.so*' -type f | head -1)"
LIBGL_DIR="$BUILD/src/hgl"
ls -l "$LIBGL_DIR"/libGL* "$ADDON"
[ -e "$LIBGL_DIR/libGL.so" ] || ln -sf "$(basename "$(ls "$LIBGL_DIR"/libGL.so* | head -1)")" "$LIBGL_DIR/libGL.so"
"$CROSS-strip" -o "$OUT/Virgl" "$ADDON"
# (with its symbols, for a crash report that names them)
cp "$ADDON" "$OUT/Virgl.unstripped"
# nothing beyond what the image has: the GL kit, Haiku's own and libstdc++
needed="$("$CROSS-readelf" -d "$OUT/Virgl" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')"
for lib in $needed; do
	case "$lib" in
		libglapi.so.0|libGL.so.1|libbe.so|libroot.so|libnetwork.so|libtranslation.so|libstdc++.so.6|libgcc_s.so.1) ;;
		*) echo "Virgl needs $lib, which the image may not have" >&2; exit 1 ;;
	esac
done

"$CROSS-g++" --sysroot="$SYSROOT" -O2 -o "$OUT/glprobe" "$HERE/glprobe.cpp" \
	-I"$SRC/include" -I"$SRC/include/HaikuGL" -L"$SYSROOT/boot/system/lib" \
	-L"$LIBGL_DIR" -lGL -lbe

{
	echo "Mesa $MESA_VERSION ($MESA_URL, MIT), built $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "  + HaikuPorts $PATCHSET_URL"
	for p in "$HERE"/patches/*.patch; do echo "  + renku-arm64 tools/mesa-virgl/patches/$(basename "$p")"; done
	echo "  zlib and expat: meson's wraps, linked in"
	echo
	echo "Virgl needs: $("$CROSS-readelf" -d "$OUT/Virgl" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
	echo "glprobe needs: $("$CROSS-readelf" -d "$OUT/glprobe" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
} > "$OUT/SOURCES"
cat "$OUT/SOURCES"
ls -l "$OUT"
