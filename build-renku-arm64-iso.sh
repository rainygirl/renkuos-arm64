#!/bin/bash
#
# Build a bootable-and-installable RenkuOS arm64 ISO, from scratch, on
# macOS.
#
# Clones https://github.com/RenkuOS/Source at the commit the patches were
# derived against, applies the patches in arm64-patch/patches/ -- the media
# stack, the arm64 clock, the R Chromium kernel fixes, curl/wget/grep/tar/gzip, and
# WebPositive -- and builds `@minimum-anyboot`: a hybrid ISO that boots
# directly (attached as a CD-ROM) and that the Installer can also install
# from onto a separate disk. See arm64-patch/README.md for what each patch
# does and why.
#
# Runs entirely inside a native-architecture Linux container -- the Haiku
# build needs a case-sensitive filesystem and a Linux host toolchain, and
# building a container for the Mac's own CPU (arm64 on Apple Silicon) means
# it runs at full speed instead of under Rosetta or QEMU translation. The
# latter was tried first and made the whole build unreliable: under both,
# gcc occasionally corrupted an emulated compile of some ordinary
# translation unit (a different one each run), which looks exactly like a
# flaky compiler bug until the same source builds clean natively.
#
# Usage:
#   ./build-renku-arm64-iso.sh [output-iso-path]
#
# Two variants come out of the same patched tree and the same compile --
# only the image-assembly step at the end differs, so a second invocation
# with SKIP_CROSS_TOOLS=1 (and RENKU_LIVE_BUILD flipped) reuses everything
# already built and only redoes that last step:
#
#   ./build-renku-arm64-iso.sh                              # -> renku-arm64.iso (USB install medium)
#   RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso   # -> live medium, R Chromium baked in
#
# The install medium stays exactly what it always was: Installer puts it on
# a disk, and 0041's renku-install-rchromium job fetches R Chromium itself
# once that install's first real boot has network. The live medium instead
# ships R Chromium already on it (0042), for running straight from the
# medium (what MacRenkuOS's `renkuos` command boots) with no install and no network wait.
#
# Environment variables:
#   HAIKU_TREE_GIT_URL   Default https://github.com/RenkuOS/Source.git
#   HAIKU_TREE_GIT_REF   Branch, tag or commit to build. Default: the
#                        RenkuOS/Source commit the patches were derived
#                        against (see arm64-patch/README.md). A branch or a
#                        moving tag builds whatever it currently points at,
#                        and the patches may not apply there.
#   BUILDTOOLS_GIT_REF   haiku/buildtools commit for the cross-toolchain.
#                        Default: the one RenkuOS/Source's CI pins.
#   SKIP_CROSS_TOOLS=1   Reuse an already-built cross-toolchain instead of
#                        rebuilding it (that step alone is roughly an hour).
#   RENKU_LIVE_BUILD=1   Build the live variant: 0042's R Chromium package is
#                        added to the image instead of being left for
#                        0041's post-install job to fetch. Default: 0 (the
#                        USB install variant).
#   JOBS                 Parallelism inside the container. Default: nproc.
#
# Requirements on the Mac:
#   - Docker Desktop, with Settings > General > "Use Virtualization
#     Framework" ON.
#   - Roughly 40 GB free for the container's own filesystem.
#
# On Linux (what CI does, .github/workflows/build.yml) the same steps run
# directly on the machine, no container: an Ubuntu 22.04/24.04 on the
# architecture to build on, with sudo for apt-get if build tools are
# missing. RENKU_WORK_DIR (default ~/renku-arm64-work) holds the trees and
# the build, and keeps the cross-toolchain between runs as the container
# does.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_ISO="${1:-$SCRIPT_DIR/renku-arm64.iso}"

CONTAINER_NAME="${RENKU_CONTAINER:-haiku-builder}"
IMAGE_NAME="ubuntu:22.04"
WORK_IN_CONTAINER="/root/renku-arm64-work"
ISO_IN_CONTAINER="/root/renku-arm64.iso"
HAIKU_TREE_GIT_URL="${HAIKU_TREE_GIT_URL:-https://github.com/RenkuOS/Source.git}"
HAIKU_TREE_GIT_REF="${HAIKU_TREE_GIT_REF:-ba4356ca6dd0fb38fdee2cae164bd33be7b67ac7}"
# The buildtools commit RenkuOS/Source's own CI pins (.github/toolchain.pin)
# for that tree.
BUILDTOOLS_GIT_REF="${BUILDTOOLS_GIT_REF:-33d46bf5c300bd34cd07c596431e4545c754ac03}"
SKIP_CROSS_TOOLS="${SKIP_CROSS_TOOLS:-0}"
RENKU_LIVE_BUILD="${RENKU_LIVE_BUILD:-0}"
JOBS="${JOBS:-}"

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
log "RENKU_LIVE_BUILD=$RENKU_LIVE_BUILD, SKIP_CROSS_TOOLS=$SKIP_CROSS_TOOLS, output=$OUTPUT_ISO"
die() { printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$SCRIPT_DIR/arm64-patch/patches" ] || die "arm64-patch/patches is missing -- that is the arm64 port"
case "$(uname -s)" in
	Darwin) NATIVE=0 ;;
	Linux)  NATIVE=1 ;;
	*)      die "this script runs on macOS (in a container) or Linux (directly)" ;;
esac

if [ "$NATIVE" = "0" ]; then
DOCKER=docker
command -v docker >/dev/null 2>&1 || DOCKER=/Applications/Docker.app/Contents/Resources/bin/docker
command -v "$DOCKER" >/dev/null 2>&1 || die "docker not found -- install Docker Desktop first"
"$DOCKER" info >/dev/null 2>&1 || die "Docker daemon not reachable -- is Docker Desktop running? (open -a Docker)"

# Nothing about the build needs an amd64 build machine, only a Linux one --
# matching the container to the Mac's own CPU is what makes it run natively.
case "$(uname -m)" in
	arm64)  PLATFORM=linux/arm64 ;;
	x86_64) PLATFORM=linux/amd64 ;;
	*)      die "unrecognized host architecture: $(uname -m)" ;;
esac

# ---------------------------------------------------------------------------
log "Setting up the $CONTAINER_NAME container"
# ---------------------------------------------------------------------------
if "$DOCKER" container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
	# Start it first -- a stopped container can't be execed into, and that
	# must not be mistaken for an arch mismatch: this container's own
	# filesystem is the only copy of whatever the build had gotten
	# through, so recreating it when a restart would have done throws
	# that progress away for nothing.
	if [ "$("$DOCKER" container inspect -f '{{.State.Status}}' "$CONTAINER_NAME")" != "running" ]; then
		log "Starting existing container $CONTAINER_NAME"
		"$DOCKER" start "$CONTAINER_NAME" >/dev/null
	fi
	EXISTING_ARCH="$("$DOCKER" exec "$CONTAINER_NAME" uname -m 2>/dev/null || echo unknown)"
	# Linux's own uname -m spells these differently from the Mac's
	# ("aarch64", "x86_64"), so PLATFORM can't be compared to it directly.
	case "$PLATFORM" in
		linux/arm64) EXPECTED_ARCH=aarch64 ;;
		linux/amd64) EXPECTED_ARCH=x86_64 ;;
	esac
	if [ "$EXISTING_ARCH" != "$EXPECTED_ARCH" ]; then
		log "$CONTAINER_NAME is $EXISTING_ARCH, not $EXPECTED_ARCH -- recreating it"
		"$DOCKER" rm -f "$CONTAINER_NAME" >/dev/null
	fi
fi
if ! "$DOCKER" container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
	log "Creating $CONTAINER_NAME ($IMAGE_NAME, $PLATFORM, native)"
	"$DOCKER" run -d --name "$CONTAINER_NAME" --platform "$PLATFORM" "$IMAGE_NAME" sleep infinity
fi

# ---------------------------------------------------------------------------
log "Copying arm64-patch/ into the container"
# ---------------------------------------------------------------------------
"$DOCKER" exec "$CONTAINER_NAME" rm -rf /root/arm64-patch
"$DOCKER" cp "$SCRIPT_DIR/arm64-patch" "$CONTAINER_NAME:/root/arm64-patch"

# ---------------------------------------------------------------------------
log "Running the build inside the container (this is the slow part)"
# ---------------------------------------------------------------------------
BUILD_SHELL=("$DOCKER" exec -i
	-e HAIKU_TREE_GIT_URL="$HAIKU_TREE_GIT_URL"
	-e HAIKU_TREE_GIT_REF="$HAIKU_TREE_GIT_REF"
	-e BUILDTOOLS_GIT_REF="$BUILDTOOLS_GIT_REF"
	-e SKIP_CROSS_TOOLS="$SKIP_CROSS_TOOLS"
	-e RENKU_LIVE_BUILD="$RENKU_LIVE_BUILD"
	-e JOBS="$JOBS"
	-e WORK_DIR="$WORK_IN_CONTAINER"
	-e OUTPUT_ISO="$ISO_IN_CONTAINER"
	-e PATCH_DIR=/root/arm64-patch
	"$CONTAINER_NAME" bash -s)
else
# ---------------------------------------------------------------------------
log "Building directly on this Linux machine (this is the slow part)"
# ---------------------------------------------------------------------------
case "$OUTPUT_ISO" in /*) ;; *) OUTPUT_ISO="$PWD/$OUTPUT_ISO" ;; esac
BUILD_SHELL=(env
	HAIKU_TREE_GIT_URL="$HAIKU_TREE_GIT_URL"
	HAIKU_TREE_GIT_REF="$HAIKU_TREE_GIT_REF"
	BUILDTOOLS_GIT_REF="$BUILDTOOLS_GIT_REF"
	SKIP_CROSS_TOOLS="$SKIP_CROSS_TOOLS"
	RENKU_LIVE_BUILD="$RENKU_LIVE_BUILD"
	JOBS="$JOBS"
	WORK_DIR="${RENKU_WORK_DIR:-$HOME/renku-arm64-work}"
	OUTPUT_ISO="$OUTPUT_ISO"
	PATCH_DIR="$SCRIPT_DIR/arm64-patch"
	bash -s)
fi
"${BUILD_SHELL[@]}" <<'INSIDE_CONTAINER'
set -euo pipefail

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

JOBS="${JOBS:-$(nproc)}"

# ---------------------------------------------------------------------------
log "Checking build dependencies"
# ---------------------------------------------------------------------------
REQUIRED=(git wget curl gcc g++ make bison flex gawk nasm autoconf automake
	libtool zip unzip python3 xorriso)
MISSING=()
for c in "${REQUIRED[@]}"; do command -v "$c" >/dev/null 2>&1 || MISSING+=("$c"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
	log "Installing missing packages via apt: ${MISSING[*]}"
	SUDO=""
	[ "$(id -u)" = 0 ] || SUDO=sudo
	$SUDO apt-get update -qq
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential bison flex gawk texinfo nasm \
		git wget curl autoconf automake libtool python3 zip unzip xorriso \
		zlib1g-dev libzstd-dev liblzma-dev libncurses-dev
fi

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

# ---------------------------------------------------------------------------
log "Fetching RenkuOS/Source"
# ---------------------------------------------------------------------------
[ -d buildtools/.git ] || git clone https://github.com/haiku/buildtools.git
[ -d haiku/.git ] || git clone "$HAIKU_TREE_GIT_URL" haiku

log "Checking out buildtools $BUILDTOOLS_GIT_REF"
git -C buildtools fetch --quiet origin "$BUILDTOOLS_GIT_REF"
git -C buildtools checkout --quiet --force --detach FETCH_HEAD

# This checkout is owned by the build. A previous run may have left the
# patches applied, so clean tracked changes before switching to FETCH_HEAD.
git -C haiku reset --quiet --hard
git -C haiku clean -qfdx -e generated.arm64

# fetch + checkout FETCH_HEAD works whether HAIKU_TREE_GIT_REF names a
# branch, a tag, or a raw commit -- unlike origin/$REF, which only exists
# for branches. A branch or a moving tag resolves to whatever it currently
# points at.
log "Checking out $HAIKU_TREE_GIT_REF"
git -C haiku fetch --quiet origin "$HAIKU_TREE_GIT_REF"
git -C haiku checkout --quiet --force --detach FETCH_HEAD
git -C haiku reset --quiet --hard FETCH_HEAD
git -C haiku clean -qfdx -e generated.arm64
git -C haiku log -1 --oneline

# Haiku's CDN hosts every package this repository file ever declared under a
# path keyed by this file's own SHA256 -- captured now, before the patches
# below change it, because that's the checksum those packages were actually
# published under. Used later to re-fetch any of them missing from
# download/ (see "Staging generic bootstrap packages" below).
PRISTINE_REPO_SHA256="$(sha256sum haiku/build/jam/repositories/HaikuPorts/arm64 | cut -d' ' -f1)"

# jam builds itself via a plain Makefile into buildtools/jam/bin.<platform>,
# named by `uname` at build time -- not worth hardcoding.
JAM="$(find buildtools/jam -maxdepth 2 -type f -name jam -perm -u+x 2>/dev/null | head -1)"
if [ -z "$JAM" ]; then
	log "Building jam"
	make -C buildtools/jam >/dev/null
	JAM="$(find buildtools/jam -maxdepth 2 -type f -name jam -perm -u+x | head -1)"
	[ -n "$JAM" ] || die "jam built but no binary found under buildtools/jam/bin.*"
fi
JAM="$WORK_DIR/$JAM"

# ---------------------------------------------------------------------------
log "Applying arm64-patch/patches"
# ---------------------------------------------------------------------------
for p in "$PATCH_DIR"/patches/*.patch; do
	name="$(basename "$p")"
	if git -C haiku apply --whitespace=nowarn --check "$p" 2>/dev/null; then
		git -C haiku apply --whitespace=nowarn "$p"
		echo "applied $name"
	else
		die "$name did not apply -- the tree has moved on, re-derive the patch (see arm64-patch/README.md)"
	fi
done

GEN="$WORK_DIR/generated.arm64"
mkdir -p "$GEN/download"
cp -f "$PATCH_DIR"/packages/*.hpkg "$GEN/download/"
log "Staged $(ls "$PATCH_DIR"/packages/*.hpkg | wc -l | tr -d ' ') packages into download/"

# ---------------------------------------------------------------------------
log "Staging generic bootstrap packages HaikuPorts doesn't mirror after HAIKU_NO_DOWNLOADS"
# ---------------------------------------------------------------------------
# download/ needs every package the (now patched) repository file declares,
# not just arm64-patch's own (those were just staged above). The rest --
# plain upstream bootstrap packages like freetype, ncurses6, gcc -- are
# expected to already be sitting in download/ from some earlier build, since
# nothing commits them to this repo (they're generic, not this port's own).
# A fresh container or a fresh machine won't have them, and HAIKU_NO_DOWNLOADS=1
# makes AddRepositoryPackage drop anything missing without even an error
# (see 0014's note on the openssl3 gap) -- so re-fetch whatever's missing
# here, loudly, before that silent failure has a chance to happen three jam
# stages later. Haiku's CDN hosts them under $PRISTINE_REPO_SHA256, the
# repository file's own checksum from before patching (see above) -- that's
# the checksum they were actually published under.
python3 - "$GEN/download" "$PRISTINE_REPO_SHA256" <<'PYEOF'
import re, subprocess, sys, urllib.request, urllib.error
from pathlib import Path

download_dir, pristine_sha = Path(sys.argv[1]), sys.argv[2]
repo_file = Path("haiku/build/jam/repositories/HaikuPorts/arm64")
# Comments stripped first, on the whole file -- some of them contain a ';'
# of their own (prose, not jam syntax), and finding the rule's terminating
# ';' before stripping those grabs the first one inside a comment instead,
# truncating the package list right before whatever got patched in last.
no_comments = "\n".join(line.split("#", 1)[0] for line in repo_file.read_text().splitlines())

start = no_comments.index("RemotePackageRepository HaikuPorts") + len("RemotePackageRepository HaikuPorts")
end = no_comments.index(";", start)
body = no_comments[start:end]

# jam's own grammar treats ':' as a field separator only as its own
# whitespace-delimited token -- not naive str.split(":"), which also cuts
# the "://" inside the baseurl field and shifts every field after it.
raw_tokens = re.findall(r"\S+", body)
fields = [[]]
for tok in raw_tokens:
	if tok == ":":
		fields.append([])
	else:
		fields[-1].append(tok)
if len(fields) < 5:
	print("WARN: unrecognized repository file shape, skipping auto-fetch", file=sys.stderr)
	sys.exit(0)

wanted = [(name, "any") for name in fields[3]] + [(name, "arm64") for name in fields[4]]

# Source packages (field 5) are listed as bare names with no version of
# their own -- jam wants at least zlib_source (zlib's build feature pulls
# its own source in), and HaikuPorts publishes each as "<name>_source" at
# the *same* version as the matching binary package, so borrow that.
if len(fields) > 5:
	versions = {}
	for entry, _ in wanted:
		n, v = entry.split("-", 1)
		versions[n] = v
	for name in fields[5]:
		version = versions.get(name)
		if version is None:
			continue
		wanted.append((f"{name}_source-{version}", "source"))

# The repository's own URL (field 2). With the "plain" URL layout (the
# optional last field, which RenkuOS's arm64 repository uses) packages sit
# directly under <url>/packages; otherwise under a directory named after the
# checksum of the unpatched repository file.
repo_url = " ".join(fields[2])
if len(fields) > 7 and "plain" in fields[7]:
	base = f"{repo_url}/packages"
else:
	base = f"{repo_url}/{pristine_sha}/packages"
def is_hpkg(path):
	try:
		with open(path, "rb") as f:
			return f.read(4) == b"hpkg"
	except OSError:
		return False

todo = []
for entry, arch in wanted:
	if "-" not in entry:
		continue
	name, version = entry.split("-", 1)
	filename = f"{name}-{version}-{arch}.hpkg"
	path = download_dir / filename
	if path.exists() and is_hpkg(path):
		continue
	path.unlink(missing_ok=True)	# left empty or partial by an interrupted run
	todo.append(filename)

def fetch(filename):
	part = download_dir / (filename + ".part")
	try:
		with urllib.request.urlopen(f"{base}/{filename}", timeout=60) as resp, \
				open(part, "wb") as out:
			while chunk := resp.read(1 << 20):
				out.write(chunk)
		if not is_hpkg(part):
			raise ValueError("not an hpkg file")
		part.rename(download_dir / filename)
		return filename, None
	except Exception as e:
		part.unlink(missing_ok=True)
		return filename, e

# The arm64 repository's server limits each connection to a few hundred
# KB/s, so fetch several at once.
from concurrent.futures import ThreadPoolExecutor
fetched, failed = [], []
with ThreadPoolExecutor(max_workers=8) as pool:
	for filename, error in pool.map(fetch, todo):
		if error is None:
			fetched.append(filename)
		else:
			failed.append(filename)
			print(f"WARN: could not fetch {filename}: {error}", file=sys.stderr)

if fetched:
	print(f"fetched {len(fetched)} missing bootstrap package(s): {', '.join(fetched)}")
if failed:
	print(f"WARN: {len(failed)} package(s) still missing from download/ -- "
		f"the build may fail later with a clearer error: {', '.join(failed)}",
		file=sys.stderr)
if not fetched and not failed:
	print("all declared packages already present in download/")
PYEOF

# ---------------------------------------------------------------------------
log "Fetching the RenkuPorts packages (WebKit and what it needs)"
# ---------------------------------------------------------------------------
# A second remote repository (build/jam/repositories/RenkuPorts/arm64), fetched
# and checked against its SHA-256 list the way RenkuOS/Source's own CI does
# (.github/scripts/renkuports-fetch.sh); files already here and matching are
# kept.
RP_DEF=haiku/build/jam/repositories/RenkuPorts/arm64
if [ -f "$RP_DEF" ]; then
	rp_url=$(grep -o 'https://[^ ]*' "$RP_DEF")
	for f in $(awk '
		/^[ \t]*:/ { field++; next }
		/^[ \t]*(#|$)/ { next }
		field == 3 { print $1 "-any.hpkg" }
		field == 4 { print $1 "-arm64.hpkg" }
	' "$RP_DEF"); do
		want=$(awk -v f="$f" '$2 == f { print $1 }' "$RP_DEF.sha256")
		[ -n "$want" ] || die "$f: no SHA-256 in $RP_DEF.sha256"
		if [ "$(sha256sum "$GEN/download/$f" 2>/dev/null | cut -d' ' -f1)" != "$want" ]; then
			curl -fsSL --retry 5 -o "$GEN/download/$f" "$rp_url/packages/$f"
			[ "$(sha256sum "$GEN/download/$f" | cut -d' ' -f1)" = "$want" ] \
				|| { rm -f "$GEN/download/$f"; die "$f: SHA-256 mismatch"; }
			echo "fetched $f"
		fi
	done
fi

# ---------------------------------------------------------------------------
log "Building the arm64 cross-toolchain"
# ---------------------------------------------------------------------------
if [ "$SKIP_CROSS_TOOLS" = "1" ] && [ -d "$GEN/cross-tools-arm64/bin" ]; then
	log "Cross-tools present, skipping (SKIP_CROSS_TOOLS=1)"
else
	# configure's output IS the current directory -- there is no -o flag.
	mkdir -p "$GEN"
	( cd "$GEN" && ../haiku/configure --build-cross-tools arm64 \
		--cross-tools-source ../buildtools \
		--distro-compatibility compatible --use-gcc-pipe -j"$JOBS" )
fi

if [ "$RENKU_LIVE_BUILD" = "1" ]; then
# ---------------------------------------------------------------------------
log "Staging R Chromium for the live image (0042)"
# ---------------------------------------------------------------------------
# AddRepositoryPackage/package_repo refuse a package whose vendor differs
# from the rest of this local HaikuPorts-info repository (the same
# constraint 0012's curl/wget and 0020's rappmarket already work around by
# rebuilding with vendor forced to "Haiku Project"). Rebuilding R Chromium
# from source just for that is a multi-hour native Chromium build, so this
# re-vendors the already-built hpkg instead: extract it with the host
# `package` tool (built as <build>package the same way jam builds any other
# host-side tool it needs), edit the vendor line in the `.PackageInfo` that
# extraction writes out, and repack with that edited copy -- same binaries,
# only the metadata differs, exactly what 0012/0020 describe doing by
# rebuilding from the recipe instead.
	( cd "$GEN" && "$JAM" -q -j"$JOBS" '<build>package' )
	PACKAGE_TOOL="$(find "$GEN/objects" -type f -name package -path '*tools/package/package' 2>/dev/null | head -1)"
	[ -n "$PACKAGE_TOOL" ] || die "host package tool not found after building <build>package"

	RCHROMIUM_HPKG="rchromium-154.0.8036.0-31-arm64.hpkg"
	curl -fL -o "$WORK_DIR/$RCHROMIUM_HPKG.orig" \
		"https://pkgman.rainygirl.com/arm64/packages/$RCHROMIUM_HPKG"

	RVDIR="$WORK_DIR/rchromium-revendor"
	rm -rf "$RVDIR"
	mkdir -p "$RVDIR"
	"$PACKAGE_TOOL" extract -C "$RVDIR" "$WORK_DIR/$RCHROMIUM_HPKG.orig"
	[ -f "$RVDIR/.PackageInfo" ] || die "package extract did not produce a .PackageInfo -- the re-vendor approach needs revisiting, see arm64-patch/README.md's 0042 note"
	sed -i -E 's/^vendor([[:space:]]+).*/vendor\1"Haiku Project"/' "$RVDIR/.PackageInfo"
	"$PACKAGE_TOOL" create -C "$RVDIR" -i "$RVDIR/.PackageInfo" -q \
		"$GEN/download/$RCHROMIUM_HPKG"
	log "Re-vendored and staged $RCHROMIUM_HPKG"
fi

# ---------------------------------------------------------------------------
log "Building the ISO (jam @minimum-anyboot) -- this is the slow part"
# ---------------------------------------------------------------------------
# The patches changed the arm64 repository list, which changes its checksum;
# without this, jam asks Haiku's CDN for an index filed under that checksum
# and 404s. HAIKU_NO_DOWNLOADS=1 makes it build the index from download/
# instead, which is exactly what the patches staged.
#
# haiku-boot-cd is built explicitly first: AnybootImage declares
# haiku-boot-cd.iso a temporary of the anyboot target and deletes it after a
# successful build, so a second run finds it missing and anyboot fails with
# "failed to open ISO file".
export HAIKU_NO_DOWNLOADS=1
( cd "$GEN" && "$JAM" -q -j"$JOBS" haiku-boot-cd )
( cd "$GEN" && "$JAM" -q -j"$JOBS" -sRENKU_LIVE_BUILD="$RENKU_LIVE_BUILD" '@minimum-anyboot' )

SRC_ISO="$GEN/haiku-minimum-anyboot.iso"
[ -f "$SRC_ISO" ] || die "expected ISO not found at $SRC_ISO"

# The EFI system partition is built in the same jam pass as haiku_loader.efi,
# and one incremental build packed it while the loader was being rewritten:
# BOOTAA64.EFI went in as 0 bytes and the ISO dropped to the UEFI shell.
# Compare its size in the El Torito image with the loader's, and rebuild
# the partition once if they differ.
esp_loader_ok() {
	python3 - "$1" "$GEN/objects/haiku/arm64/release/system/boot/efi/haiku_loader.efi" <<'PYEOF'
import os, struct, sys
iso, loader = sys.argv[1:]
with open(iso, "rb") as f:
    f.seek(17 * 2048)
    catalog = struct.unpack("<I", f.read(2048)[0x47:0x4B])[0]
    f.seek(catalog * 2048)
    entry = f.read(64)[32:64]
    sectors = struct.unpack("<H", entry[6:8])[0]
    rba = struct.unpack("<I", entry[8:12])[0]
    f.seek(rba * 2048)
    esp = f.read(sectors * 512)
i = esp.find(b"BOOTAA64EFI")
size = struct.unpack("<I", esp[i + 28:i + 32])[0] if i >= 0 else -1
print("BOOTAA64.EFI in the ISO: %d bytes, haiku_loader.efi: %d"
      % (size, os.path.getsize(loader)))
sys.exit(0 if size == os.path.getsize(loader) else 1)
PYEOF
}
if ! esp_loader_ok "$SRC_ISO"; then
	log "EFI system partition is stale -- rebuilding it"
	rm -f "$GEN/objects/haiku/arm64/release/efi/system/boot/esp.image" "$SRC_ISO"
	( cd "$GEN" && "$JAM" -q -j"$JOBS" haiku-boot-cd )
	( cd "$GEN" && "$JAM" -q -j"$JOBS" -sRENKU_LIVE_BUILD="$RENKU_LIVE_BUILD" '@minimum-anyboot' )
	esp_loader_ok "$SRC_ISO" || die "BOOTAA64.EFI in the ISO does not match haiku_loader.efi"
fi
mkdir -p "$(dirname "$OUTPUT_ISO")"
cp "$SRC_ISO" "$OUTPUT_ISO"
log "Built: $OUTPUT_ISO ($(du -h "$OUTPUT_ISO" | cut -f1))"
INSIDE_CONTAINER

if [ "$NATIVE" = "0" ]; then
# ---------------------------------------------------------------------------
log "Copying the finished ISO out to the Mac"
# ---------------------------------------------------------------------------
mkdir -p "$(dirname "$OUTPUT_ISO")"
"$DOCKER" cp "$CONTAINER_NAME:$ISO_IN_CONTAINER" "$OUTPUT_ISO"
"$DOCKER" exec "$CONTAINER_NAME" rm -f "$ISO_IN_CONTAINER"
fi

log "Built: $OUTPUT_ISO ($(du -h "$OUTPUT_ISO" | cut -f1))"
echo "Boot it with:      ./run-qemu-renku-arm64.sh --install"
echo "Or write to a USB stick:  sudo dd if=$OUTPUT_ISO of=/dev/rdiskN bs=4m"
