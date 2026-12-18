#!/bin/bash
#
# Builds a QEMU for Apple Silicon Macs with virtio-gpu-gl (virgl): the
# guest's OpenGL replayed by virglrenderer on ANGLE over Metal, and shown by
# QEMU's cocoa display (-display cocoa,gl=es). See docs/virgl-plan.md.
#
#   tools/qemu-virgl/build.sh [stage...]     (default: all)
#
# Stages: angle, epoxy, virgl, qemu, bundle. The result is
# $QV_OUT/qemu-virgl-macos-arm64.tar.gz, a folder the launcher takes as
# RENKU_QEMU_DIR (RENKU_GPU=virgl):
#
#   bin/qemu-system-aarch64 bin/qemu-img bin/qemu-io
#   lib/        ANGLE (libEGL, libGLESv2), libepoxy, virglrenderer, and the
#               Homebrew libraries these link against, install names
#               rewritten to @rpath
#   share/qemu/ firmware and keymaps
#   SOURCES     every source and patch it was built from
#
# The work is Akihiko Odaki's (https://github.com/akihikodaki/v): QEMU with
# "Support Virgil 3D renderer on macOS", and his virglrenderer, libepoxy and
# ANGLE branches for ANGLE's EGL on Metal; pinned below by commit. Our own
# changes to QEMU are tools/qemu-virgl/patches/*.patch. Licenses: QEMU
# GPL-2.0, virglrenderer MIT, libepoxy MIT, ANGLE BSD-3-Clause.
#
# Needs: macOS on arm64, Xcode (ANGLE's Metal backend), Homebrew with
# meson ninja pkg-config glib pixman libslirp libusb zstd libpng jpeg-turbo,
# python3 with PyYAML (virglrenderer), and many GB of disk for ANGLE.
#
# Environment: QV_WORK (default ./qemu-virgl-work), QV_OUT (default
# $QV_WORK/out), QV_JOBS.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

QEMU_URL=https://github.com/akihikodaki/qemu.git
QEMU_REV=29d25d77c771ecd9a9b901aa631d19ad4a886b77            # 11.0.0 + virgl on macOS
VIRGL_URL=https://github.com/akihikodaki/virglrenderer.git
VIRGL_REV=619f0a056a4c13b9e57a5d6f9de426f2bf7069db           # branch v
EPOXY_URL=https://github.com/akihikodaki/libepoxy.git
EPOXY_REV=923f67e8064687aaa7aa0a4fd064c6e4782ca985           # branch v
ANGLE_URL=https://github.com/akihikodaki/angle.git
ANGLE_REV=b4f38bcd8f6366c11546e12849b823cdcaa134ba
DEPOT_URL=https://chromium.googlesource.com/chromium/tools/depot_tools.git
DEPOT_REV=06b875921815b3d28e6f739b2f31138a233c53bd

WORK="${QV_WORK:-$PWD/qemu-virgl-work}"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
OUT="${QV_OUT:-$WORK/out}"
SRC="$WORK/src"
PREFIX="$WORK/prefix"            # everything but ANGLE
ANGLE_PREFIX="$WORK/angle-prefix" # ANGLE alone: cached on its own
JOBS="${QV_JOBS:-$(sysctl -n hw.ncpu)}"
BREW="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"

[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || { echo "macOS on arm64 only" >&2; exit 1; }

log() { printf '\n=== %s\n' "$*"; }

# fetch DIR URL REV: a shallow checkout of one commit
fetch() {
	local dir="$1" url="$2" rev="$3"
	if [ -d "$dir/.git" ] && [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$rev" ]; then
		return 0
	fi
	rm -rf "$dir"
	git init -q "$dir"
	git -C "$dir" remote add origin "$url"
	git -C "$dir" fetch -q --depth 1 origin "$rev"
	git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$ANGLE_PREFIX/lib/pkgconfig:$BREW/lib/pkgconfig"

stage_angle() {
	log "ANGLE $ANGLE_REV"
	if [ -f "$ANGLE_PREFIX/.rev" ] && [ "$(cat "$ANGLE_PREFIX/.rev")" = "$ANGLE_REV" ]; then
		echo "already built"
		return 0
	fi
	fetch "$SRC/depot_tools" "$DEPOT_URL" "$DEPOT_REV"
	export DEPOT_TOOLS_UPDATE=0 DEPOT_TOOLS_METRICS=0
	export PATH="$SRC/depot_tools:$PATH"
	# (its tools without updating it: DEPOT_TOOLS_UPDATE=0 skips this too)
	"$SRC/depot_tools/ensure_bootstrap"
	fetch "$SRC/angle" "$ANGLE_URL" "$ANGLE_REV"
	(
		cd "$SRC/angle"
		[ -f .gclient ] || python3 scripts/bootstrap.py
		gclient sync -D --no-history --shallow -j "$JOBS"
		# Metal only: no Vulkan/GL/null back ends, no tests
		# (gn takes no tabs in its arguments: one line, spaces)
		local args=(is_debug=false is_component_build=false
			angle_enable_metal=true angle_enable_vulkan=false angle_enable_gl=false
			angle_enable_null=false angle_enable_swiftshader=false angle_enable_wgpu=false
			angle_build_tests=false angle_has_frame_capture=false
			"install_prefix=\"$ANGLE_PREFIX\"")
		gn gen out/rel --args="${args[*]}"
		ninja -C out/rel install_angle
	)
	# for libepoxy's headers check and QEMU's has_header: pkg-config files.
	# EGL_NO_PLATFORM_SPECIFIC_TYPES: eglplatform.h's __APPLE__ case makes
	# EGLNativeDisplayType an int, which QEMU's egl-helpers.c passes as a
	# pointer (an error with today's clang); ANGLE takes void * anyway.
	mkdir -p "$ANGLE_PREFIX/lib/pkgconfig"
	for pc in egl:EGL glesv2:GLESv2; do
		cat > "$ANGLE_PREFIX/lib/pkgconfig/${pc%%:*}.pc" <<-EOF
		prefix=$ANGLE_PREFIX
		Name: ${pc%%:*}
		Description: ANGLE's ${pc#*:}
		Version: 1.5
		Libs: -L\${prefix}/lib -l${pc#*:}
		Cflags: -I\${prefix}/include -DEGL_NO_PLATFORM_SPECIFIC_TYPES
		EOF
	done
	echo "$ANGLE_REV" > "$ANGLE_PREFIX/.rev"
}

stage_epoxy() {
	log "libepoxy $EPOXY_REV"
	fetch "$SRC/libepoxy" "$EPOXY_URL" "$EPOXY_REV"
	git -C "$SRC/libepoxy" checkout -q -- .
	# libepoxy dlopens ANGLE by bare name; look next to libepoxy instead
	# (@rpath = the bundle's lib/), so no DYLD_* variable is needed
	sed -i '' -e 's|"libEGL.dylib"|"@rpath/libEGL.dylib"|' \
		-e 's|"libGLESv2.dylib"|"@rpath/libGLESv2.dylib"|' \
		-e 's|"libGLESv1_CM.dylib"|"@rpath/libGLESv1_CM.dylib"|' \
		"$SRC/libepoxy/src/dispatch_common.c"
	grep -q '@rpath/libEGL.dylib' "$SRC/libepoxy/src/dispatch_common.c"
	rm -rf "$WORK/build/libepoxy"
	meson setup --prefix="$PREFIX" --libdir=lib -Degl=yes -Dglx=no -Dx11=false -Dtests=false \
		"$WORK/build/libepoxy" "$SRC/libepoxy"
	meson install -C "$WORK/build/libepoxy"
	install_name_tool -add_rpath @loader_path "$PREFIX/lib/libepoxy.0.dylib" 2>/dev/null || true
}

stage_virgl() {
	log "virglrenderer $VIRGL_REV"
	fetch "$SRC/virglrenderer" "$VIRGL_URL" "$VIRGL_REV"
	rm -rf "$WORK/build/virglrenderer"
	meson setup --prefix="$PREFIX" --libdir=lib -Dtests=false \
		"$WORK/build/virglrenderer" "$SRC/virglrenderer"
	meson install -C "$WORK/build/virglrenderer"
}

stage_qemu() {
	log "QEMU $QEMU_REV"
	fetch "$SRC/qemu" "$QEMU_URL" "$QEMU_REV"
	git -C "$SRC/qemu" reset -q --hard
	git -C "$SRC/qemu" clean -qfdx
	for p in "$HERE"/patches/*.patch; do
		[ -f "$p" ] || continue
		echo "applying $(basename "$p")"
		git -C "$SRC/qemu" apply --whitespace=nowarn "$p"
	done
	rm -rf "$WORK/build/qemu"
	mkdir -p "$WORK/build/qemu"
	(
		cd "$WORK/build/qemu"
		"$SRC/qemu/configure" --prefix="$PREFIX" --target-list=aarch64-softmmu \
			--disable-werror --disable-docs --disable-gtk --disable-sdl --disable-gnutls \
			--disable-libssh --disable-curl --disable-dbus-display --disable-pvg \
			--enable-cocoa --enable-hvf --enable-opengl --enable-virglrenderer \
			--enable-slirp --enable-coreaudio --enable-libusb --enable-vmnet --enable-zstd
		make -j"$JOBS"
		make install
	)
	"$PREFIX/bin/qemu-system-aarch64" -device help | grep -q virtio-gpu-gl-pci \
		|| { echo "built QEMU has no virtio-gpu-gl-pci" >&2; exit 1; }
}

# Copies DIR's Mach-O files' non-system dependencies into DIR/lib, rewriting
# every reference to @rpath/<name>.
is_macho() { file -b "$1" | grep -q 'Mach-O'; }
bundle_deps() {
	local root="$1" changed=1 f dep name
	while [ "$changed" = 1 ]; do
		changed=0
		for f in "$root"/bin/* "$root"/lib/*.dylib; do
			[ -f "$f" ] && is_macho "$f" || continue
			while read -r dep; do
				case "$dep" in
					/System/*|/usr/lib/*|@*) continue ;;
				esac
				name="$(basename "$dep")"
				if [ ! -f "$root/lib/$name" ]; then
					cp -L "$dep" "$root/lib/$name"
					chmod u+w "$root/lib/$name"
					changed=1
				fi
				install_name_tool -change "$dep" "@rpath/$name" "$f" 2>/dev/null
			done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
		done
	done
	for f in "$root"/lib/*.dylib; do
		install_name_tool -id "@rpath/$(basename "$f")" "$f" 2>/dev/null
		otool -l "$f" | grep -q 'path @loader_path ' \
			|| install_name_tool -add_rpath @loader_path "$f" 2>/dev/null || true
	done
	for f in "$root"/bin/*; do
		is_macho "$f" || continue
		otool -l "$f" | grep -q 'path @executable_path/../lib ' \
			|| install_name_tool -add_rpath @executable_path/../lib "$f"
	done
}

stage_bundle() {
	log "bundle"
	local b="$WORK/bundle/qemu-virgl"
	rm -rf "$WORK/bundle"
	mkdir -p "$b/bin" "$b/lib" "$b/share"
	cp "$PREFIX/bin/qemu-system-aarch64" "$PREFIX/bin/qemu-img" "$PREFIX/bin/qemu-io" "$b/bin/"
	cp -R "$PREFIX/share/qemu" "$b/share/"
	# (what QEMU's firmware lookup and the launcher need; the rest is other
	# machines' firmware)
	find "$b/share/qemu" -maxdepth 1 -type f \( -name 'edk2-*' -a ! -name 'edk2-aarch64-*' -a ! -name 'edk2-arm-*' \) -delete
	cp -L "$ANGLE_PREFIX"/lib/libEGL.dylib "$ANGLE_PREFIX"/lib/libGLESv2.dylib "$b/lib/"
	cp -L "$PREFIX"/lib/libepoxy.0.dylib "$PREFIX"/lib/libvirglrenderer.1.dylib "$b/lib/"
	chmod -R u+w "$b"
	bundle_deps "$b"
	# hvf needs its entitlement; every rewritten file needs a signature
	for f in "$b"/lib/*.dylib; do codesign --force -s - "$f"; done
	codesign --force -s - --entitlements "$SRC/qemu/accel/hvf/entitlements.plist" "$b/bin/qemu-system-aarch64"
	for f in "$b/bin/qemu-img" "$b/bin/qemu-io"; do codesign --force -s - "$f"; done
	{
		echo "QEMU for RenkuOS with virtio-gpu-gl (virgl), built $(date -u +%Y-%m-%dT%H:%M:%SZ)"
		echo "by tools/qemu-virgl/build.sh of https://github.com/rainygirl/renkuos-arm64"
		echo
		echo "qemu           $QEMU_URL $QEMU_REV (GPL-2.0)"
		for p in "$HERE"/patches/*.patch; do [ -f "$p" ] && echo "  + patch $(basename "$p") ($(shasum -a 256 "$p" | cut -c1-16))"; done
		echo "virglrenderer  $VIRGL_URL $VIRGL_REV (MIT)"
		echo "libepoxy       $EPOXY_URL $EPOXY_REV (MIT), dlopen names made @rpath/"
		echo "ANGLE          $ANGLE_URL $ANGLE_REV (BSD-3-Clause)"
		echo
		echo "Other libraries, from Homebrew:"
		for f in "$b"/lib/*.dylib; do echo "  $(basename "$f")"; done
	} > "$b/SOURCES"
	cp "$HERE"/patches/*.patch "$b/" 2>/dev/null || true
	# does it start, and find its libraries without Homebrew's paths?
	"$b/bin/qemu-system-aarch64" --version
	"$b/bin/qemu-system-aarch64" -device help | grep virtio-gpu-gl
	if otool -L "$b"/bin/* "$b"/lib/*.dylib | grep -E "$BREW|$PREFIX|$ANGLE_PREFIX"; then
		echo "the bundle still names a library outside it" >&2
		exit 1
	fi
	mkdir -p "$OUT"
	tar -C "$WORK/bundle" -czf "$OUT/qemu-virgl-macos-arm64.tar.gz" qemu-virgl
	ls -l "$OUT/qemu-virgl-macos-arm64.tar.gz"
}

stages=("$@")
[ "${#stages[@]}" -gt 0 ] || stages=(angle epoxy virgl qemu bundle)
for s in "${stages[@]}"; do
	case "$s" in
		angle|epoxy|virgl|qemu|bundle) "stage_$s" ;;
		*) echo "unknown stage: $s" >&2; exit 2 ;;
	esac
done
