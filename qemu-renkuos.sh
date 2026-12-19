#!/bin/bash
# One-shot RenkuOS arm64 live session on QEMU for notched MacBooks.
#   - installs QEMU with Homebrew if it is missing (never upgrades it); on
#     Linux (arm64: a Raspberry Pi 5, an Ampere server) it says what to
#     install instead, and runs nothing with sudo
#   - fetches the launcher (run-qemu-renku-arm64.sh) and the notch dylib source
#     from github.com/rainygirl/renkuos-arm64
#   - downloads the live ISO from the latest release (again only when a newer
#     release exists: then only the blocks that changed, tools/iso-delta.pl,
#     where the release lists them), then boots it with --live
# Full screen is macOS's own (a Space of its own) and covers the whole panel,
# notch strip included, at the panel's native resolution (R Retina picks 2x).
#
# Data lives in ~/Library/Application Support/Renku, shared with MacRenkuOS
# (`renkuos` command); on Linux in ~/.local/share/renku ($XDG_DATA_HOME). Writes persist in renku-arm64-live-overlay.qcow2 there
# (delete it to reset the system), the home folder in renku-arm64-live-home.qcow2
# (kept when a new release replaces the overlay; delete it to reset the home
# folder). Extra args pass to the launcher (e.g. --window, --bridged,
# --restore to boot the copies kept after the last clean shutdown, --report).
# FOREGROUND=1 keeps QEMU attached to this terminal.
#
# Downloads show their size, how far they have come and the time left
# (tools/progress.pl): one line that updates itself in a terminal, a line
# now and then in a log. The first start -- no home disk here yet -- says
# what it is doing at each step, and in a terminal follows the first boot
# until RenkuOS's desktop is up (Ctrl-C stops following; RenkuOS goes on).
#
# Releases come in two channels: stable (the default: GitHub's latest
# release, one that has run a few days as beta) and beta (the newest
# release, prereleases included).
#   --channel stable|beta   picks one for this Mac (renku-arm64-live.channel;
#                           RENKU_CHANNEL overrides it), then goes on
#   --rollback [TAG]        back to the release this one replaced (or TAG),
#                           fetching only the blocks that differ; the system
#                           overlay and a saved session go, as with any new
#                           image (the home folder stays). The release rolled
#                           back from is skipped (and any older) until a
#                           newer one is out.
#   --fetch-only            the image (a new release, or the rollback) and
#                           the launcher made ready, without starting RenkuOS
#
#   --gpu auto|virgl|2d     OpenGL on the Mac's GPU (virgl) or in software
#                           (2d), for this Mac from now on
#                           (renku-arm64-live.gpu; RENKU_GPU overrides it).
#                           auto, the default: virgl where it can be had,
#                           else 2D. virgl takes a QEMU of this project's
#                           own, which the release publishes: fetched once
#                           into qemu-virgl/ here, checked against the
#                           release's signed SHA256SUMS
#                           (tools/qemu-virgl/fetch.sh), and again only when
#                           a release changes it. Needs macOS 15 and QEMU's
#                           window (not --headless); where it cannot be had,
#                           or does not get RenkuOS to its desktop, RenkuOS
#                           starts in 2D. With virgl, quitting shuts RenkuOS
#                           down (QEMU cannot save virgl's state); --gpu 2d
#                           brings back quitting and resuming where it was.
#
#   --mac-apps              shortcuts on the Mac to RenkuOS's applications, in
#                           ~/Applications/RenkuOS (Spotlight, Launchpad); each
#                           runs this script with --seamless --open=<signature>
#   --open=<signature>      opens that application in RenkuOS, starting it
#                           first when it is not running
#   --clean                 removes what an interrupted download or copy left,
#                           the copies --restore set aside, and reports and
#                           logs over 30 days old (--status says how much)
set -euo pipefail

OS="$(uname -s)"
# (RENKU_DATA_DIR: another folder, for a test)
if [ "$OS" = Darwin ]; then
  DATA="${RENKU_DATA_DIR:-$HOME/Library/Application Support/Renku}"
else
  DATA="${RENKU_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/renku}"
fi
REPO=rainygirl/renkuos-arm64
# (RENKU_RAW: where the launcher files come from instead, for a test)
RAW="${RENKU_RAW:-https://raw.githubusercontent.com/$REPO/main}"
ISO="$DATA/renku-arm64-live.iso"
OVERLAY="$DATA/renku-arm64-live-overlay.qcow2"
TAG_FILE="$DATA/renku-arm64-live.tag"
CHANNEL_FILE="$DATA/renku-arm64-live.channel"
SKIP_FILE="$DATA/renku-arm64-live.skip"    # a release rolled back from
PREV_FILE="$DATA/renku-arm64-live.prev"    # the release the current one replaced
GPU_FILE="$DATA/renku-arm64-live.gpu"      # virgl or 2d (--gpu)
LOG="$DATA/qemu.log"
HOME_DISK="$DATA/renku-arm64-live-home.qcow2"
# the first start here: the launcher makes the home disk (0048)
FIRST=0
[ -f "$HOME_DISK" ] || [ "${RENKU_HOME_VOLUME:-1}" = 0 ] || FIRST=1

log() { if [ -t 1 ]; then printf '\033[1m==> %s\033[0m\n' "$*"; else printf '==> %s\n' "$*"; fi; }
say() { printf '    %s\n' "$*"; }	# what a step came to
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

ROLLBACK=""
FETCH_ONLY=0
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --channel)
      case "${2:-}" in stable|beta) ;; *) die "--channel takes stable or beta" ;; esac
      mkdir -p "$DATA"
      echo "$2" > "$CHANNEL_FILE"
      echo "RenkuOS releases on this Mac: $2"
      shift 2 ;;
    --rollback)
      ROLLBACK=previous
      case "${2:-}" in [0-9]*) ROLLBACK="$2"; shift ;; esac
      shift ;;
    --fetch-only) FETCH_ONLY=1; shift ;;
    --gpu|--gpu=*)
      if [ "$1" = --gpu ]; then g="${2:-}"; shift; else g="${1#--gpu=}"; fi
      case "$g" in auto|virgl|2d) ;; *) die "--gpu takes auto, virgl or 2d" ;; esac
      mkdir -p "$DATA"
      if [ "$g" = auto ]; then rm -f "$GPU_FILE"; else echo "$g" > "$GPU_FILE"; fi
      case "$g" in
        auto)  echo "RenkuOS's OpenGL on this Mac: the Mac's GPU (virgl) where it can be, else software (auto)" ;;
        virgl) echo "RenkuOS's OpenGL on this Mac: the Mac's GPU (virgl); quitting shuts RenkuOS down" ;;
        2d)    echo "RenkuOS's OpenGL on this Mac: software (2d); quitting saves the session" ;;
      esac
      shift ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}
# what the Mac's shortcuts to RenkuOS's applications run (--mac-apps)
export RENKU_SHORTCUT_CMD="${RENKU_SHORTCUT_CMD:-$(cd "$(dirname "$0")" && pwd)/$(basename "$0")}"
OPENS=0
for a in "$@"; do
  case "$a" in --open=*|--mac-apps) OPENS=1 ;; esac
done

channel() {
  local c="${RENKU_CHANNEL:-$(cat "$CHANNEL_FILE" 2>/dev/null || true)}"
  [ "$c" = beta ] && echo beta || echo stable
}

# A release's JSON: stable is GitHub's latest, beta the newest of all
# (prereleases included); a tag, that one
release_json() {  # [tag]
  local url="https://api.github.com/repos/$REPO/releases/latest"
  if [ -n "${1:-}" ]; then
    url="https://api.github.com/repos/$REPO/releases/tags/$1"
  elif [ "$(channel)" = beta ]; then
    url="https://api.github.com/repos/$REPO/releases?per_page=10"
  fi
  curl -fsSL --max-time 10 "$url" 2>/dev/null
}

# From a release's JSON (or the first of a list): its tag, then the
# SHA-256 GitHub computed for its live ISO when it was uploaded (empty when
# none is given)
release_fields() {
  perl -MJSON::PP -0777 -ne '
    my $r = eval { JSON::PP->new->decode($_) } or exit;
    # of a list, the newest release (by its tag: the date and a number;
    # not build-deps, where the build keeps packages)
    ($r) = sort { my @a = split /\./, $a->{tag_name}; my @b = split /\./, $b->{tag_name};
                  $b[0] <=> $a[0] || $b[1] <=> $a[1] || $b[2] <=> $a[2] || ($b[3] // 0) <=> ($a[3] // 0) }
           grep { !$_->{draft} && $_->{tag_name} =~ /^\d{4}\.\d\d\.\d\d(\.\d+)?$/ } @$r
      if ref $r eq "ARRAY";
    exit unless $r && $r->{tag_name};
    my ($iso) = grep { $_->{name} eq "renku-arm64-live-current.iso" } @{ $r->{assets} || [] };
    my ($sha) = (($iso || {})->{digest} // "") =~ /^sha256:([0-9a-f]{64})$/;
    print "$r->{tag_name}\n", $sha // "", "\n";'
}

# Is release $1 newer than $2 (YYYY.MM.DD.N)? Anything is newer than none.
newer() {
  [ -n "$1" ] && [ "$1" != "${2:-}" ] \
    && [ "$(printf '%s\n%s\n' "$1" "${2:-0}" | sort -V | tail -1)" = "$1" ]
}

# --status: the release, the disks and whether it runs; downloads nothing
if [ "${1:-}" = "--status" ]; then
  [ -x "$DATA/run-qemu-renku-arm64.sh" ] || { echo "RenkuOS has not been set up here yet ($DATA)."; exit 0; }
  latest=$(release_json | release_fields | head -1) || true
  RENKU_LATEST_TAG="$latest${latest:+, $(channel)}" RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img" \
    exec "$DATA/run-qemu-renku-arm64.sh" --live --status
fi

# --mac-apps, and --open when RenkuOS runs: the launcher here does it
if [ "$OPENS" = 1 ] && [ -x "$DATA/run-qemu-renku-arm64.sh" ] && { printf '%s\n' "$@" | grep -qx -- --mac-apps \
    || pgrep -fx "(.*/)?qemu-system-aarch64 .*-drive file=$(printf '%s' "$OVERLAY" | sed 's/[][\.*^$]/\\&/g'),.*" >/dev/null; }; then
  RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img" exec "$DATA/run-qemu-renku-arm64.sh" --live "$@"
fi

# --clean: what is left over, and old reports (the launcher says what)
if [ "${1:-}" = "--clean" ]; then
  [ -x "$DATA/run-qemu-renku-arm64.sh" ] || { echo "RenkuOS has not been set up here yet ($DATA)."; exit 0; }
  RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img" exec "$DATA/run-qemu-renku-arm64.sh" --live --clean
fi

# (this folder's overlay: another one, of a test or a checkout, is not this)
if pgrep -fx "(.*/)?qemu-system-aarch64 .*-drive file=$(printf '%s' "$OVERLAY" | sed 's/[][\.*^$]/\\&/g'),.*" >/dev/null; then
  [ -z "$ROLLBACK" ] || die "RenkuOS is running: shut it down (Deskbar > Shut Down), then roll back"
  echo "RenkuOS live session is already running."
  exit 0
fi

# ---------------------------------------------------------------- QEMU
# Linux: what to install, said, not done (it needs sudo)
linux_needs() {
  local id="" like=""
  [ -r /etc/os-release ] && { id="$(. /etc/os-release && echo "${ID:-}")"; like="$(. /etc/os-release && echo "${ID_LIKE:-}")"; }
  case " $id $like " in
    *" debian "*|*" ubuntu "*|*" raspbian "*) echo "sudo apt install qemu-system-arm qemu-efi-aarch64 qemu-utils qemu-system-gui netcat-openbsd perl curl xclip" ;;
    *" fedora "*|*" rhel "*|*" centos "*) echo "sudo dnf install qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk nmap-ncat perl curl xclip" ;;
    *" arch "*|*" archarm "*|*" manjaro "*) echo "sudo pacman -S qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk openbsd-netcat perl curl xclip" ;;
    *) echo "qemu-system-aarch64, its edk2/AAVMF aarch64 firmware, qemu-img, netcat (with -U), perl and curl" ;;
  esac
}
if [ "$OS" != Darwin ]; then
  [ "$(uname -m)" = aarch64 ] || echo "Note: this is not an arm64 machine ($(uname -m)); RenkuOS arm64 runs emulated, several times slower." >&2
  missing=""
  for c in qemu-system-aarch64 qemu-img nc perl curl openssl; do
    command -v "$c" >/dev/null || missing="$missing $c"
  done
  [ -z "$missing" ] || die "missing:$missing -- install them: $(linux_needs)"
fi
[ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)"
if ! command -v qemu-system-aarch64 >/dev/null; then
  command -v brew >/dev/null || die "Homebrew is required (https://brew.sh)"
  log "Installing QEMU"
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 brew install --quiet qemu
fi
[ "$OS" != Darwin ] || command -v clang >/dev/null || die "the notch dylib needs a compiler: xcode-select --install"

# ---------------------------------------------------------------- launcher
mkdir -p "$DATA/tools/qemu-notch"
cd "$DATA"
fetch() {  # $1 = repo path; keeps the cached copy when offline
  if curl -fsSL --max-time 20 -o "$1.part" "$RAW/$1"; then
    if ! cmp -s "$1.part" "$1"; then
      mv "$1.part" "$1"
      # a changed source invalidates what is built from it
      case "$1" in
        tools/qemu-notch/*.m) rm -f tools/qemu-notch/libqemu-notch.dylib tools/qemu-notch/mic-status tools/qemu-notch/camera ;;
      esac
    else
      rm -f "$1.part"
    fi
  else
    rm -f "$1.part"
    [ -f "$1" ] || die "could not download $1"
  fi
}
log "Fetching the launcher"
fetch run-qemu-renku-arm64.sh
if [ "$OS" = Darwin ]; then
fetch tools/qemu-notch/build.sh
fetch tools/qemu-notch/qemu-notch.m
fetch tools/qemu-notch/mic-status.m
fetch tools/qemu-notch/camera.m
else
fetch tools/linux-clipboard.py
fi
fetch tools/mac-folder.pl
fetch tools/camera-test.pl
fetch tools/iso-delta.pl
fetch tools/mac-apps.pl
fetch tools/release-sums.sh
fetch tools/progress.pl
mkdir -p tools/qemu-virgl
fetch tools/qemu-virgl/fetch.sh
chmod +x run-qemu-renku-arm64.sh
[ "$OS" != Darwin ] || chmod +x tools/qemu-notch/build.sh
if [ "$OS" = Darwin ] && { [ ! -f tools/qemu-notch/libqemu-notch.dylib ] || [ ! -x tools/qemu-notch/mic-status ] || [ ! -x tools/qemu-notch/camera ]; }; then
  log "Building the notch dylib"
  tools/qemu-notch/build.sh >/dev/null || die "could not build libqemu-notch.dylib"
fi

# ---------------------------------------------------------------- live ISO
# A download with its size, progress and time left (tools/progress.pl:
# one line in a terminal, a few in a log); curl's own bar without it.
# $1 = what it is, $2 = file, $3 = URL, then curl's options (-C -)
download() {
  local label="$1" out="$2" url="$3"
  shift 3
  if [ -f tools/progress.pl ]; then
    perl tools/progress.pl "$label" "$out" "$url" --retry 3 "$@"
  else
    curl -fL --retry 3 --progress-bar "$@" -o "$out" "$url"
  fi
}

# Puts release $1's live ISO in place of the one here: only the blocks that
# changed, from the image already here, where the release lists them
# (.blocks), else the whole .gz (or the .iso of releases from before it);
# checked against $2, the SHA-256 GitHub gives for it. The overlay, its
# copies and a saved session belong to the old image and go; the home disk
# (renku-arm64-live-home.qcow2) stays. 1 when it could not be had.
get_release() {
  local tag="$1" want_sha="$2" got=0 have_sha signed rc=0 how=""
  # the SHA-256 from the release's signed list; GitHub's own only for a
  # release from before they were signed (tools/release-sums.sh)
  signed=$(bash tools/release-sums.sh "$tag" renku-arm64-live-current.iso) || rc=$?
  case "$rc" in
    0) want_sha="$signed" how="the SHA-256 in its list signed with this project's key" ;;
    2) how="the SHA-256 GitHub gives (a release from before they were signed)" ;;
    *) echo "RenkuOS $tag is not signed by this project; not using it." >&2; return 1 ;;
  esac
  local base="https://github.com/$REPO/releases/download/$tag/renku-arm64-live-current.iso"
  # A partial download of a different release cannot be resumed.
  [ "$(cat "$ISO.part.tag" 2>/dev/null)" = "$tag" ] || rm -f "$ISO.part" "$ISO.gz.part"
  echo "$tag" > "$ISO.part.tag"
  if [ -s "$ISO" ]; then
    log "Downloading RenkuOS $tag"
  else
    log "Downloading RenkuOS $tag (the live image, a few hundred MB; once)"
  fi
  # half a GB that is downloaded again anyway: not for Time Machine
  # (run-qemu-renku-arm64.sh does the same for the ISO itself)
  touch "$ISO.gz.part" "$ISO.part"
  tmutil addexclusion "$ISO.gz.part" "$ISO.part" >/dev/null 2>&1 || true
  if [ -s "$ISO" ] && [ -f tools/iso-delta.pl ] \
     && curl -fsSL --max-time 60 -o "$ISO.blocks" "$base.blocks" 2>/dev/null; then
    # only the blocks that changed; its own line said as a summary
    if perl tools/iso-delta.pl update "$ISO" "$ISO.blocks" "$base" "$ISO.part" \
        | sed -n 's/^delta: *\([0-9]*\) of \([0-9]*\) blocks here; \(.*\) to download.*/    only what changed: \3 (the rest is here already)/p'; then
      got=1
    else
      say "That did not work; downloading the whole image."
    fi
  fi
  rm -f "$ISO.blocks"
  # gzip'd, a fifth smaller; releases from before it only have the .iso
  if [ "$got" = 1 ]; then
    :
  elif download "Live image" "$ISO.gz.part" "$base.gz" -C -; then
    say "Unpacking it"
    if gzip -dc "$ISO.gz.part" > "$ISO.part"; then
      rm -f "$ISO.gz.part"
      got=1
    else
      # a broken download: the plain image instead
      rm -f "$ISO.gz.part" "$ISO.part"
      download "Live image" "$ISO.part" "$base" && got=1
    fi
  elif [ ! -s "$ISO.gz.part" ]; then
    rm -f "$ISO.gz.part"
    download "Live image" "$ISO.part" "$base" -C - && got=1
  fi
  if [ "$got" = 1 ] && [ -n "$want_sha" ]; then
    log "Checking the image"
    if command -v shasum >/dev/null; then
      have_sha=$(shasum -a 256 "$ISO.part" | cut -d' ' -f1)
    else
      have_sha=$(sha256sum "$ISO.part" | cut -d' ' -f1)
    fi
    if [ "$have_sha" != "$want_sha" ]; then
      rm -f "$ISO.part" "$ISO.gz.part" "$ISO.part.tag"
      echo "The downloaded image is not the one released (SHA-256 $have_sha, expected $want_sha)." >&2
      got=0
    else
      say "It is the one released: it matches $how."
    fi
  fi
  [ "$got" = 1 ] || return 1
  mv "$ISO.part" "$ISO"
  rm -f "$ISO.part.tag" "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.before-restore" \
    "$OVERLAY.vmstate" "$OVERLAY.vmstate.info" "$ISO.next" "$ISO.next.tag"
  echo "$tag" > "$TAG_FILE"
}

current=$(cat "$TAG_FILE" 2>/dev/null || true)
if [ -n "$ROLLBACK" ]; then
  target="$ROLLBACK"
  if [ "$target" = previous ]; then
    target=$(cat "$PREV_FILE" 2>/dev/null || true)
    if [ -z "$target" ]; then
      # the release before this one, of all of them
      target=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$REPO/releases?per_page=50" 2>/dev/null \
        | perl -MJSON::PP -0777 -ne 'my $list = eval { JSON::PP->new->decode($_) } || [];
          print "$_\n" for grep { /^\d{4}\.\d\d\.\d\d(\.\d+)?$/ }
            map { $_->{tag_name} } grep { !$_->{draft} } @$list' \
        | sort -rV | awk -v c="$current" 'found { print; exit } $0 == c { found = 1 }') || true
    fi
    [ -n "$target" ] || die "no earlier release known to roll back to: give one (--rollback 2026.12.15.4)"
  fi
  [ "$target" != "$current" ] || die "RenkuOS $target is the release here already"
  { read -r tag; read -r want_sha; } < <(release_json "$target" | release_fields) || true
  [ "${tag:-}" = "$target" ] || die "no release $target (or GitHub could not be reached)"
  [ -f "$OVERLAY.vmstate" ] && log "The saved session belongs to RenkuOS $current: it goes with the rollback"
  get_release "$target" "$want_sha" || die "could not download RenkuOS $target (rerun to try again)"
  # this one (and any rolled back from before it) is not offered again
  # until a newer one is out
  skip=$(cat "$SKIP_FILE" 2>/dev/null || true)
  newer "$current" "$skip" && echo "$current" > "$SKIP_FILE"
  rm -f "$PREV_FILE"
  log "RenkuOS is back to $target (from ${current:-an unknown release}); your home folder stays"
else
  { read -r latest; read -r want_sha; } < <(release_json | release_fields) || true
  latest="${latest:-}" want_sha="${want_sha:-}"
  skip=$(cat "$SKIP_FILE" 2>/dev/null || true)
  if [ -s "$ISO" ] && [ -n "$latest" ] && [ -n "$skip" ] && ! newer "$latest" "$skip"; then
    log "RenkuOS $latest was rolled back here: staying on ${current:-this image} until a newer release"
    latest="$current"
  fi
  # A session saved when RenkuOS was last quit belongs to the image it ran
  # on: a new release waits until RenkuOS is shut down from inside, when the
  # launcher puts the one it downloaded meanwhile in place.
  if [ -s "$ISO" ] && [ -f "$OVERLAY.vmstate" ] && newer "$latest" "$current"; then
    log "RenkuOS $latest is out; it is put in place once RenkuOS is shut down (Deskbar > Shut Down)"
    latest="$current"
  fi
  # The launcher downloads a new release while RenkuOS runs (renku-arm64-live.iso.next)
  if newer "$latest" "$current" && [ -s "$ISO.next" ] \
     && [ "$(cat "$ISO.next.tag" 2>/dev/null)" = "$latest" ]; then
    log "Using the RenkuOS $latest image downloaded earlier"
    mv "$ISO.next" "$ISO"
    rm -f "$ISO.next.tag" "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.before-restore"
    [ -n "$current" ] && echo "$current" > "$PREV_FILE"
    echo "$latest" > "$TAG_FILE"
    current="$latest"
  fi
  if [ ! -s "$ISO" ] || newer "$latest" "$current"; then
    if [ -z "$latest" ]; then
      [ -s "$ISO" ] || die "GitHub could not be reached for the RenkuOS live image (rerun to try again)"
    elif get_release "$latest" "$want_sha"; then
      [ -n "$current" ] && [ "$current" != "$latest" ] && echo "$current" > "$PREV_FILE"
      rm -f "$SKIP_FILE"
    else
      [ -s "$ISO" ] || die "could not download the RenkuOS live image (rerun to try again)"
      echo "Download failed; booting the cached image."
    fi
  fi
fi

# ---------------------------------------------------------------- GPU
# virgl (auto, the default, on a Mac): the release's QEMU with virgl,
# fetched (and checked) here, in the foreground; the launcher is told which
# (virgl), finds it here itself (auto: it may still choose 2D -- a session
# saved in 2D), or is told to go on in 2D
GPU="${RENKU_GPU:-$(cat "$GPU_FILE" 2>/dev/null || true)}"
case "$GPU" in virgl|2d) ;; *) GPU=auto ;; esac
export RENKU_GPU="$GPU"
if { [ "$GPU" = virgl ] || { [ "$GPU" = auto ] && [ "$OS" = Darwin ]; }; } \
   && [ -z "${RENKU_QEMU_DIR:-}" ] && ! printf '%s\n' "$@" | grep -qx -- --headless; then
  log "The QEMU with virgl (OpenGL on the Mac's GPU)"
  if q=$(bash tools/qemu-virgl/fetch.sh "$(cat "$TAG_FILE" 2>/dev/null || echo none)" "$DATA"); then
    [ "$GPU" = virgl ] && export RENKU_QEMU_DIR="$q"
  else
    echo "No QEMU with virgl for this Mac; RenkuOS starts in 2D, its OpenGL in software, this time (--gpu 2d stops trying)."
    export RENKU_GPU=2d
  fi
fi

# ---------------------------------------------------------------- boot
if [ "$FETCH_ONLY" = 1 ]; then
  echo "RenkuOS $(cat "$TAG_FILE" 2>/dev/null || echo "(unknown release)") is ready; not started (--fetch-only)."
  exit 0
fi
export RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img"   # overlay goes next to RENKU_DISK
if [ "$OS" = Darwin ]; then
  log "Booting RenkuOS live, full screen over the notch. Cmd+F leaves full screen."
else
  log "Booting RenkuOS live, full screen (Ctrl-Alt-F leaves it; --window for a window)."
fi
if [ "${FOREGROUND:-0}" = 1 ]; then
  exec ./run-qemu-renku-arm64.sh --live "$@"
fi
# (a new overlay: renku_grow_boot gives it the whole disk and asks for a
# restart, arm64-patch 0046)
NEW_OVERLAY=0
[ -f "$OVERLAY" ] || NEW_OVERLAY=1
nohup ./run-qemu-renku-arm64.sh --live "$@" > "$LOG" 2>&1 &
pid=$!
echo "Started (log: $LOG)."
[ "$FIRST" = 1 ] || exit 0

# ---------------------------------------------------------------- first start
# What the first start does, step by step, from the launcher's log: the
# home disk ("home:     created"), the first boot, the desktop ("desktop:",
# once renku_mac answers the launcher, arm64-patch 0118). In a terminal
# only; a log gets one line.
if [ "$OS" = Darwin ]; then where="this Mac"; else where="this computer"; fi
if [ ! -t 1 ]; then
  say "First start: the launcher makes a home disk, then RenkuOS boots; $where shows a notification when its desktop is up."
  exit 0
fi
log "First start: your home disk, then the first boot (a minute or two)"
say "Ctrl-C stops following this; RenkuOS goes on starting."
trap 'printf "\r\033[K"; say "RenkuOS goes on starting (log: $LOG)."; exit 0' INT
t0=$SECONDS home=0
while :; do
  elapsed=$((SECONDS - t0))
  if ! kill -0 "$pid" 2>/dev/null; then
    printf '\r\033[K'
    echo "RenkuOS stopped before its desktop came up. The log's last lines ($LOG):" >&2
    tail -n 15 "$LOG" >&2
    exit 1
  fi
  if [ "$home" = 0 ] && grep -q '^home:     created' "$LOG" 2>/dev/null; then
    printf '\r\033[K'
    say "Home disk made: your files, settings and apps live there, and stay when RenkuOS is updated."
    home=1
  fi
  if grep -q '^desktop:' "$LOG" 2>/dev/null; then
    printf '\r\033[K'
    log "RenkuOS is ready (${elapsed} s)"
    if [ "$NEW_OVERLAY" = 1 ]; then
      say "It asks to restart once, to give its disk the whole virtual drive: let it."
      say "The Welcome window on the desktop after that shows what RenkuOS and $where share."
    else
      say "The Welcome window on its desktop shows what RenkuOS and $where share."
    fi
    exit 0
  fi
  if [ "$elapsed" -ge 600 ]; then
    printf '\r\033[K'
    say "RenkuOS has not said its desktop is up after 10 minutes; it may still be starting (log: $LOG)."
    exit 0
  fi
  if [ "$home" = 0 ]; then step="making your home disk"; else step="first boot"; fi
  printf '\r    %s  %d:%02d\033[K' "$step" $((elapsed / 60)) $((elapsed % 60))
  sleep 1
done
