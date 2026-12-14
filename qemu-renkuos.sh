#!/bin/bash
# One-shot RenkuOS arm64 live session on QEMU for notched MacBooks.
#   - installs QEMU with Homebrew if it is missing (never upgrades it)
#   - fetches the launcher (run-qemu-renku-arm64.sh) and the notch dylib source
#     from github.com/rainygirl/renkuos-arm64
#   - downloads the live ISO from the latest release (again only when a newer
#     release exists), then boots it with --live
# Full screen is macOS's own (a Space of its own) and covers the whole panel,
# notch strip included, at the panel's native resolution (R Retina picks 2x).
#
# Data lives in ~/Library/Application Support/Renku, shared with MacRenkuOS
# (`renkuos` command). Writes persist in renku-arm64-live-overlay.qcow2 there
# (delete it to reset the system), the home folder in renku-arm64-live-home.qcow2
# (kept when a new release replaces the overlay; delete it to reset the home
# folder). Extra args pass to the launcher (e.g. --window, --clipboard,
# --restore to boot the copies kept after the last clean shutdown, --report).
# FOREGROUND=1 keeps QEMU attached to this terminal.
set -euo pipefail

DATA="$HOME/Library/Application Support/Renku"
REPO=rainygirl/renkuos-arm64
RAW="https://raw.githubusercontent.com/$REPO/main"
ISO="$DATA/renku-arm64-live.iso"
OVERLAY="$DATA/renku-arm64-live-overlay.qcow2"
TAG_FILE="$DATA/renku-arm64-live.tag"
ISO_URL="https://github.com/$REPO/releases/latest/download/renku-arm64-live-current.iso"
LOG="$DATA/qemu.log"

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

if pgrep -f "qemu-system-aarch64.*renku-arm64-live-overlay" >/dev/null; then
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
      # a changed source invalidates the built dylib
      if [ "$1" = tools/qemu-notch/qemu-notch.m ]; then rm -f tools/qemu-notch/libqemu-notch.dylib; fi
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
chmod +x run-qemu-renku-arm64.sh tools/qemu-notch/build.sh
if [ ! -f tools/qemu-notch/libqemu-notch.dylib ]; then
  log "Building the notch dylib"
  tools/qemu-notch/build.sh >/dev/null || die "could not build libqemu-notch.dylib"
fi

# ---------------------------------------------------------------- live ISO
latest=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
  | sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' | head -1) || true
current=$(cat "$TAG_FILE" 2>/dev/null || true)
if [ ! -s "$ISO" ] || { [ -n "$latest" ] && [ "$latest" != "$current" ]; }; then
  # A partial download of a different release cannot be resumed.
  [ "$(cat "$ISO.part.tag" 2>/dev/null)" = "$latest" ] || rm -f "$ISO.part" "$ISO.gz.part"
  echo "$latest" > "$ISO.part.tag"
  log "Downloading the RenkuOS live image${latest:+ ($latest)}"
  # half a GB that is downloaded again anyway: not for Time Machine
  # (run-qemu-renku-arm64.sh does the same for the ISO itself)
  touch "$ISO.gz.part" "$ISO.part"
  tmutil addexclusion "$ISO.gz.part" "$ISO.part" >/dev/null 2>&1 || true
  # gzip'd, a fifth smaller; releases from before it only have the .iso
  got=0
  if curl -fL --retry 3 --progress-bar -C - -o "$ISO.gz.part" "$ISO_URL.gz"; then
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
  if [ "$got" = 1 ]; then
    mv "$ISO.part" "$ISO"
    # the overlay, and its clean copies, are bound to the old ISO; the home
    # disk (renku-arm64-live-home.qcow2) is not, and stays
    rm -f "$ISO.part.tag" "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.before-restore"
    echo "$latest" > "$TAG_FILE"
  else
    [ -s "$ISO" ] || die "could not download the RenkuOS live image (rerun to resume)"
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
