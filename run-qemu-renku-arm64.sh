#!/bin/bash
#
# Boot RenkuOS arm64 in QEMU, on Apple Silicon (hvf) or under emulation.
#
# Usage:
#   ./run-qemu-renku-arm64.sh                boot the installed disk, full screen
#   ./run-qemu-renku-arm64.sh --install      boot the ISO with the disk attached,
#                                       to partition and install with it
#   ./run-qemu-renku-arm64.sh --live          boot renku-arm64-live.iso alone, no
#                                       separate disk at all -- that medium has
#                                       no Installer on it (see arm64-patch's
#                                       0042/0043), only R Chromium already
#                                       included; what MacRenkuOS runs. Writes
#                                       land in a qcow2 overlay next to the ISO
#                                       that persists across runs (delete it to
#                                       reset to a pristine live session)
#   ./run-qemu-renku-arm64.sh --headless     no window; QMP control socket only
#   ./run-qemu-renku-arm64.sh --tcg          force emulation over hvf
#   ./run-qemu-renku-arm64.sh --bridged      add a second NIC on the real LAN
#                                       (see "Bridged networking" below)
#   ./run-qemu-renku-arm64.sh --clipboard    sync the Mac's clipboard with
#                                       the guest's (see "Clipboard sync")
#   ./run-qemu-renku-arm64.sh --window       start in a window instead of full
#                                       screen (Cmd-F toggles either way);
#                                       --fullscreen is accepted, the default
#   ./run-qemu-renku-arm64.sh --restore      put back the copy of the disk taken
#                                       after the last clean shutdown, then
#                                       boot (see "Clean copies" below)
#
# The disk (renku-arm64-vm.img, created empty on first run) persists between
# runs. The installer medium is renku-arm64.iso, built by
# build-renku-arm64-iso.sh.
#
# Settings this port needs -- not preferences, each one earned by someone
# hitting the failure:
#   - Disks must be attached over USB. QEMU's edk2-aarch64 firmware has no
#     SATA driver, so an AHCI disk is invisible to it and the machine drops
#     to the UEFI Shell with "map: No mapping found".
#   - The installer medium and the target disk need SEPARATE xhci
#     controllers. Four devices on one controller makes the guest's xhci
#     driver fail to address the keyboard and tablet ("unable to set
#     address: I/O error"), and input stops working entirely.
#   - Do not mark the installer medium readonly: the live system writes to
#     its own boot volume.
#   - A guest built with arm64-patch 0005 reads the PL031 clock; without it
#     the guest starts at 1970 and every TLS certificate fails. Shutting
#     down from inside the guest (Deskbar > Shut Down, or `shutdown`) ends
#     QEMU by itself through PSCI, which RenkuOS/Source has had since
#     024aeb68a7; an older tree stops at "safe to turn off" instead.
#   - RENKU_AUDIO=none swaps the CoreAudio backend for silence.
#   - The HDA codec defaults to output-only (hda-output): the duplex codec
#     (hda-duplex, line-out + line-in) makes CoreAudio open the input side
#     too, which fails outright with "Can not open `adc' (no host audio
#     driver)" when the process running this (Terminal, or whatever ran
#     the curl|bash one-liner) has no microphone permission in macOS
#     System Settings -- not something most people running this have
#     granted. RENKU_MIC=1 switches back to hda-duplex for a guest
#     recording app, once that permission is granted.
#
# Bridged networking (--bridged):
#   The default NIC is QEMU usermode NAT (hostfwd tcp:127.0.0.1:2222-:22) --
#   the guest is only reachable from this Mac, never from other machines on
#   the LAN. (The forward used to listen on every interface, which put the
#   guest's sshd on the LAN after all; it is bound to loopback now.)
#   --bridged adds a SECOND NIC on vmnet-bridged, which puts the guest
#   directly on the real network with its own DHCP-assigned IP, reachable
#   from any machine on the LAN (sshd already runs at boot -- see AGENTS.md).
#   It is additive, not a replacement: the first NIC and port 2222 keep
#   working exactly as before.
#
#   vmnet-bridged needs the com.apple.vm.networking entitlement to run
#   unprivileged, which Apple does not hand out to ordinary signed/unsigned
#   binaries (Homebrew's qemu doesn't have it) -- confirmed against QEMU's
#   own issue tracker and Apple's developer forums, not guessed. Without it,
#   vmnet-bridged needs root. --bridged re-execs this script's qemu call
#   through sudo for that reason; it is not needed and not used without the
#   flag. The bridge interface is auto-detected from the default route
#   (`route -n get default`); override with RENKU_NET_IFACE=en1 etc. if that
#   picks the wrong one.
#
#   The guest's bridged IP is DHCP-assigned and not predictable from the
#   host side -- check it in the guest's own Network preferences after boot.
#
# Full screen and the notch:
#   macOS keeps a native full-screen window below a MacBook's camera notch,
#   which left a black strip across the top of the guest. The cocoa display
#   is therefore run with tools/qemu-notch/libqemu-notch.dylib injected
#   (built on first use). Full screen stays macOS's own (a Space of its own,
#   Cmd-Tab works); the dylib moves QEMU's view into a window over the whole
#   screen inside that Space, the strip beside the notch included. The guest
#   is offered the Mac's main display resolution (2560x1664 on a 13" MacBook
#   Air) and its real size, and R Retina picks the UI scale from that;
#   RENKU_RES=WxH overrides the resolution, RENKU_GUEST_SCALE multiplies it,
#   RENKU_NOTCH=0 leaves QEMU's own full screen alone.
#
# Clipboard sync (--clipboard):
#   QEMU's cocoa display has no clipboard support at all (no suboption for
#   it, unlike its GTK/SPICE backends) -- confirmed against `qemu -help`'s
#   own -display listing -- and Haiku has no virtio-console/virtio-serial
#   driver either, so there is no hypervisor-channel shortcut. --clipboard
#   polls instead, over the SSH port that's already open (2222): a
#   background loop pushes `pbpaste` to the guest and pulls the guest's
#   clipboard back with clipboard/clipboard-cli (see clipboard/build.sh)
#   whenever either side changes, once a second. Text only.
#
#   This needs the guest's authorized_keys to already trust a key on this
#   Mac -- the same requirement the SSH section in README.md already has,
#   nothing new. Default identity: ~/.ssh/id_ed25519; override with
#   RENKU_SSH_KEY=/path/to/key if that's not the one the guest trusts.
#
# Shared folder (on by default):
#   The guest's home folder (/boot/home) shows up on the Mac as a network
#   volume named RenkuOS (Finder > Locations), read-write, with no login. The
#   guest serves it over WebDAV (renku_webdavd, arm64-patch 0047) on port
#   2280, forwarded to 127.0.0.1:2280 here only -- never the LAN -- and
#   answering only requests addressed to 127.0.0.1/localhost, so a web page
#   that rebinds its own name to 127.0.0.1 can't reach it either; this
#   script mounts it with `mount_webdav -S` once the guest answers, then
#   unmounts it when QEMU exits. Not through Finder's own "Connect to
#   Server" path (`mount volume` / NetFS): that pops a "connect as" login
#   dialog for 127.0.0.1 even though the server asks for no credentials; -S
#   suppresses all UI.
#
#   Every process on the Mac reaches 127.0.0.1:2280, so the share is not at
#   a guessable URL: every run makes a new share key and the share is at
#   http://127.0.0.1:2280/<share key>/RenkuOS/. A key in the path, not a
#   password: mount_webdav takes a password only from the keychain or a
#   dialog, and webdavfs_agent then asks for keychain access in a dialog of
#   its own, over and over. The guest learns this run's keys from a QEMU
#   guestfwd: connecting to 10.0.2.100:2281, which only the guest can
#   reach, runs `cat` on the keys file in this run's private directory.
#   (Other accounts on the same Mac can read the mounted URL in `mount`'s
#   output; the control key below is in no URL.) A guest from before the
#   keys ignores them and serves /RenkuOS/ as before, which this script
#   then mounts instead.
#
#   A guest built without 0047 just never answers and nothing is mounted.
#   RENKU_SHARE=0 turns the mount off (the port stays forwarded: it is also
#   how the guest is shut down, below), RENKU_SHARE_PORT moves the host
#   port, RENKU_SHARE_MNT moves the mount point (default
#   ~/Library/Application Support/Renku/RenkuOS; Finder lists the volume by
#   name, not by that path).
#
# Shutting down (closing the window, Cmd-Q, Ctrl-C):
#   QEMU on its own pulls the plug on all three, and a guest that loses
#   power before its write-back cache is flushed can come up with a
#   corrupted boot loader or system package (AGENTS.md, "Shut the guest
#   down properly"). This guest does not act on QEMU's ACPI power button
#   (system_powerdown), so instead:
#     - QEMU runs in a process group of its own, so Ctrl-C in this terminal
#       reaches this script and not QEMU;
#     - the notch dylib turns quitting QEMU's window (close button, Cmd-Q)
#       into a QMP system_powerdown, and leaves QEMU running;
#     - Ctrl-C (or SIGTERM/SIGHUP) and every POWERDOWN QEMU reports ask the
#       guest to shut down: POST /.renku/shutdown to renku_webdavd with this
#       run's control key, which runs /bin/shutdown in the guest. The guest
#       then powers QEMU off itself.
#   Asking a second time (window or Ctrl-C) quits QEMU at once, for a guest
#   that no longer answers. A guest from before the shutdown request (or
#   one still booting after 15 s of asking) cannot take it: Ctrl-C then
#   quits QEMU at once, as it always did, and a window close leaves it
#   running -- closing it again is QEMU's own quit, confirmation and all.
#
# Clean copies (on by default; RENKU_SNAPSHOT=0 turns them off):
#   After the guest shuts down cleanly -- powered off from inside, which
#   QMP reports as a guest SHUTDOWN -- the disk it booted from (the live
#   overlay, or renku-arm64-vm.img) is copied next to it as <name>.clean.
#   The copy is an APFS clone (cp -c; a reflink on Linux): instant, and it
#   only takes space as the two diverge. On a filesystem without clones no
#   copy is made. --restore moves the current disk aside as
#   <name>.before-restore and boots the clean copy instead -- for a guest
#   that panics or no longer boots after QEMU was killed under it.
#
# Linux (headless only, as CI runs it -- tests/boot-smoke.sh): firmware from
# the qemu-efi-aarch64 package, KVM when /dev/kvm is usable, no audio, no
# shared-folder mount.
#
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS="$(uname -s)"

DISK="${RENKU_DISK:-$DIR/renku-arm64-vm.img}"
ISO="${RENKU_ISO:-$DIR/renku-arm64.iso}"
HDA_CODEC="hda-output"
[ "${RENKU_MIC:-0}" = "1" ] && HDA_CODEC="hda-duplex"

INSTALL=0; LIVE=0; HEADLESS=0; FORCE_TCG=0; BRIDGED=0; CLIPBOARD=0; FULLSCREEN=1
RESTORE=0
for a in "$@"; do
	case "$a" in
		--install)   INSTALL=1 ;;
		--live)      LIVE=1 ;;
		--headless)  HEADLESS=1 ;;
		--tcg)       FORCE_TCG=1 ;;
		--bridged)   BRIDGED=1 ;;
		--clipboard) CLIPBOARD=1 ;;
		--fullscreen) FULLSCREEN=1 ;;
		--window)    FULLSCREEN=0 ;;
		--restore)   RESTORE=1 ;;
		*) echo "unknown option: $a" >&2; exit 1 ;;
	esac
done
[ "$OS" = "Darwin" ] || HEADLESS=1

# kill -0 fails on a process this user may not signal -- QEMU under sudo
# (--bridged) -- though it runs; ps does not care whose it is.
alive() {
	kill -0 "$1" 2>/dev/null || ps -p "$1" >/dev/null 2>&1
}

# This run's private directory: the keys handed to the guest, the QMP event
# socket, what QMP reported. Not in a path with a space or a comma: QEMU's
# guestfwd splits its command at spaces, and its option parser at commas.
RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/renku-arm64.XXXXXX" 2>/dev/null || true)"
case "$RUN_DIR" in
	""|*" "*|*,*) RUN_DIR="$(mktemp -d /tmp/renku-arm64.XXXXXX)" ;;
esac
chmod 700 "$RUN_DIR"
new_key() {
	od -An -tx1 -N16 /dev/urandom | tr -d ' \n'
}
SHARE_KEY="$(new_key)"
CONTROL_KEY="$(new_key)"
( umask 077; printf '%s\n%s\n' "$SHARE_KEY" "$CONTROL_KEY" > "$RUN_DIR/keys" )
EVENTS="$RUN_DIR/events.qmp"
# Replaced by the full cleanup once QEMU runs.
trap 'rm -rf "$RUN_DIR"' EXIT

# The disk the guest boots from, which clean copies are taken of.
LIVE_OVERLAY="$(dirname "$DISK")/renku-arm64-live-overlay.qcow2"
BOOT_IMAGE="$DISK"
[ "$LIVE" = "1" ] && BOOT_IMAGE="$LIVE_OVERLAY"
SNAPSHOT="${RENKU_SNAPSHOT:-1}"

# A copy that shares its blocks with the original (APFS clone, reflink):
# instant and free until either changes. Never a full copy -- that is many
# GB, every clean shutdown. Fails where the filesystem has no clones.
clone_file() {	# $1 = from, $2 = to
	local tmp="$2.tmp.$$"
	rm -f "$tmp"
	case "$OS" in
		Darwin) cp -c "$1" "$tmp" 2>/dev/null ;;
		*)      cp --reflink=always "$1" "$tmp" 2>/dev/null ;;
	esac || { rm -f "$tmp"; return 1; }
	mv -f "$tmp" "$2"
}

if [ "$RESTORE" = "1" ]; then
	[ -f "$BOOT_IMAGE.clean" ] || { echo "no clean copy to restore: $BOOT_IMAGE.clean does not exist" >&2; exit 1; }
	if [ -f "$BOOT_IMAGE" ]; then
		mv -f "$BOOT_IMAGE" "$BOOT_IMAGE.before-restore"
	fi
	clone_file "$BOOT_IMAGE.clean" "$BOOT_IMAGE" \
		|| cp "$BOOT_IMAGE.clean" "$BOOT_IMAGE" \
		|| { echo "could not restore $BOOT_IMAGE.clean" >&2; exit 1; }
	echo "restored:  $BOOT_IMAGE from the clean copy of $(date -r "$BOOT_IMAGE.clean" '+%Y-%m-%d %H:%M') (the one it replaced is $BOOT_IMAGE.before-restore)"
fi

# A --bridged run execs qemu through sudo, so the QMP socket and serial log
# it creates end up root-owned; a later plain run, as a normal user, can't
# reuse or overwrite them (/tmp's sticky bit blocks removing the socket,
# and the log file's permissions block reopening it for write). Giving
# --bridged its own filenames avoids that collision entirely instead of
# trying to clean up across privilege levels.
QMP="${RENKU_QMP:-/tmp/renku-arm64.qmp}"
SERIAL="${RENKU_SERIAL:-$DIR/serial.log}"
SSH_PORT="${RENKU_SSH_PORT:-2222}"
SHARE="${RENKU_SHARE:-1}"
[ "$OS" = "Darwin" ] || SHARE=0
SHARE_PORT="${RENKU_SHARE_PORT:-2280}"
SHARE_BASE="http://127.0.0.1:$SHARE_PORT"
SHARE_MNT="${RENKU_SHARE_MNT:-$HOME/Library/Application Support/Renku/RenkuOS}"
# renku_webdavd's port is forwarded even with RENKU_SHARE=0: the shutdown
# request goes through it too. The guestfwd hands the guest this run's keys.
NET_ARGS=(-netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22,hostfwd=tcp:127.0.0.1:$SHARE_PORT-:2280,guestfwd=tcp:10.0.2.100:2281-cmd:cat $RUN_DIR/keys"
          -device virtio-net-pci,netdev=n0)
RUNNER=()
if [ "$BRIDGED" = "1" ]; then
	QMP="${RENKU_QMP:-/tmp/renku-arm64-bridged.qmp}"
	SERIAL="${RENKU_SERIAL:-$DIR/serial-bridged.log}"
	IFACE="${RENKU_NET_IFACE:-$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')}"
	[ -n "$IFACE" ] || { echo "could not auto-detect the default network interface -- set RENKU_NET_IFACE=en0 (or similar) and retry" >&2; exit 1; }
	NET_ARGS+=(-netdev vmnet-bridged,id=n1,ifname="$IFACE" -device virtio-net-pci,netdev=n1)
	echo "bridged:  $IFACE (needs sudo -- vmnet-bridged has no entitlement to run unprivileged)"
	if [ "$(id -u)" != "0" ]; then
		RUNNER=(sudo)
	fi
fi

if [ "$LIVE" = "0" ] && pgrep -f "qemu-system-aarch64.*$DISK" >/dev/null 2>&1; then
	echo "already running against $DISK -- two QEMU instances on the same disk will corrupt it" >&2
	exit 1
fi
if [ "$LIVE" = "1" ] && pgrep -f "qemu-system-aarch64.*$LIVE_OVERLAY" >/dev/null 2>&1; then
	echo "a --live session is already running against the same overlay -- two instances on it will corrupt it" >&2
	exit 1
fi

# --live boots the ISO alone (no disk at all, see MEDIA below) -- nothing
# here needs $DISK to exist.
if [ "$LIVE" = "0" ] && [ ! -f "$DISK" ]; then
	[ "$INSTALL" = "1" ] || echo "no disk yet at $DISK -- creating an empty one, but it has no OS on it; run with --install first" >&2
	# A pre-partitioned template (MBR + an empty BFS data partition, same
	# layout and sizes as $ISO's own anyboot MBR, with the EFI System
	# Partition copied verbatim from it too) skips DriveSetup entirely:
	# Installer finds a ready BFS target the moment it opens, rather than
	# "No suitable partition found" over an unpartitioned raw file. Falls
	# back to the old empty-raw-file behavior if the template is missing
	# (building this port from source without it) -- Installer then needs
	# DriveSetup run by hand first, same as always.
	TEMPLATE="${RENKU_DISK_TEMPLATE:-$DIR/arm64-patch/renku-arm64-template-disk.qcow2}"
	if [ -f "$TEMPLATE" ]; then
		qemu-img convert -f qcow2 -O raw "$TEMPLATE" "$DISK"
	else
		qemu-img create -f raw "$DISK" 16G
	fi
fi

FW="${RENKU_FIRMWARE:-}"
for c in /opt/homebrew/share/qemu/edk2-aarch64-code.fd \
         /usr/local/share/qemu/edk2-aarch64-code.fd \
         /usr/share/qemu/edk2-aarch64-code.fd \
         /usr/share/qemu-efi-aarch64/QEMU_EFI.fd; do
	[ -z "$FW" ] && [ -f "$c" ] && FW="$c"
done
[ -n "$FW" ] || { echo "no aarch64 EFI firmware found (brew install qemu; on Linux, apt install qemu-efi-aarch64)" >&2; exit 1; }

ACCEL=tcg; CPU=max
if [ "$FORCE_TCG" = "0" ] && [ "$OS" = "Darwin" ] && [ "$(uname -m)" = "arm64" ] \
   && qemu-system-aarch64 -accel help 2>/dev/null | grep -q hvf; then
	ACCEL=hvf; CPU=host
elif [ "$FORCE_TCG" = "0" ] && [ "$OS" = "Linux" ] && [ "$(uname -m)" = "aarch64" ] \
   && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
	ACCEL=kvm; CPU=host
fi

MEDIA=()
if [ "$LIVE" = "1" ]; then
	if [ ! -f "$ISO" ]; then
		echo "live medium not found: $ISO -- build it with RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso" >&2
		exit 1
	fi
	# No separate disk: the live medium has no Installer on it (see
	# arm64-patch's 0043) and is never installed from, only booted -- same
	# qcow2-overlay-over-the-ISO trick as --install, minus the second
	# controller and disk a real install would need. Unlike --install's own
	# overlay below (genuinely scratch -- the real install target is
	# $DISK, a separate file), this overlay is the only writable storage
	# the live session has at all, so it is kept across runs rather than
	# recreated every time: wiping it on every launch would silently discard
	# anything the guest wrote (R Chromium's profile, saved files, ...).
	# Delete it by hand to go back to a pristine live session.
	#
	# The overlay is larger than the ISO (LIVE_DISK_GB, 16 by default): the
	# space past the image costs nothing until written, and on its first
	# login the guest moves the EFI partition to the end and grows /boot
	# into the rest (arm64-patch's 0046). An overlay made before this was
	# exactly the ISO's size; it is enlarged in place.
	ISO_OVERLAY="$LIVE_OVERLAY"
	LIVE_DISK_GB="${LIVE_DISK_GB:-16}"
	if [ ! -f "$ISO_OVERLAY" ]; then
		qemu-img create -f qcow2 -F raw -b "$ISO" "$ISO_OVERLAY" "${LIVE_DISK_GB}G" >/dev/null \
			|| { echo "could not create a qcow2 overlay for $ISO" >&2; exit 1; }
	else
		have="$(qemu-img info "$ISO_OVERLAY" | sed -n 's/^virtual size: .*(\([0-9]*\) bytes)$/\1/p')"
		if [ -n "$have" ] && [ "$have" -lt $((LIVE_DISK_GB * 1024 * 1024 * 1024)) ]; then
			qemu-img resize -q "$ISO_OVERLAY" "${LIVE_DISK_GB}G" \
				|| echo "could not enlarge $ISO_OVERLAY to ${LIVE_DISK_GB}G" >&2
		fi
	fi
	MEDIA=(-drive file="$ISO_OVERLAY",if=none,id=drv0,format=qcow2
	       -device usb-storage,bus=usb.0,drive=drv0)
	echo "medium:   $ISO (live, writes persist in $ISO_OVERLAY -- delete it to reset)"
elif [ "$INSTALL" = "1" ]; then
	if [ ! -f "$ISO" ]; then
		echo "installer medium not found: $ISO -- building it now (this can take a while)" >&2
		"$DIR/build-renku-arm64-iso.sh"
	fi
	# ISO first (boots), target disk on its own controller.
	#
	# The ISO is never attached directly: a qcow2 overlay backed by it
	# means every write the guest makes lands in the overlay, and the ISO
	# itself is only ever opened for reading, straight from qcow2's own
	# backing-file semantics -- no `readonly=on` needed, and unlike that
	# flag, this does not stop the guest from writing to the anyboot
	# image's own live-session area, which it does use (RenkuOS's anyboot
	# image carries a writable area for things like syslog during a live
	# session; `readonly=on` on the raw ISO, tried first, blocked that
	# outright and turned an ordinary write into a BFS "last transaction
	# still open" kernel panic -- confirmed via the exact "Read-only file
	# system" / "could not write back" lines the panic logged just before
	# it, on a session that had been live for several minutes). The
	# overlay is recreated fresh on every launch -- it is scratch for this
	# one live/install session, not something that needs to survive a
	# restart (unlike $DISK, the actual install target).
	ISO_OVERLAY="$(dirname "$DISK")/renku-arm64-iso-overlay.qcow2"
	rm -f "$ISO_OVERLAY"
	qemu-img create -f qcow2 -F raw -b "$ISO" "$ISO_OVERLAY" >/dev/null \
		|| { echo "could not create a qcow2 overlay for $ISO" >&2; exit 1; }
	MEDIA=(-drive file="$ISO_OVERLAY",if=none,id=drv0,format=qcow2
	       -device usb-storage,bus=usb.0,drive=drv0
	       -device qemu-xhci,id=usb2
	       -drive file="$DISK",if=none,id=drv1,format=raw
	       -device usb-storage,bus=usb2.0,drive=drv1)
	echo "medium:   $ISO (via a throwaway qcow2 overlay)"
else
	MEDIA=(-drive file="$DISK",if=none,id=drv0,format=raw
	       -device usb-storage,bus=usb.0,drive=drv0)
fi

# The guest's screen: the Mac's main display, in pixels, unless overridden.
RES="${RENKU_RES:-}"
if [ -z "$RES" ] && command -v system_profiler >/dev/null 2>&1; then
	RES="$(system_profiler SPDisplaysDataType 2>/dev/null \
		| awk '/Resolution:/ { print $2 "x" $4; exit }' || true)"
fi
case "$RES" in
	[0-9]*x[0-9]*) ;;
	*) RES=2560x1600 ;;
esac
GPU=(-device virtio-gpu-pci,xres="${RES%x*}",yres="${RES#*x}")
# What full screen offers the guest (with the notch dylib): the panel times
# RENKU_GUEST_SCALE each way, 1 by default -- the panel's own 2560x1664.
# RenkuOS chooses its UI scale from the pixel density (R Retina, UI scale
# Automatic: 2x at 224 dpi). A scale of 2 needs a virtio_gpu frame buffer
# larger than R Retina's 5120x2880.
GUEST_SCALE="${RENKU_GUEST_SCALE:-1}"
GUEST_FULL="$(( ${RES%x*} * GUEST_SCALE ))x$(( ${RES#*x} * GUEST_SCALE ))"

ENV_ARGS=()
if [ "$HEADLESS" = "1" ]; then
	DISPLAY_ARGS=(-display none "${GPU[@]}" -serial file:"$SERIAL")
else
	# zoom-interpolation: the guest is scaled into the window's backing store
	# (2940x1912 on a 2560x1664 panel set to "looks like 1470x956"), and
	# QEMU's default nearest-neighbour scaling dithers; smooth it instead
	COCOA=cocoa,zoom-to-fit=on,zoom-interpolation=on
	[ "$FULLSCREEN" = "1" ] && COCOA="$COCOA,full-screen=on"
	DISPLAY_ARGS=(-display "$COCOA" "${GPU[@]}" -serial file:"$SERIAL")
	# The dylib also turns quitting QEMU's window into a clean shutdown (see
	# "Shutting down" above), so it is loaded with RENKU_NOTCH=0 too, its
	# full-screen part then switched off.
	NOTCH="$DIR/tools/qemu-notch/libqemu-notch.dylib"
	[ -f "$NOTCH" ] || "$DIR/tools/qemu-notch/build.sh" >/dev/null \
		|| echo "could not build $NOTCH -- full screen will stop below the notch, and closing the window quits QEMU without a clean shutdown" >&2
	if [ -f "$NOTCH" ] && [ "${RENKU_NOTCH:-1}" != "1" ]; then
		ENV_ARGS=(env DYLD_INSERT_LIBRARIES="$NOTCH" QEMU_NOTCH_DISABLE=1 QEMU_GRACEFUL_QMP="$QMP")
	fi
	if [ "${RENKU_NOTCH:-1}" = "1" ]; then
		[ -f "$NOTCH" ] && ENV_ARGS=(env DYLD_INSERT_LIBRARIES="$NOTCH" QEMU_NOTCH_SIZE="$GUEST_FULL" QEMU_GRACEFUL_QMP="$QMP")
		# QEMU 11 sizes the guest as the view's points times the backing scale
		# (it used the points alone before), so the dylib proposes points there.
		QEMU_MAJOR="$(qemu-system-aarch64 --version 2>/dev/null | sed -n 's/.*version \([0-9]*\)\..*/\1/p' | head -1)"
		[ -f "$NOTCH" ] && [ "${QEMU_MAJOR:-0}" -ge 11 ] && ENV_ARGS+=(QEMU_NOTCH_POINTS=1)
		# Hold the guest (-S) until full screen has offered the panel's size:
		# app_server picks the UI scale once, at boot, and a guest that booted
		# while QEMU was still a small window kept the largest scale. The
		# dylib sends "cont" over QMP once in full screen (or after 30 s).
		if [ -f "$NOTCH" ] && [ "$FULLSCREEN" = "1" ]; then
			ENV_ARGS+=(QEMU_NOTCH_QMP="$QMP")
			HOLD_ARGS=(-S)
		fi
	fi
fi

rm -f "$QMP"
if [ "$LIVE" = "0" ]; then echo "disk:     $DISK"; fi
echo "accel:    $ACCEL   cpu: $CPU"
echo "serial:   $SERIAL"
echo "qmp:      $QMP"
echo "screen:   $RES"

AUDIO="${RENKU_AUDIO:-coreaudio}"
[ "$OS" = "Darwin" ] || AUDIO="${RENKU_AUDIO:-none}"

QEMU_BIN="$(command -v qemu-system-aarch64)"
[ -n "$QEMU_BIN" ] || { echo "qemu-system-aarch64 not found in PATH" >&2; exit 1; }

qemu_args_for() {
	# $1 = vCPU count for this attempt
	printf '%s\n' \
		-M virt -cpu "$CPU" -accel "$ACCEL" -smp "$1" -m "${RENKU_MEM:-8192}" \
		-bios "$FW" \
		-device qemu-xhci,id=usb
	printf '%s\n' "${MEDIA[@]}"
	printf '%s\n' \
		-device usb-kbd,bus=usb.0 \
		-device usb-tablet,bus=usb.0
	printf '%s\n' "${NET_ARGS[@]}"
	printf '%s\n' \
		-audiodev "$AUDIO",id=snd0 -device intel-hda -device "$HDA_CODEC",audiodev=snd0 \
		-qmp unix:"$QMP",server,nowait \
		-qmp unix:"$EVENTS",server,nowait
	printf '%s\n' "${DISPLAY_ARGS[@]}"
	if [ -n "${HOLD_ARGS+set}" ] && [ "${#HOLD_ARGS[@]}" -gt 0 ]; then
		printf '%s\n' "${HOLD_ARGS[@]}"
	fi
	return 0
}

# QEMU in a process group of its own: Ctrl-C in this terminal goes to the
# terminal's foreground group, and QEMU quits on SIGINT without asking the
# guest -- the very thing "Shutting down" above is there to avoid. This
# script gets it instead and shuts the guest down. (perl only because macOS
# has no setsid(1); without it, QEMU stays in this group as before.)
OWN_GROUP=()
command -v perl >/dev/null 2>&1 \
	&& OWN_GROUP=(perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or die "exec $ARGV[0]: $!\n"' --)

# --bridged runs QEMU through sudo, and a process outside the terminal's
# foreground group cannot ask for a password: ask now.
if [ "${#RUNNER[@]}" -gt 0 ] && [ "${#OWN_GROUP[@]}" -gt 0 ]; then
	sudo -v || exit 1
fi

# Sends one QMP command ("quit", "system_powerdown", ...). nc -w rather than
# timeout(1), which macOS does not have.
qmp() {
	{ printf '{"execute":"qmp_capabilities"}\n{"execute":"%s"}\n' "$1"; sleep 1; } \
		| nc -w 3 -U "$QMP" >/dev/null 2>&1 || true
}

# Launches qemu in the background (not exec'd -- the boot watchdog below
# needs this script's own process alive to watch serial.log and, if it
# must, kill and retry) and prints its PID.
LAST_LAUNCH_PID=""
launch_qemu() {
	local args=() line
	while IFS= read -r line; do args+=("$line"); done < <(qemu_args_for "$1")
	rm -f "$SERIAL" "$EVENTS"
	"${OWN_GROUP[@]+"${OWN_GROUP[@]}"}" "${RUNNER[@]+"${RUNNER[@]}"}" \
		"${ENV_ARGS[@]+"${ENV_ARGS[@]}"}" "$QEMU_BIN" "${args[@]}" &
	LAST_LAUNCH_PID=$!
}

# A spurious-interrupt storm on the virtio network device's PCI IRQ is a
# known QEMU/hvf issue on this Mac (not this port's code: reproduces across
# every disk image, ISO, accelerator and device combination tried -- see
# AGENTS.md). Its serial-console signature is "Last message repeated" lines
# arriving back to back without the kernel boot log ever moving past them.
# Lower vCPU counts make the race far less likely to ever trigger, at the
# cost of a slower boot, so a hung attempt is retried once at -smp 2 and
# once more at -smp 1 before giving up. Returns 0 (hang) or 1 (looks fine,
# or the guest exited on its own -- a real shutdown, not this bug).
boot_watchdog() {
	local budget="$1" pid="$2"
	local elapsed=0 consecutive_repeats=0 stalled_checks=0 last_size=-1 cur_size last_line
	while [ "$elapsed" -lt "$budget" ]; do
		if ! alive "$pid"; then
			return 1
		fi
		if [ -f "$SERIAL" ]; then
			cur_size="$(wc -c <"$SERIAL" 2>/dev/null || echo 0)"
			if [ "$cur_size" = "$last_size" ]; then
				stalled_checks=$((stalled_checks + 1))
			else
				stalled_checks=0
			fi
			last_size="$cur_size"
			last_line="$(tail -n 1 "$SERIAL" 2>/dev/null || true)"
			case "$last_line" in
				"Last message repeated"*) consecutive_repeats=$((consecutive_repeats + 1)) ;;
				*) consecutive_repeats=0 ;;
			esac
			if [ "$consecutive_repeats" -ge 4 ]; then
				return 0
			fi
			# Prolonged total silence further into boot than firmware/splash
			# would normally still be running is the same hang without the
			# storm (seen under some vCPU/GIC combinations) -- 20s of an
			# unmoving byte count, itself not checked before 20s in, so a
			# legitimately slow early stage is never mistaken for it. But
			# only up to the point the network stack comes up
			# (register_domain lines, well past the early driver-loading
			# window spurious interrupts show up in): once the system
			# reaches a usable desktop or an interactive installer, ordinary
			# GUI use produces no serial chatter at all while idle -- a user
			# reading the Welcome dialog, or this script's own QMP-driven
			# screendumps between clicks, both look exactly like "stalled"
			# to a byte count alone. A fixed elapsed-time cutoff was tried
			# first and confirmed NOT enough -- boot time to reach that
			# point varies, and GUI interaction can still be going on well
			# past any reasonable fixed bound. Confirmed happening before
			# this fix: a live GUI session sitting at Installer's main
			# dialog got killed and silently restarted from scratch by this
			# exact check, repeatedly, each time wiping out an in-progress
			# install.
			if [ "$elapsed" -ge $((20 * WATCHDOG_SCALE)) ] \
					&& [ "$stalled_checks" -ge $((20 * WATCHDOG_SCALE)) ] \
					&& ! grep -q "register_domain" "$SERIAL" 2>/dev/null; then
				return 0
			fi
		fi
		sleep 1
		elapsed=$((elapsed + 1))
	done
	return 1
}

# Watches for the rest of the session (not just the boot window above):
# a guest kernel panic drops into the kernel debugger (KDL), which answers
# nothing -- no mouse, no keyboard, no network -- and from the outside
# looks exactly like QEMU itself hanging. Confirmed happening on a disk
# left dirty by an earlier forced-kill of this same script (see AGENTS.md's
# "Shut the guest down properly" note): BFS remounted read-only, and the
# next write (syslog_daemon, in the case that was actually seen) panicked
# with "last transaction still open". Detecting it here turns a silently
# frozen window into a clean QMP quit plus a message that says why --
# this script can't fix a corrupted disk, but it can stop pretending
# nothing is wrong. Runs until $1 (the qemu PID) exits on its own.
panic_watchdog() {
	local pid="$1"
	trap '' HUP INT
	while alive "$pid"; do
		if [ -f "$SERIAL" ] && tail -c 4096 "$SERIAL" 2>/dev/null \
				| grep -qE 'PANIC:|^kdebug>|entered the debugger'; then
			echo "PANIC: the guest crashed (kernel panic or a team's debug_server catching it) -- the serial log shows it, not QEMU hanging. Quitting cleanly instead of leaving an unresponsive window; if this was a kernel panic, the disk this VM boots from is likely corrupted (see AGENTS.md's \"Shut the guest down properly\" note) and may need reinstalling." >&2
			qmp quit
			touch "$PANIC_MARKER"
			return
		fi
		sleep 3
	done
}

share_unmount() {
	mount | grep -qF " on $SHARE_MNT (" || return 0
	umount "$SHARE_MNT" 2>/dev/null || diskutil unmount force "$SHARE_MNT" >/dev/null 2>&1 || true
}

# HTTP status of a PROPFIND (depth 0) on a URL, 000 when nothing answers.
propfind_status() {
	curl -s -m 2 -o /dev/null -w '%{http_code}' -X PROPFIND -H 'Depth: 0' "$1" 2>/dev/null || true
}

# Mounts the guest's renku_webdavd whenever it answers and isn't mounted,
# for as long as QEMU runs: the guest may take a while to boot, a guest
# restart (0046's first-run one included) takes the server away and
# webdavfs, with no UI to ask, unmounts by itself -- so it is mounted again
# once the guest is back. A guest without 0047 never answers at all.
# The share is below this run's share key; a guest from before the keys
# serves its whole /boot at /RenkuOS/ instead, and that is mounted then.
share_mount_loop() {
	local pid="$1" said=0 url what
	trap '' HUP INT
	share_unmount   # left over from a run that never got to clean up
	mkdir -p "$SHARE_MNT"
	while alive "$pid"; do
		if ! mount | grep -qF " on $SHARE_MNT ("; then
			url=""
			if [ "$(propfind_status "$SHARE_BASE/$SHARE_KEY/RenkuOS/")" = 207 ]; then
				url="$SHARE_BASE/$SHARE_KEY/RenkuOS/"; what="home folder"
			elif [ "$(propfind_status "$SHARE_BASE/RenkuOS/")" = 207 ]; then
				url="$SHARE_BASE/RenkuOS/"; what="/boot (an image from before the share keys)"
			fi
			if [ -n "$url" ] && /sbin/mount_webdav -S -v RenkuOS "$url" "$SHARE_MNT" 2>/dev/null; then
				[ "$said" = 1 ] || echo "shared:   the guest's $what is mounted as RenkuOS (Finder > Locations)"
				said=1
			fi
		fi
		sleep 3
	done
}

# Asks the guest to shut down: renku_webdavd runs /bin/shutdown for a POST
# with this run's control key (passed to curl on stdin, never on its
# command line, where ps would show it). Retries for 15 s while nothing
# answers -- a guest still booting. Fails at once for a guest that answers
# without taking it: an image from before the shutdown request.
request_guest_shutdown() {
	local status i
	for i in $(seq 1 15); do
		status="$(printf 'header = "Authorization: Bearer %s"\n' "$CONTROL_KEY" \
			| curl -s -m 3 -o /dev/null -w '%{http_code}' -K - -X POST \
				"$SHARE_BASE/.renku/shutdown" 2>/dev/null || true)"
		case "$status" in
			202) return 0 ;;
			000|"") sleep 1 ;;
			*) return 1 ;;
		esac
	done
	return 1
}

# One clean shutdown per run, however many ways it was asked for (QEMU
# reports a POWERDOWN for each window close; Ctrl-C asks directly).
# $1 says who asked. If the guest cannot take the request -- an image from
# before it, or one not up yet -- a signal quits QEMU at once, which is
# what Ctrl-C always did; a window close leaves QEMU running instead, and
# closing it again is QEMU's own quit, confirmation dialog and all, as it
# was before the dylib took over the first close.
guest_shutdown() {
	local origin="$1"
	mkdir "$RUN_DIR/shutdown-asked" 2>/dev/null || return 0
	echo "shutdown: asking RenkuOS to shut down cleanly (ask again to quit QEMU at once)" 2>/dev/null || true
	if request_guest_shutdown; then
		echo "shutdown: RenkuOS is shutting down; QEMU quits when it is done" 2>/dev/null || true
	elif [ "$origin" = window ]; then
		echo "shutdown: the guest did not take the request (an image from before it, or one that is not up) -- quit QEMU's window again to quit it without a clean shutdown" 2>/dev/null || true
		rmdir "$RUN_DIR/shutdown-asked" 2>/dev/null || true
	else
		echo "shutdown: the guest did not take the request (an image from before it, or one that is not up) -- quitting QEMU without a clean shutdown" 2>/dev/null || true
		qmp quit
	fi
}

# Listens to QMP's events on a socket of its own (the main one stays free
# for the dylib and the watchdogs): a POWERDOWN -- what the dylib turns a
# window close into -- asks the guest to shut down, and the SHUTDOWN at the
# end says whether the guest powered off itself ("guest": true) or QEMU
# was quit under it.
qmp_events_loop() {
	local pid="$1" line
	trap '' HUP INT
	for _ in $(seq 1 50); do [ -S "$EVENTS" ] && break; sleep 0.1; done
	{ printf '{"execute":"qmp_capabilities"}\n'; while alive "$pid"; do sleep 2; done; } \
		| nc -U "$EVENTS" 2>/dev/null | while IFS= read -r line; do
			case "$line" in
				*'"event"'*'"POWERDOWN"'*) guest_shutdown window & ;;
				*'"event"'*'"SHUTDOWN"'*) printf '%s\n' "$line" > "$RUN_DIR/shutdown-event" ;;
			esac
		done
}

# Ctrl-C, SIGTERM, a closed Terminal: the first asks the guest to shut
# down, the next quits QEMU at once.
SIGNALLED=0
on_signal() {
	if [ "$1" = HUP ]; then
		exec >/dev/null 2>&1   # the terminal is gone; echo would fail
	fi
	SIGNALLED=$((SIGNALLED + 1))
	if [ "$SIGNALLED" -ge 2 ] || [ -d "$RUN_DIR/shutdown-asked" ]; then
		echo "shutdown: quitting QEMU without a clean shutdown" 2>/dev/null || true
		qmp quit
	else
		guest_shutdown signal &
	fi
}

SHARE_LOOP_PID=""
EVENTS_LOOP_PID=""
CLIP_PID=""
cleanup() {
	# (all of it || true: under set -e, one failing command here -- a loop
	# that already ended -- would turn the exit status into 1)
	for p in "$SHARE_LOOP_PID" "$EVENTS_LOOP_PID" "$CLIP_PID"; do
		if [ -n "$p" ]; then kill "$p" 2>/dev/null || true; fi
	done
	if [ -n "$CLIP_PID" ]; then
		ssh -o ControlPath=/tmp/renku-arm64-clip.ctl -O exit baron@127.0.0.1 2>/dev/null || true
	fi
	# Also on Ctrl-C or a closed Terminal: a mount left pointing at a
	# server that is gone makes Finder hang on it.
	if [ "$SHARE" = "1" ]; then share_unmount; fi
	rm -rf "$RUN_DIR"
	return 0
}
# Set before QEMU starts: from then on, Ctrl-C must not just end this
# script and leave QEMU (in a group of its own) running unwatched.
trap cleanup EXIT
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP

# Emulation (TCG) boots several times slower, with longer quiet stretches
# on the serial console that are not the hang the watchdog looks for.
WATCHDOG_SCALE=1
[ "$ACCEL" = "tcg" ] && WATCHDOG_SCALE="${RENKU_TCG_WATCHDOG_SCALE:-4}"

PANIC_MARKER="/tmp/renku-arm64-panic.$$"
rm -f "$PANIC_MARKER"

QEMU_PID=""
for SMP_TRY in 4 2 1; do
	[ "$SMP_TRY" = "4" ] || echo "boot watchdog: retrying at -smp $SMP_TRY after a hung attempt (see AGENTS.md's QEMU gotchas)" >&2
	launch_qemu "$SMP_TRY"
	TRY_PID="$LAST_LAUNCH_PID"
	# Listening from the start: a window closed while the guest boots must
	# still turn into a shutdown request, not be lost.
	qmp_events_loop "$TRY_PID" &
	EVENTS_LOOP_PID=$!
	BUDGET=$((40 * WATCHDOG_SCALE))
	[ "$SMP_TRY" = "2" ] && BUDGET=$((60 * WATCHDOG_SCALE))
	[ "$SMP_TRY" = "1" ] && BUDGET=$((90 * WATCHDOG_SCALE))
	if boot_watchdog "$BUDGET" "$TRY_PID"; then
		echo "boot watchdog: hung at -smp $SMP_TRY, killing and falling back" >&2
		kill -9 "$TRY_PID" 2>/dev/null || true
		wait "$TRY_PID" 2>/dev/null || true
		kill "$EVENTS_LOOP_PID" 2>/dev/null || true
		continue
	fi
	QEMU_PID="$TRY_PID"
	break
done

if [ -z "$QEMU_PID" ]; then
	echo "RenkuOS did not boot cleanly even at -smp 1 -- this is the host-side QEMU/hvf issue documented in AGENTS.md, not something a retry here can work around" >&2
	exit 1
fi

panic_watchdog "$QEMU_PID" &
PANIC_WATCHDOG_PID=$!

if [ "$SHARE" = "1" ]; then
	share_mount_loop "$QEMU_PID" &
	SHARE_LOOP_PID=$!
fi

# A clean copy of the disk after the guest shut down by itself (see "Clean
# copies" above); after anything else, a pointer to the last one.
after_exit() {
	if [ "$SNAPSHOT" = "1" ] && grep -q '"guest": *true' "$RUN_DIR/shutdown-event" 2>/dev/null \
			&& [ -f "$BOOT_IMAGE" ]; then
		if clone_file "$BOOT_IMAGE" "$BOOT_IMAGE.clean"; then
			echo "snapshot: clean copy kept as $BOOT_IMAGE.clean (--restore boots it)"
		else
			echo "snapshot: no clean copy -- $(dirname "$BOOT_IMAGE") is not on a filesystem with clones (APFS)" >&2
		fi
	elif [ -f "$BOOT_IMAGE.clean" ]; then
		echo "QEMU ended without a clean shutdown of the guest. If RenkuOS does not boot properly next time, --restore brings back the clean copy of $(date -r "$BOOT_IMAGE.clean" '+%Y-%m-%d %H:%M')." >&2
	fi
}

# Exit 42 means panic_watchdog quit qemu itself after a guest kernel panic
# -- distinct from qemu's own exit status (0 for a clean guest shutdown,
# nonzero for qemu itself failing) so a caller
# can tell a corrupted disk apart from an ordinary exit.
finish() {
	kill "$PANIC_WATCHDOG_PID" 2>/dev/null || true
	wait "$PANIC_WATCHDOG_PID" 2>/dev/null || true
	# the event loop may still be writing what QMP said last
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		[ -f "$RUN_DIR/shutdown-event" ] && break
		sleep 0.2
	done
	after_exit
	if [ -f "$PANIC_MARKER" ]; then
		rm -f "$PANIC_MARKER"
		exit 42
	fi
	exit "$1"
}

# Waits for QEMU, through any number of traps: a signal interrupts `wait`
# (status > 128) while QEMU itself carries on shutting the guest down.
wait_qemu() {
	local status
	while true; do
		status=0
		wait "$QEMU_PID" 2>/dev/null || status=$?
		if [ "$status" -le 128 ] || ! alive "$QEMU_PID"; then
			if [ "$status" -gt 128 ]; then
				# interrupted, and QEMU ended meanwhile: its own status
				local again=0
				wait "$QEMU_PID" 2>/dev/null || again=$?
				[ "$again" != 127 ] && status="$again"
			fi
			return "$status"
		fi
	done
}

if [ "$CLIPBOARD" = "1" ]; then
	clipboard_sync_loop() {
		local key="${RENKU_SSH_KEY:-$HOME/.ssh/id_ed25519}"
		local ssh_opts=(-i "$key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no
		                 -o UserKnownHostsFile=/dev/null -o ControlMaster=auto
		                 -o ControlPath=/tmp/renku-arm64-clip.ctl -o ControlPersist=120
		                 -p "$SSH_PORT")
		local remote=baron@127.0.0.1
		local remote_bin=/boot/home/.renku-clipboard-cli
	
		local waited=0
		until ssh "${ssh_opts[@]}" -o ConnectTimeout=2 -o BatchMode=yes "$remote" true 2>/dev/null; do
			waited=$((waited + 2))
			if [ "$waited" -ge 120 ]; then
				echo "clipboard: guest sshd never came up after 120s -- giving up" >&2
				return 1
			fi
			sleep 2
		done
	
		scp -i "$key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -P "$SSH_PORT" \
			"$DIR/clipboard/clipboard-cli" "$remote:$remote_bin" 2>/dev/null
		ssh "${ssh_opts[@]}" "$remote" "chmod +x $remote_bin" 2>/dev/null
	
		local last_mac="" last_guest="" mac_now guest_now
		while true; do
			if mac_now="$(pbpaste 2>/dev/null)" && [ "$mac_now" != "$last_mac" ]; then
				printf '%s' "$mac_now" | ssh "${ssh_opts[@]}" "$remote" "$remote_bin set" 2>/dev/null
				last_mac="$mac_now"
				last_guest="$mac_now"
			fi
			if guest_now="$(ssh "${ssh_opts[@]}" "$remote" "$remote_bin get" 2>/dev/null)" \
			   && [ "$guest_now" != "$last_guest" ]; then
				printf '%s' "$guest_now" | pbcopy
				last_guest="$guest_now"
				last_mac="$guest_now"
			fi
			sleep 1
		done
	}
	

	clipboard_sync_loop &
	CLIP_PID=$!
	echo "clipboard: syncing with the Mac (ssh key: ${RENKU_SSH_KEY:-$HOME/.ssh/id_ed25519})"
fi

status=0
wait_qemu || status=$?
finish "$status"
