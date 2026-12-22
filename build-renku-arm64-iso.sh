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
#   RENKU_ALLOW_PACKAGE_MISMATCH=1
#                        Finish even if a package on the image that RENKU
#                        Apps (pkgman.rainygirl.com/arm64) publishes is not
#                        the file its signed SHA256SUMS lists. Default: the
#                        build fails (see "Checking the image's packages").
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
HAIKU_TREE_GIT_REF="${HAIKU_TREE_GIT_REF:-4e920a21cfb255dd71b69c149d82dd7fad4fe7db}"
# The buildtools commit RenkuOS/Source's own CI pins (.github/toolchain.pin)
# for that tree.
BUILDTOOLS_GIT_REF="${BUILDTOOLS_GIT_REF:-33d46bf5c300bd34cd07c596431e4545c754ac03}"
SKIP_CROSS_TOOLS="${SKIP_CROSS_TOOLS:-0}"
RENKU_LIVE_BUILD="${RENKU_LIVE_BUILD:-0}"
RENKU_ALLOW_PACKAGE_MISMATCH="${RENKU_ALLOW_PACKAGE_MISMATCH:-0}"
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
"$DOCKER" cp "$SCRIPT_DIR/tools/pkgman-packages.sh" "$CONTAINER_NAME:/root/pkgman-packages.sh"

# ---------------------------------------------------------------------------
log "Running the build inside the container (this is the slow part)"
# ---------------------------------------------------------------------------
BUILD_SHELL=("$DOCKER" exec -i
	-e HAIKU_TREE_GIT_URL="$HAIKU_TREE_GIT_URL"
	-e HAIKU_TREE_GIT_REF="$HAIKU_TREE_GIT_REF"
	-e BUILDTOOLS_GIT_REF="$BUILDTOOLS_GIT_REF"
	-e SKIP_CROSS_TOOLS="$SKIP_CROSS_TOOLS"
	-e RENKU_LIVE_BUILD="$RENKU_LIVE_BUILD"
	-e RENKU_ALLOW_PACKAGE_MISMATCH="$RENKU_ALLOW_PACKAGE_MISMATCH"
	-e JOBS="$JOBS"
	-e WORK_DIR="$WORK_IN_CONTAINER"
	-e OUTPUT_ISO="$ISO_IN_CONTAINER"
	-e PATCH_DIR=/root/arm64-patch
	-e PKGMAN_TOOL=/root/pkgman-packages.sh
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
	RENKU_ALLOW_PACKAGE_MISMATCH="$RENKU_ALLOW_PACKAGE_MISMATCH"
	JOBS="$JOBS"
	WORK_DIR="${RENKU_WORK_DIR:-$HOME/renku-arm64-work}"
	OUTPUT_ISO="$OUTPUT_ISO"
	PATCH_DIR="$SCRIPT_DIR/arm64-patch"
	PKGMAN_TOOL="$SCRIPT_DIR/tools/pkgman-packages.sh"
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

# Every package below comes from someone else's server, which keeps only
# what it publishes now. Each is listed in $EXTERNAL_LIST (name, SHA-256,
# URL, local path), and one the server no longer has is taken from the
# copies tools/build-deps.py keeps in this repository's build-deps release.
DEPS_MIRROR="${RENKU_DEPS_MIRROR:-https://github.com/rainygirl/renkuos-arm64/releases/download/build-deps}"
EXTERNAL_LIST="$WORK_DIR/external-packages.tsv"
: > "$EXTERNAL_LIST"
external_package() {  # <file> <url>: list a package the build downloaded
	printf '%s\t%s\t%s\t%s\n' "$(basename "$1")" "$(sha256sum "$1" | cut -d' ' -f1)" "$2" "$1" >> "$EXTERNAL_LIST"
}
fetch_external() {  # <url> <file>: from its server, else from the copies
	curl -fsSL --retry 5 -o "$2" "$1" && return 0
	echo "WARN: $(basename "$2") is gone from $1 -- taking the copy in $DEPS_MIRROR" >&2
	local name
	name="$(basename "$2")"
	curl -fsSL --retry 5 -o "$2" "$DEPS_MIRROR/${name//\~/.}"	# GitHub's "~" -> "."
}

# ---------------------------------------------------------------------------
log "Taking this port's own packages from RENKU Apps where it publishes them"
# ---------------------------------------------------------------------------
# arm64-patch/packages (and R Chromium, for the live image) are published in
# RENKU Apps. One whose pinned version the signed SHA256SUMS lists goes on the
# image as that very file, downloaded and checked by tools/pkgman-packages.sh,
# through RENKU_PKGMAN_DIR (0071) -- not the committed copy, which is
# re-vendored for the local repository and so is not the file pkgman and
# verify-repo.sh know under that name (release 2026.12.15.1 shipped such a
# renku_imagetranslators). It is kept out of download/, so the local
# repository has no copy of its own. A pinned version RENKU Apps no longer
# publishes goes the same way from arm64-patch/packages, where it is kept as
# published.
PKGMAN_URL="${RENKU_PKGMAN_URL:-https://pkgman.rainygirl.com/arm64}"
PKGMAN_CACHE="$WORK_DIR/pkgman-cache"
PKGMAN_DIR="$GEN/renku-pkgman"
rm -rf "$PKGMAN_DIR"
mkdir -p "$PKGMAN_DIR"
bash "$PKGMAN_TOOL" sums "$PKGMAN_CACHE" || die "no signed SHA256SUMS from $PKGMAN_URL"
# the version 0042 puts in the repository list, so the two cannot differ
RCHROMIUM_HPKG="$(grep -oE 'rchromium-[0-9][^[:space:]]*' haiku/build/jam/repositories/HaikuPorts/arm64 | head -1)-arm64.hpkg"
[ "$RCHROMIUM_HPKG" != "-arm64.hpkg" ] || die "no rchromium version in the arm64 repository list (0042)"
OWN_PACKAGES=()
for f in "$PATCH_DIR"/packages/*.hpkg; do OWN_PACKAGES+=("$(basename "$f")"); done
[ "$RENKU_LIVE_BUILD" = "1" ] && OWN_PACKAGES+=("$RCHROMIUM_HPKG")
PKGMAN_PLAN="$(bash "$PKGMAN_TOOL" fetch "$PKGMAN_CACHE/SHA256SUMS" "$PKGMAN_CACHE" "${OWN_PACKAGES[@]}")" \
	|| die "could not get the packages RENKU Apps publishes (see above)"
PKGMAN_PUBLISHED=""
PKGMAN_COMMITTED=""
while IFS=$'\t' read -r how f; do
	case "$how" in
	pkgman)
		cp -f "$PKGMAN_CACHE/$f" "$PKGMAN_DIR/"
		rm -f "$GEN/download/$f"	# a re-vendored copy from an earlier build
		PKGMAN_PUBLISHED="$PKGMAN_PUBLISHED $f" ;;
	local)
		# A version RENKU Apps published and has since replaced (rappmarket
		# 1.2.1 was gone within hours of 1.2.2): the committed copy is that
		# file, vendor RENKU, which the local repository refuses ("unexpected
		# vendor"), so it goes on the image the same way
		if [ -f "$PATCH_DIR/packages/$f" ]; then
			cp -f "$PATCH_DIR/packages/$f" "$PKGMAN_DIR/"
			rm -f "$GEN/download/$f"
			PKGMAN_COMMITTED="$PKGMAN_COMMITTED $f"
		fi ;;
	esac
done <<<"$PKGMAN_PLAN"
echo "committed copies, no longer published at this version:${PKGMAN_COMMITTED:- none}"
echo "as published in RENKU Apps:${PKGMAN_PUBLISHED:- none}"
echo "(jam says \"not available!\" for these: the local repository has no copy, on purpose)"

# ---------------------------------------------------------------------------
log "Staging generic bootstrap packages HaikuPorts doesn't mirror after HAIKU_NO_DOWNLOADS"
# ---------------------------------------------------------------------------
# download/ needs every package the (now patched) repository file declares,
# not just arm64-patch's own (those were just staged above, or are in
# RENKU_PKGMAN_DIR instead, and must not come back here). The rest -- plain
# upstream bootstrap packages like freetype, ncurses6, gcc -- are
# expected to already be sitting in download/ from some earlier build, since
# nothing commits them to this repo (they're generic, not this port's own).
# A fresh container or a fresh machine won't have them, and HAIKU_NO_DOWNLOADS=1
# makes AddRepositoryPackage drop anything missing without even an error
# (see 0014's note on the openssl3 gap) -- so re-fetch whatever's missing
# here, loudly, before that silent failure has a chance to happen three jam
# stages later. Haiku's CDN hosts them under $PRISTINE_REPO_SHA256, the
# repository file's own checksum from before patching (see above) -- that's
# the checksum they were actually published under.
python3 - "$GEN/download" "$PRISTINE_REPO_SHA256" "$PATCH_DIR/packages" "$DEPS_MIRROR" "$EXTERNAL_LIST" "$PKGMAN_PUBLISHED $PKGMAN_COMMITTED" <<'PYEOF'
import hashlib, re, subprocess, sys, urllib.request, urllib.error
from pathlib import Path

download_dir, pristine_sha = Path(sys.argv[1]), sys.argv[2]
own_packages = {p.name for p in Path(sys.argv[3]).glob("*.hpkg")}
# Staged by a step of their own, not from this repository's server: R
# Chromium (0042) is fetched and re-vendored for the live image only, and an
# install build must not find the original (vendor RENKU) in download/.
staged_elsewhere = {"rchromium"}
mirror, external_list = sys.argv[4], Path(sys.argv[5])
# on the image as published in RENKU Apps (RENKU_PKGMAN_DIR), not from here
as_published = set(sys.argv[6].split())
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
	if name in staged_elsewhere:
		continue
	filename = f"{name}-{version}-{arch}.hpkg"
	if filename in as_published:
		continue
	path = download_dir / filename
	if path.exists() and is_hpkg(path):
		continue
	path.unlink(missing_ok=True)	# left empty or partial by an interrupted run
	todo.append(filename)

def fetch_from(url, filename):
	part = download_dir / (filename + ".part")
	try:
		with urllib.request.urlopen(url, timeout=60) as resp, \
				open(part, "wb") as out:
			while chunk := resp.read(1 << 20):
				out.write(chunk)
		if not is_hpkg(part):
			raise ValueError("not an hpkg file")
		part.rename(download_dir / filename)
		return None
	except Exception as e:
		part.unlink(missing_ok=True)
		return e

def fetch(filename):
	error = fetch_from(f"{base}/{filename}", filename)
	# GitHub stores "~" in an asset name as "."
	if error is not None and fetch_from(f"{mirror}/{filename.replace('~', '.')}", filename) is None:
		print(f"WARN: {filename} is gone from {base} -- took the copy in {mirror}",
			file=sys.stderr)
		error = None
	return filename, error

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

with open(external_list, "a") as out:
	for entry, arch in wanted:
		if "-" not in entry:
			continue
		name, version = entry.split("-", 1)
		filename = f"{name}-{version}-{arch}.hpkg"
		path = download_dir / filename
		if (name in staged_elsewhere or filename in own_packages
				or filename in as_published or not path.exists()):
			continue
		digest = hashlib.sha256(path.read_bytes()).hexdigest()
		out.write(f"{filename}\t{digest}\t{base}/{filename}\t{path}\n")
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
			fetch_external "$rp_url/packages/$f" "$GEN/download/$f" || die "$f: could not download"
			[ "$(sha256sum "$GEN/download/$f" | cut -d' ' -f1)" = "$want" ] \
				|| { rm -f "$GEN/download/$f"; die "$f: SHA-256 mismatch"; }
			echo "fetched $f"
		fi
		external_package "$GEN/download/$f" "$rp_url/packages/$f"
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

# ---------------------------------------------------------------------------
log "Making the cross-compiler link programs against libgcc_s, as RenkuOS's own gcc does"
# ---------------------------------------------------------------------------
# The cross-compiler is configured --disable-shared (there is no libroot to
# link a libgcc_s against when it is built), so its libgcc.a carries the
# unwinder (unwind-dw2*.o, which the gcc on RenkuOS keeps in libgcc_eh.a and
# libgcc_s.so.1) and its driver links plain -lgcc, never -lgcc_s. A C++
# program it links (R SMB, anything built against tools/fetch-devel-sdk.sh)
# took libstdc++.so's _Unwind_* from libgcc.a: a hidden copy of the unwinder
# of its own, with which crtbeginS registered the program's .eh_frame. The
# throw, in libstdc++, unwinds with libgcc_s.so.1's unwinder, which never
# heard of the program's frames: _Unwind_RaiseException found no FDE for
# main(), and every throw ended in std::terminate -- even
# try { throw 1; } catch (...) {}. Haiku's own build is not affected: it
# links -nostdlib, with libgcc_s.so.1 and gcc_syslibs_devel's libgcc.a.
# So, like RenkuOS's own gcc: the unwinder moves from libgcc.a to libgcc_eh.a,
# and a link takes -lgcc_s before -lgcc (a specs file next to libgcc.a
# overrides the driver's built-in libgcc spec). Done on every build, as
# SKIP_CROSS_TOOLS (and Build ISO's cache) reuses a toolchain built before.
# tests/cxx-exceptions.sh checks a program it links.
CROSS_BIN="$GEN/cross-tools-arm64/bin/aarch64-unknown-haiku"
GCC_LIB_DIR="$(dirname "$("$CROSS_BIN-gcc" -print-libgcc-file-name)")"
EH_OBJECTS=(emutls.o unwind-dw2.o unwind-dw2-fde.o unwind-sjlj.o unwind-c.o)
if grep -qx unwind-dw2.o <<<"$("$CROSS_BIN-ar" t "$GCC_LIB_DIR/libgcc.a")"; then
	EH_TMP="$(mktemp -d)"
	( cd "$EH_TMP" && "$CROSS_BIN-ar" x "$GCC_LIB_DIR/libgcc.a" "${EH_OBJECTS[@]}" \
		&& rm -f "$GCC_LIB_DIR/libgcc_eh.a" \
		&& "$CROSS_BIN-ar" rcs "$GCC_LIB_DIR/libgcc_eh.a" "${EH_OBJECTS[@]}" ) \
		|| die "could not move the unwinder out of $GCC_LIB_DIR/libgcc.a"
	"$CROSS_BIN-ar" ds "$GCC_LIB_DIR/libgcc.a" "${EH_OBJECTS[@]}"
	rm -rf "$EH_TMP"
	echo "moved ${EH_OBJECTS[*]} from libgcc.a to libgcc_eh.a"
fi
printf '%s\n' '*libgcc:' \
	'%{static|static-libgcc|static-pie:-lgcc -lgcc_eh;:-lgcc_s -lgcc}' '' \
	> "$GCC_LIB_DIR/specs"
grep -q -- ' -lgcc_s -lgcc ' <<<"$("$CROSS_BIN-g++" -### -x c++ /dev/null -o /dev/null 2>&1)" \
	|| die "the cross-compiler does not link -lgcc_s with $GCC_LIB_DIR/specs"

if [ "$RENKU_LIVE_BUILD" = "1" ] && [[ " $PKGMAN_PUBLISHED " == *" $RCHROMIUM_HPKG "* ]]; then
	# published at the pinned version: on the image as is, through
	# RENKU_PKGMAN_DIR (see above); no re-vendoring
	rm -f "$GEN/download/$RCHROMIUM_HPKG"
	external_package "$PKGMAN_DIR/$RCHROMIUM_HPKG" "$PKGMAN_URL/packages/$RCHROMIUM_HPKG"
elif [ "$RENKU_LIVE_BUILD" = "1" ]; then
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

	RCHROMIUM_URL="https://pkgman.rainygirl.com/arm64/packages/$RCHROMIUM_HPKG"
	mkdir -p "$WORK_DIR/external"
	fetch_external "$RCHROMIUM_URL" "$WORK_DIR/external/$RCHROMIUM_HPKG" \
		|| die "$RCHROMIUM_HPKG: could not download"
	external_package "$WORK_DIR/external/$RCHROMIUM_HPKG" "$RCHROMIUM_URL"
	cp -f "$WORK_DIR/external/$RCHROMIUM_HPKG" "$WORK_DIR/$RCHROMIUM_HPKG.orig"

	# The host `package` keeps file attributes in the build tree's attribute
	# emulation, $GEN/attributes/<inode>/, which never forgets a deleted
	# file's: an extracted file that gets a reused inode would come out with
	# a stranger's attributes. So extract and create run with a private copy
	# of its libraries whose emulation uses an empty directory of this step
	# (the path built into libroot_build.so swapped for one of the same
	# length), and the re-vendored package must have exactly the original's
	# file attributes.
	RVLIB="$(mktemp -d /tmp/rchromium-revendor.XXXXXX)"
	mkdir "$RVLIB/lib" && cp "$(dirname "$PACKAGE_TOOL")"/../../../../lib/*.so "$RVLIB/lib/"
	rv_old=$(grep -ao '/[[:alnum:]/._-]*/attributes' "$RVLIB/lib/libroot_build.so" | head -1)
	rv_new="$RVLIB/a"; while [ ${#rv_new} -lt ${#rv_old} ]; do rv_new="${rv_new}a"; done
	[ -n "$rv_old" ] && [ ${#rv_new} -eq ${#rv_old} ] || die "cannot redirect the attribute database $rv_old"
	OLD_DB=$rv_old NEW_DB=$rv_new perl -0777 -pi -e 's/\Q$ENV{OLD_DB}\E\0/$ENV{NEW_DB}\0/' "$RVLIB/lib/libroot_build.so"
	grep -q "$rv_new" "$RVLIB/lib/libroot_build.so" && mkdir "$rv_new"
	rv_pkg() { LD_LIBRARY_PATH="$RVLIB/lib" "$PACKAGE_TOOL" "$@"; }
	rv_attrs() {
		rv_pkg list -a "$1" |
			awk '/^ *</ { print e " " $0; next } { e = $0; sub(/ +[0-9].*/, "", e) }' | LC_ALL=C sort
	}

	RVDIR="$WORK_DIR/rchromium-revendor"
	rm -rf "$RVDIR"
	mkdir -p "$RVDIR"
	rv_pkg extract -C "$RVDIR" "$WORK_DIR/$RCHROMIUM_HPKG.orig"
	[ -f "$RVDIR/.PackageInfo" ] || die "package extract did not produce a .PackageInfo -- the re-vendor approach needs revisiting, see arm64-patch/README.md's 0042 note"
	sed -i -E 's/^vendor([[:space:]]+).*/vendor\1"Haiku Project"/' "$RVDIR/.PackageInfo"
	rv_pkg create -C "$RVDIR" -i "$RVDIR/.PackageInfo" -q \
		"$GEN/download/$RCHROMIUM_HPKG"
	# (`package list` takes only a name ending in .hpkg for a package)
	ln -s "$WORK_DIR/$RCHROMIUM_HPKG.orig" "$RVLIB/orig.hpkg"
	[ "$(rv_attrs "$RVLIB/orig.hpkg")" = "$(rv_attrs "$GEN/download/$RCHROMIUM_HPKG")" ] ||
		die "re-vendored $RCHROMIUM_HPKG has other file attributes than the original"
	rm -rf "$RVLIB"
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
( cd "$GEN" && "$JAM" -q -j"$JOBS" -sRENKU_LIVE_BUILD="$RENKU_LIVE_BUILD" -sRENKU_PKGMAN_DIR="$PKGMAN_DIR" '@minimum-anyboot' )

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
	( cd "$GEN" && "$JAM" -q -j"$JOBS" -sRENKU_LIVE_BUILD="$RENKU_LIVE_BUILD" -sRENKU_PKGMAN_DIR="$PKGMAN_DIR" '@minimum-anyboot' )
	esp_loader_ok "$SRC_ISO" || die "BOOTAA64.EFI in the ISO does not match haiku_loader.efi"
fi

# ---------------------------------------------------------------------------
log "Checking the image's packages against RENKU Apps' signed SHA256SUMS"
# ---------------------------------------------------------------------------
# Every package on the image whose file name the signed list has must be that
# very file -- whichever way it got there. Fails the build otherwise, unless
# RENKU_ALLOW_PACKAGE_MISMATCH=1.
BFS_SHELL="$(find "$GEN/objects" -path '*/tools/bfs_shell/bfs_shell' -type f 2>/dev/null | head -1)"
[ -n "$BFS_SHELL" ] || ( cd "$GEN" && "$JAM" -q '<build>bfs_shell' )
BFS_SHELL="$(find "$GEN/objects" -path '*/tools/bfs_shell/bfs_shell' -type f 2>/dev/null | head -1)"
bash "$PKGMAN_TOOL" check-iso "$SRC_ISO" "$BFS_SHELL" \
	|| die "$SRC_ISO is not copied out: its packages do not match RENKU Apps (see above)"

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
