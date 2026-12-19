#!/bin/bash
#
# Boots a live ISO on a Linux arm64 host in QEMU's own window (GTK), through
# run-qemu-renku-arm64.sh, and checks the Linux path ("Linux" in its header):
#
#   - KVM with the host's interrupt controller (gic-version=host) where
#     /dev/kvm is usable, TCG otherwise;
#   - QEMU's GTK window, full screen, its close button off; the guest at the
#     screen's size, which the launcher read from xrandr;
#   - the desktop comes up, and the screen shows it (a QMP screendump that
#     is not one colour);
#   - the clipboard goes both ways through tools/linux-clipboard.py and
#     xclip, on the X display the test runs on;
#   - SIGTERM shuts the guest down cleanly, and a clean copy is kept on a
#     filesystem without reflinks (ext4: a full copy); --restore boots it.
#
#   xvfb-run -a -s '-screen 0 1920x1080x24' tests/linux-window-e2e.sh path/to/renku-arm64-live.iso
#
# Opens a window on the X display it is given: only where that is wanted
# (CI, under Xvfb): set E2E_WINDOWS=1. The clipboard check uses that
# display's clipboard. Environment: BOOT_TIMEOUT (default 900), SSH_TIMEOUT
# (default 300), E2E_DIR, RENKU_*.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/linux-window-e2e.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ "$(uname -s)" = Linux ] || { echo "skip  the Linux host's window: Linux only"; exit 0; }
[ "${E2E_WINDOWS:-0}" = 1 ] || { echo "this opens a QEMU window and uses the X clipboard; E2E_WINDOWS=1 to run it" >&2; exit 2; }
[ -n "${DISPLAY:-}" ] || { echo "no X display (DISPLAY): run it under xvfb-run" >&2; exit 2; }
for c in xclip xrandr python3 ssh curl; do
	command -v "$c" >/dev/null || { echo "needs $c" >&2; exit 2; }
done
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
SSH_TIMEOUT="${SSH_TIMEOUT:-300}"
E2E_DIR="${E2E_DIR:-$(mktemp -d)}"
mkdir -p "$E2E_DIR"
SOCKS="$(mktemp -d /tmp/rlw.XXXXXX)"	# unix sockets want short paths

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
take_port CLIP_PORT
SHARE_KEY="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"

export RENKU_ISO="$ISO"
export RENKU_DISK="$E2E_DIR/vm.img"
export RENKU_QMP="$SOCKS/qmp" RENKU_SERIAL="$E2E_DIR/serial.log"
export RENKU_SHARE=0 RENKU_SHARE_PORT="$SHARE_PORT" RENKU_SSH_PORT="$SSH_PORT"
export RENKU_SHARE_KEY="$SHARE_KEY" RENKU_CLIPBOARD_PORT="$CLIP_PORT"
# the guest at the screen's size, as the launcher reads it: no RENKU_RES
unset RENKU_RES
export RENKU_RESUME=0 RENKU_PRINTERS=0 RENKU_TO_MAC=0 RENKU_MAC_FOLDER=0 RENKU_UPDATE=0
export RENKU_NOTIFY_CMD=/bin/true RENKU_REPORT_DIR="$E2E_DIR/reports" RENKU_AUDIO=none
ARGS=(--live)
[ "${RENKU_TCG:-0}" = 1 ] && ARGS+=(--tcg)
OVERLAY="$E2E_DIR/renku-arm64-live-overlay.qcow2"
SHARE="http://127.0.0.1:$SHARE_PORT/$SHARE_KEY/RenkuOS"

KEY="$E2E_DIR/id_ed25519"
rm -f "$KEY" "$KEY.pub"
ssh-keygen -q -t ed25519 -N '' -C renku-linux-e2e -f "$KEY"
guest() {
	local try rc
	for try in 1 2 3; do
		rc=0
		timeout "${GUEST_LIMIT:-180}" ssh -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -i "$KEY" \
			-o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
			-o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1 "$@" || rc=$?
		[ "$rc" = 255 ] || return "$rc"
		sleep 3
	done
	return "$rc"
}
section() { echo "--- $(date -u +%H:%M:%S) $*"; }
desktop_up() { local p; p="$(guest ps)" && grep -q /system/Tracker <<<"$p" && grep -q /system/Deskbar <<<"$p"; }
wait_for() {	# $1 = seconds, rest = command
	local limit="$1" start
	shift
	start=$(date +%s)
	while [ $(( $(date +%s) - start )) -lt "$limit" ]; do
		"$@" >/dev/null 2>&1 && return 0
		sleep 2
	done
	return 1
}

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; }
pass() { echo "ok    $*"; }
# shellcheck source=tests/ssh-login.sh
. "$DIR/tests/ssh-login.sh"

qmp() {	# $1 = command, $2 = screendump file
	python3 -I - "$RENKU_QMP" "$@" <<'PY'
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(30)
s.connect(sys.argv[1])
f = s.makefile("rw")
f.readline()
def send(obj):
    f.write(json.dumps(obj) + "\n"); f.flush()
    while True:
        reply = json.loads(f.readline())
        if "return" in reply or "error" in reply:
            return reply
send({"execute": "qmp_capabilities"})
args = {"filename": sys.argv[3]} if sys.argv[2] == "screendump" else {}
reply = send({"execute": sys.argv[2], "arguments": args})
if sys.argv[2].startswith("query-"):
    print(json.dumps(reply.get("return", reply)))
sys.exit(0 if "return" in reply else 1)
PY
}

# A PPM's size and how many colours it has (a few hundred rows sampled)
ppm_info() {	# $1 = file; prints "<w>x<h> <colours>"
	python3 -I - "$1" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
parts, pos = [], 0
while len(parts) < 4:
    while data[pos:pos + 1].isspace():
        pos += 1
    end = pos
    while not data[end:end + 1].isspace():
        end += 1
    parts.append(data[pos:end]); pos = end
pos += 1
w, h = int(parts[1]), int(parts[2])
pixels = data[pos:]
colours = set()
for y in range(0, h, max(1, h // 200)):
    row = pixels[y * w * 3:(y + 1) * w * 3]
    for x in range(0, w * 3, 12):
        colours.add(row[x:x + 3])
print("%dx%d %d" % (w, h, len(colours)))
PY
}

LAUNCHER=""
LOG=""
BOOT=0
start_guest() {	# extra launcher arguments
	BOOT=$((BOOT + 1))
	LOG="$E2E_DIR/launcher-$BOOT.log"
	"$DIR/run-qemu-renku-arm64.sh" "${ARGS[@]}" "$@" >"$LOG" 2>&1 &
	LAUNCHER=$!
	local start
	start=$(date +%s)
	while [ $(( $(date +%s) - start )) -lt "$BOOT_TIMEOUT" ]; do
		kill -0 "$LAUNCHER" 2>/dev/null || { fail "boot $BOOT: the launcher exited"; return 1; }
		if curl -fs -m 3 -X OPTIONS -D - -o /dev/null "http://127.0.0.1:$SHARE_PORT/" 2>/dev/null \
				| grep -qi '^DAV:'; then
			pass "boot $BOOT: up after $(( $(date +%s) - start ))s"
			return 0
		fi
		sleep 3
	done
	fail "boot $BOOT: the guest did not come up within ${BOOT_TIMEOUT}s"
	return 1
}
wait_launcher() {	# $1 = seconds
	local i
	for i in $(seq 1 "$1"); do kill -0 "$LAUNCHER" 2>/dev/null || break; sleep 1; done
	! kill -0 "$LAUNCHER" 2>/dev/null
}
shut_down() {	# SIGTERM, as Ctrl-C: the guest shuts down, the launcher ends
	local status=0
	kill -TERM "$LAUNCHER"
	if ! wait_launcher 180; then
		fail "boot $BOOT: the launcher was still running 180s after SIGTERM"
		return 1
	fi
	wait "$LAUNCHER" || status=$?
	[ "$status" = 0 ] && pass "boot $BOOT: SIGTERM ended the launcher, status 0" \
		|| fail "boot $BOOT: the launcher exited $status after SIGTERM"
	LAUNCHER=""
}

COMPLETED=0
finish() {
	if [ -n "$LAUNCHER" ] && kill -0 "$LAUNCHER" 2>/dev/null; then
		kill -TERM "$LAUNCHER" 2>/dev/null || true
		wait_launcher 120 || kill -KILL "$LAUNCHER" 2>/dev/null || true
	fi
	[ "$COMPLETED" = 1 ] || [ "$FAILED" = 1 ] || { echo "FAIL  the test stopped before its end"; FAILED=1; }
	echo
	for f in "$E2E_DIR"/launcher-*.log; do
		[ -f "$f" ] || continue
		echo "--- $f"
		cat "$f"
	done
	echo "--- serial log, last 40 lines"
	tail -n 40 "$RENKU_SERIAL" 2>/dev/null || true
	rm -rf "$SOCKS"
	echo
	echo "logs and pictures: $E2E_DIR"
	[ "$FAILED" = 0 ] && echo "linux window e2e test passed" || echo "linux window e2e test FAILED"
	exit "$FAILED"
}
trap finish EXIT

SCREEN="$(xrandr --current | sed -n 's/.*current \([0-9]*\) x \([0-9]*\),.*/\1x\2/p' | head -1)"
echo "      X screen: $SCREEN; $(qemu-system-aarch64 --version | head -1)"

section "first boot, in QEMU's window"
rm -f "$OVERLAY" "$OVERLAY.clean"
start_guest || exit 1
qemu_pid="$(pgrep -f "qemu-system-aarch64.*$RENKU_QMP" | head -1 || true)"
cmdline="$(tr '\0' ' ' < "/proc/$qemu_pid/cmdline" 2>/dev/null || true)"
# (GitHub's arm64 runners have no /dev/kvm: TCG there)
if [ -r /dev/kvm ] && [ -w /dev/kvm ] && [ "${RENKU_TCG:-0}" != 1 ]; then
	grep -q -- '-accel kvm' <<<"$cmdline" && grep -q 'gic-version=host' <<<"$cmdline" \
		&& pass "KVM, the host's GIC ($(grep -o 'gic-version=[a-z0-9]*' <<<"$cmdline"), -cpu host)" \
		|| fail "not KVM with gic-version=host: $cmdline"
else
	grep -q -- '-accel tcg' <<<"$cmdline" && grep -q '^accel:    emulation (TCG): ' "$LOG" \
		&& pass "TCG, and the launcher says why: $(sed -n 's/^accel:    emulation (TCG): //p' "$LOG" | head -1)" \
		|| fail "not TCG, or no reason given: $cmdline"
fi
grep -q -- '-display gtk,window-close=off,zoom-to-fit=on,grab-on-hover=off,full-screen=on' <<<"$cmdline" \
	&& pass "QEMU's GTK window, full screen, its close button off" \
	|| fail "not the GTK window the launcher should ask for: $(grep -o -- '-display [^ ]*' <<<"$cmdline")"
grep -q "^screen:   $SCREEN\$" "$LOG" && pass "the guest's screen is the X screen's size ($SCREEN, from xrandr)" \
	|| fail "the launcher did not take the X screen's size $SCREEN: $(grep '^screen:' "$LOG")"
# (said once the boot watchdog is done with the boot)
wait_for 120 grep -q '^clipboard: shared with this desktop (xclip)' "$LOG" && pass "the clipboard's host end runs (xclip)" \
	|| fail "no clipboard host end: $(grep -i clipboard "$LOG" | tr '\n' ' ')"

wait_for 300 put_key || { fail "the share does not take this run's key"; exit 1; }
ssh_login "$SSH_TIMEOUT" "ssh with a key put in through the share" 1 || { fail "ssh: no login"; exit 1; }
wait_for 300 desktop_up && pass "Tracker and Deskbar run" || { fail "no desktop"; exit 1; }
# (the Welcome window, 0118, closed: the screen below is the desktop's)
close_welcome 180 || echo "      no Welcome window within 180 s"

section "the screen"
sleep 5
qmp screendump "$E2E_DIR/screen.ppm" || true
info="$(ppm_info "$E2E_DIR/screen.ppm" 2>/dev/null || echo "none 0")"
colours="${info#* }"
[ "${colours:-0}" -gt 8 ] && pass "the screen shows the desktop (${info%% *}, $colours colours sampled)" \
	|| fail "the screen is blank or missing ($info)"
# full screen: the guest follows the window, which is the whole X screen
size_now() { qmp screendump "$E2E_DIR/size.ppm" && [ "$(ppm_info "$E2E_DIR/size.ppm" | cut -d' ' -f1)" = "$SCREEN" ]; }
wait_for 60 size_now && pass "RenkuOS's screen fills the window ($SCREEN)" \
	|| fail "RenkuOS's screen is $(ppm_info "$E2E_DIR/size.ppm" 2>/dev/null | cut -d' ' -f1), not the window's $SCREEN"

section "the clipboard"
if guest 'test -x /bin/renku_clipboard'; then
	host_text="from linux $$ $(date +%s)"
	printf '%s' "$host_text" | xclip -selection clipboard -i
	in_guest() { [ "$(guest 'renku_clipboard --paste' 2>/dev/null)" = "$host_text" ]; }
	wait_for 60 in_guest && pass "copied on the host, pasted in RenkuOS" \
		|| fail "the host's clipboard did not reach RenkuOS (it has: '$(guest 'renku_clipboard --paste' 2>/dev/null || true)')"
	renku_text="from renku $$ $(date +%s)"
	guest "printf '%s' '$renku_text' | renku_clipboard --copy" || true
	on_host() { [ "$(xclip -selection clipboard -o 2>/dev/null)" = "$renku_text" ]; }
	wait_for 60 on_host && pass "copied in RenkuOS, on the host's clipboard" \
		|| fail "RenkuOS's clipboard did not reach the host (it has: '$(xclip -selection clipboard -o 2>/dev/null || true)')"
	# what came from RenkuOS is not sent back to it as new
	sleep 4
	[ "$(guest 'renku_clipboard --paste' 2>/dev/null)" = "$renku_text" ] && pass "no echo" \
		|| fail "RenkuOS's clipboard changed after its own copy"
else
	echo "skip  the clipboard: this image has no renku_clipboard (0065)"
fi

section "shutting down, the clean copy, --restore"
shut_down || exit 1
grep -q '^snapshot: clean copy kept' "$LOG" && pass "a clean copy was kept after the clean shutdown" \
	|| fail "no clean copy: $(grep -i 'snapshot\|shutdown' "$LOG" | tr '\n' ' ')"
[ -f "$OVERLAY.clean" ] && qemu-img check -q "$OVERLAY.clean" \
	&& pass "the clean copy is a sound qcow2 ($(du -h "$OVERLAY.clean" | cut -f1))" \
	|| fail "the clean copy is missing or broken"
if pgrep -f "qemu-system-aarch64.*$RENKU_QMP" >/dev/null; then fail "QEMU still runs"; fi

start_guest --restore --headless || exit 1
grep -q '^restored: ' "$LOG" && pass "--restore put the clean copy back and booted it" \
	|| fail "--restore did not say it restored: $(head -5 "$LOG" | tr '\n' ' ')"
[ -f "$OVERLAY.before-restore" ] && pass "the overlay it replaced is kept aside" || fail "no .before-restore"
shut_down || exit 1

COMPLETED=1
