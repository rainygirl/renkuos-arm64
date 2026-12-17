#!/bin/bash
#
# Boots a live ISO headless through run-qemu-renku-arm64.sh and checks it
# comes up and goes down the way the launcher expects. Runs on macOS (hvf)
# and on Linux (KVM if usable, else TCG) -- the latter is what CI does.
#
#   tests/boot-smoke.sh path/to/renku-arm64-live.iso
#
# Checks:
#   - the guest boots: renku_webdavd answers on the forwarded port within
#     the time limit, and the serial log shows no panic;
#   - what the image is: one with the share keys (0047 as it is now) moves
#     the share off /RenkuOS/, one from before serves it there;
#   - shutting down: SIGTERM to the launcher, as Ctrl-C would. An image
#     with the keys must power itself off cleanly (QMP reports a guest
#     SHUTDOWN, which the launcher logs as "snapshot: ..."); an image from
#     before must be quit by the launcher instead, as it always was.
#
# Environment: BOOT_TIMEOUT (seconds, default 600), and anything
# run-qemu-renku-arm64.sh takes (RENKU_*), e.g. RENKU_TCG=1 to force
# emulation. Leaves its logs in $SMOKE_DIR (default: a new temporary
# directory, printed at the end).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/boot-smoke.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ -f "$ISO" ] || { echo "no such ISO: $ISO" >&2; exit 1; }
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
SMOKE_DIR="${SMOKE_DIR:-$(mktemp -d)}"
mkdir -p "$SMOKE_DIR"

# A free port of this machine's, none this test took already: one picked
# twice made the launcher refuse to start (soak run 49964285914, "Mac port
# ... is already the SSH or share port"). take_port VAR sets VAR to one.
PORTS_TAKEN=""
free_port() {
	python3 -I -c '
import socket, sys
taken = set(sys.argv[1].split())
while True:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = str(s.getsockname()[1])
    if port not in taken:
        print(port)
        break' "$PORTS_TAKEN"
}
take_port() {	# $1 = variable
	local port
	port="$(free_port)" || return 1
	PORTS_TAKEN="$PORTS_TAKEN $port"
	printf -v "$1" '%s' "$port"
}
take_port SHARE_PORT
take_port SSH_PORT

export RENKU_ISO="$ISO"
export RENKU_DISK="$SMOKE_DIR/vm.img"	# the live overlay goes next to it
export RENKU_QMP="$SMOKE_DIR/qmp.sock"
export RENKU_SERIAL="$SMOKE_DIR/serial.log"
export RENKU_SHARE=0 RENKU_SHARE_PORT="$SHARE_PORT" RENKU_SSH_PORT="$SSH_PORT"
# SIGTERM shuts the guest down here, not saves it (desktop-e2e.sh does that)
export RENKU_RESUME=0 RENKU_MAC_FOLDER=0
export RENKU_RES="${RENKU_RES:-1280x800}" RENKU_MEM="${RENKU_MEM:-4096}" RENKU_AUDIO=none
ARGS=(--live --headless)
[ "${RENKU_TCG:-0}" = "1" ] && ARGS+=(--tcg)

LOG="$SMOKE_DIR/launcher.log"
"$DIR/run-qemu-renku-arm64.sh" "${ARGS[@]}" >"$LOG" 2>&1 &
LAUNCHER=$!

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; }
pass() { echo "ok    $*"; }
finish() {
	if kill -0 "$LAUNCHER" 2>/dev/null; then
		kill -TERM "$LAUNCHER" 2>/dev/null; sleep 2; kill -TERM "$LAUNCHER" 2>/dev/null || true
		wait "$LAUNCHER" 2>/dev/null || true
	fi
	echo
	echo "--- launcher log ($LOG)"
	cat "$LOG"
	echo "--- serial log, last 40 lines ($RENKU_SERIAL)"
	tail -n 40 "$RENKU_SERIAL" 2>/dev/null || true
	echo
	[ "$FAILED" = 0 ] && echo "boot smoke test passed" || echo "boot smoke test FAILED"
	exit "$FAILED"
}
trap finish EXIT

# --- boot ------------------------------------------------------------------
start=$(date +%s)
up=0
while [ $(( $(date +%s) - start )) -lt "$BOOT_TIMEOUT" ]; do
	kill -0 "$LAUNCHER" 2>/dev/null || break
	if curl -fs -m 3 -X OPTIONS -D - -o /dev/null "http://127.0.0.1:$SHARE_PORT/" 2>/dev/null \
			| grep -qi '^DAV:'; then
		up=1
		break
	fi
	sleep 3
done
if [ "$up" = 1 ]; then
	pass "booted: renku_webdavd answered after $(( $(date +%s) - start ))s"
else
	fail "the guest did not come up within ${BOOT_TIMEOUT}s"
	exit 1
fi
if grep -qE 'PANIC:|^kdebug>' "$RENKU_SERIAL" 2>/dev/null; then
	fail "the serial log shows a panic"
else
	pass "no panic on the serial console"
fi

# --- which image -----------------------------------------------------------
# give the rest of the desktop a moment, as a person would
sleep "${SETTLE:-15}"
old="$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X PROPFIND -H 'Depth: 0' \
	"http://127.0.0.1:$SHARE_PORT/RenkuOS/" || true)"
case "$old" in
	404) KEYS=1; pass "the image has the share keys (/RenkuOS/ is not served)" ;;
	207) KEYS=0; pass "the image is from before the share keys (/RenkuOS/ is served)" ;;
	*)   KEYS=0; fail "unexpected answer for /RenkuOS/: $old" ;;
esac

# --- shut down -------------------------------------------------------------
kill -TERM "$LAUNCHER"
status=0
for _ in $(seq 1 120); do
	kill -0 "$LAUNCHER" 2>/dev/null || break
	sleep 1
done
if kill -0 "$LAUNCHER" 2>/dev/null; then
	fail "the launcher was still running 120s after SIGTERM"
	exit 1
fi
wait "$LAUNCHER" || status=$?

if [ "$KEYS" = 1 ]; then
	if grep -q '^snapshot: ' "$LOG"; then
		pass "SIGTERM shut the guest down cleanly (QMP: guest SHUTDOWN)"
	else
		fail "SIGTERM did not shut the guest down cleanly"
	fi
else
	if grep -q 'quitting QEMU without a clean shutdown' "$LOG"; then
		pass "an image without the shutdown request is quit by the launcher"
	else
		fail "the launcher did not quit QEMU for an image without the shutdown request"
	fi
fi
[ "$status" = 0 ] && pass "the launcher exited 0" || fail "the launcher exited $status"
if pgrep -f "qemu-system-aarch64.*$SMOKE_DIR/" >/dev/null 2>&1; then
	fail "QEMU is still running"
else
	pass "QEMU is gone"
fi
