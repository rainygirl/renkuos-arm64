#!/bin/bash
# One-shot RenkuOS arm64 live session on QEMU for notched MacBooks.
#   - installs QEMU with Homebrew if it is missing (never upgrades it)
#   - fetches the launcher (run-qemu-renku-arm64.sh) and the notch dylib source
#     from github.com/rainygirl/renkuos-arm64
#   - downloads the live ISO from the latest release (again only when a newer
#     release exists: then only the blocks that changed, tools/iso-delta.pl,
#     where the release lists them), then boots it with --live
# Full screen is macOS's own (a Space of its own) and covers the whole panel,
# notch strip included, at the panel's native resolution (R Retina picks 2x).
#
# Data lives in ~/Library/Application Support/Renku, shared with MacRenkuOS
# (`renkuos` command). Writes persist in renku-arm64-live-overlay.qcow2 there
# (delete it to reset the system), the home folder in renku-arm64-live-home.qcow2
# (kept when a new release replaces the overlay; delete it to reset the home
# folder). Extra args pass to the launcher (e.g. --window, --bridged,
# --restore to boot the copies kept after the last clean shutdown, --report).
# FOREGROUND=1 keeps QEMU attached to this terminal.
set -euo pipefail

DATA="$HOME/Library/Application Support/Renku"
REPO=rainygirl/renkuos-arm64
# (RENKU_RAW: where the launcher files come from instead, for a test)
RAW="${RENKU_RAW:-https://raw.githubusercontent.com/$REPO/main}"
ISO="$DATA/renku-arm64-live.iso"
OVERLAY="$DATA/renku-arm64-live-overlay.qcow2"
TAG_FILE="$DATA/renku-arm64-live.tag"
ISO_URL="https://github.com/$REPO/releases/latest/download/renku-arm64-live-current.iso"
LOG="$DATA/qemu.log"

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# --status: the release, the disks and whether it runs; downloads nothing
if [ "${1:-}" = "--status" ]; then
  [ -x "$DATA/run-qemu-renku-arm64.sh" ] || { echo "RenkuOS has not been set up here yet ($DATA)."; exit 0; }
  latest=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
    | sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' | head -1) || true
  RENKU_LATEST_TAG="$latest" RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img" \
    exec "$DATA/run-qemu-renku-arm64.sh" --live --status
fi

# (this folder's overlay: another one, of a test or a checkout, is not this)
if pgrep -fx "(.*/)?qemu-system-aarch64 .*-drive file=$(printf '%s' "$OVERLAY" | sed 's/[][\.*^$]/\\&/g'),.*" >/dev/null; then
  echo "RenkuOS live session is already running."
  exit 0
fi

# ---------------------------------------------------------------- QEMU
[ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)"
if ! command -v qemu-system-aarch64 >/dev/null; then
  command -v brew >/dev/null || die "Homebrew is required (https://brew.sh)"
  log "Installing QEMU"
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 brew install --quiet qemu
fi
command -v clang >/dev/null || die "the notch dylib needs a compiler: xcode-select --install"

# ---------------------------------------------------------------- launcher
mkdir -p "$DATA/tools/qemu-notch"
cd "$DATA"
fetch() {  # $1 = repo path; keeps the cached copy when offline
  if curl -fsSL --max-time 20 -o "$1.part" "$RAW/$1"; then
    if ! cmp -s "$1.part" "$1"; then
      mv "$1.part" "$1"
      # a changed source invalidates what is built from it
      case "$1" in
        tools/qemu-notch/*.m) rm -f tools/qemu-notch/libqemu-notch.dylib tools/qemu-notch/mic-status ;;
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
fetch tools/qemu-notch/build.sh
fetch tools/qemu-notch/qemu-notch.m
fetch tools/qemu-notch/mic-status.m
fetch tools/mac-folder.pl
fetch tools/iso-delta.pl
chmod +x run-qemu-renku-arm64.sh tools/qemu-notch/build.sh
if [ ! -f tools/qemu-notch/libqemu-notch.dylib ] || [ ! -x tools/qemu-notch/mic-status ]; then
  log "Building the notch dylib"
  tools/qemu-notch/build.sh >/dev/null || die "could not build libqemu-notch.dylib"
fi

# ---------------------------------------------------------------- live ISO
release=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null) || true
latest=$(printf '%s' "$release" | sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' | head -1)
# The SHA-256 GitHub itself computed for the release's ISO when it was
# uploaded: a download that came out different (cut short, damaged, or
# changed on the way) is not booted. Empty when the API gave none.
want_sha=$(printf '%s' "$release" | perl -0777 -ne \
  'print $1 if /"name":\s*"renku-arm64-live-current\.iso",(?:(?!"name").)*?"digest":\s*"sha256:([0-9a-f]{64})"/s')
current=$(cat "$TAG_FILE" 2>/dev/null || true)
# A session saved when RenkuOS was last quit belongs to the image it ran
# on: a new release waits until RenkuOS is shut down from inside, when the
# launcher puts the one it downloaded meanwhile in place.
if [ -s "$ISO" ] && [ -f "$OVERLAY.vmstate" ] && [ -n "$latest" ] && [ "$latest" != "$current" ]; then
  log "RenkuOS $latest is out; it is put in place once RenkuOS is shut down (Deskbar > Shut Down)"
  latest="$current"
fi
# The launcher downloads a new release while RenkuOS runs (renku-arm64-live.iso.next)
if [ -n "$latest" ] && [ "$latest" != "$current" ] && [ -s "$ISO.next" ] \
   && [ "$(cat "$ISO.next.tag" 2>/dev/null)" = "$latest" ]; then
  log "Using the RenkuOS $latest image downloaded earlier"
  mv "$ISO.next" "$ISO"
  rm -f "$ISO.next.tag" "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.before-restore"
  echo "$latest" > "$TAG_FILE"
  current="$latest"
fi
if [ ! -s "$ISO" ] || { [ -n "$latest" ] && [ "$latest" != "$current" ]; }; then
  # A partial download of a different release cannot be resumed.
  [ "$(cat "$ISO.part.tag" 2>/dev/null)" = "$latest" ] || rm -f "$ISO.part" "$ISO.gz.part"
  echo "$latest" > "$ISO.part.tag"
  log "Downloading the RenkuOS live image${latest:+ ($latest)}"
  # half a GB that is downloaded again anyway: not for Time Machine
  # (run-qemu-renku-arm64.sh does the same for the ISO itself)
  touch "$ISO.gz.part" "$ISO.part"
  tmutil addexclusion "$ISO.gz.part" "$ISO.part" >/dev/null 2>&1 || true
  got=0
  # Only the blocks that changed, from the image already here, where the
  # release lists them (.blocks): a tenth of the image, about
  if [ -s "$ISO" ] && [ -n "$latest" ] && [ -f tools/iso-delta.pl ]; then
    base="https://github.com/$REPO/releases/download/$latest/renku-arm64-live-current.iso"
    if curl -fsSL --max-time 60 -o "$ISO.blocks" "$base.blocks" 2>/dev/null; then
      log "Downloading only what changed"
      perl tools/iso-delta.pl update "$ISO" "$ISO.blocks" "$base" "$ISO.part" && got=1 \
        || echo "That did not work; downloading the whole image."
    fi
    rm -f "$ISO.blocks"
  fi
  # gzip'd, a fifth smaller; releases from before it only have the .iso
  if [ "$got" = 1 ]; then
    :
  elif curl -fL --retry 3 --progress-bar -C - -o "$ISO.gz.part" "$ISO_URL.gz"; then
    if gzip -dc "$ISO.gz.part" > "$ISO.part"; then
      rm -f "$ISO.gz.part"
      got=1
    else
      # a broken download: the plain image instead
      rm -f "$ISO.gz.part" "$ISO.part"
      curl -fL --retry 3 --progress-bar -o "$ISO.part" "$ISO_URL" && got=1
    fi
  elif [ ! -s "$ISO.gz.part" ]; then
    rm -f "$ISO.gz.part"
    curl -fL --retry 3 --progress-bar -C - -o "$ISO.part" "$ISO_URL" && got=1
  fi
  if [ "$got" = 1 ] && [ -n "$want_sha" ]; then
    log "Checking the image"
    have_sha=$(shasum -a 256 "$ISO.part" | cut -d' ' -f1)
    if [ "$have_sha" != "$want_sha" ]; then
      rm -f "$ISO.part" "$ISO.gz.part" "$ISO.part.tag"
      echo "The downloaded image is not the one released (SHA-256 $have_sha, expected $want_sha)." >&2
      got=0
    fi
  fi
  if [ "$got" = 1 ]; then
    mv "$ISO.part" "$ISO"
    # the overlay, and its clean copies, are bound to the old ISO; the home
    # disk (renku-arm64-live-home.qcow2) is not, and stays
    rm -f "$ISO.part.tag" "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.before-restore" \
      "$OVERLAY.vmstate" "$OVERLAY.vmstate.info" "$ISO.next" "$ISO.next.tag"
    echo "$latest" > "$TAG_FILE"
  else
    [ -s "$ISO" ] || die "could not download the RenkuOS live image (rerun to try again)"
    echo "Download failed; booting the cached image."
  fi
fi

# ---------------------------------------------------------------- boot
export RENKU_ISO="$ISO" RENKU_DISK="$DATA/renku-arm64-vm.img"   # overlay goes next to RENKU_DISK
log "Booting RenkuOS live, full screen over the notch. Cmd+F leaves full screen."
if [ "${FOREGROUND:-0}" = 1 ]; then
  exec ./run-qemu-renku-arm64.sh --live "$@"
fi
nohup ./run-qemu-renku-arm64.sh --live "$@" > "$LOG" 2>&1 &
echo "Started (log: $LOG)."
