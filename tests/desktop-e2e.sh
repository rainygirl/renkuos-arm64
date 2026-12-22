#!/bin/bash
#
# Boots a live ISO headless through run-qemu-renku-arm64.sh, twice, and
# checks what a person would: that the desktop is on the screen, that the
# guest reaches the internet, that WebPositive opens, that the screen
# follows the size the host proposes, that QEMU's power button shuts the
# guest down, and that the home folder survives a new overlay (what a new
# ISO brings). Needs an image with arm64-patch 0047-0050; runs on macOS
# (hvf) and on Linux (KVM if usable, else TCG), as CI does.
#
#   tests/desktop-e2e.sh path/to/renku-arm64-live.iso
#
# First boot:
#   - SSH: a key of this test's own goes into ~/config/settings/ssh through
#     the guest's WebDAV share (the share key is this test's, through
#     RENKU_SHARE_KEY);
#   - the home folder is the "RenkuOS Home" volume (0048);
#   - with E2E_CXX_BIN (tests/cxx-exceptions.sh's program, linked by the
#     cross-compiler): C++ exceptions are caught;
#   - the desktop: Tracker and Deskbar run, and QMP screendump shows a
#     screen that is not blank (desktop.png in $E2E_DIR);
#   - the network: curl -sI https://example.com answers (E2E_NET=0 skips);
#   - WebPositive starts, and the screen changes (webpositive.png);
#   - the screen follows the host: a VNC client asks for another desktop
#     size, as a resized QEMU window does, and the guest switches to it
#     (0050);
#   - a port the launcher forwards for RENKU_FORWARD answers (renku_webdavd's,
#     through a second Mac port);
#   - an app installed with pkgman (rtemperature, from the RENKU Apps
#     repository) is on renku_apps' list in the home folder (0052; with
#     E2E_NET);
#   - printing (0057): the printer of the list the launcher offers is set
#     up, PDF on IPP and the default, from tests/cups-standin.py standing in
#     for the Mac's CUPS; with E2E_PRINT_BIN (a guest program that prints a
#     page to the default printer) the page reaches it as a PDF;
#   - files copied go both ways, for Tracker's Paste and the Finder's (0079);
#   - the camera (0111): CodyCam shows "Mac Camera", the launcher's test
#     pattern (RENKU_CAMERA=test, never a real camera), through the media
#     kit, and the camera is let go when CodyCam quits;
#   - the keymap and Korean input follow the Mac's input source, sent as
#     the dylib sends it (tests/input-source-peer.py; 0072);
#   - the Mac's languages and time zone (RENKU_MAC_LOCALE) taken where
#     nobody chose yet; RenkuOS's applications and icons on the Mac, --open
#     starting one, --mac-apps making the Mac's shortcuts (0074); a crash
#     (an undefined instruction) leaving its report on the Mac (0075);
#   - the Mac short of memory (RENKU_PRESSURE_FILE): the launcher takes what
#     RenkuOS can spare from its balloon statistics, RenkuOS keeps
#     answering, and it all comes back once the pressure is gone (0073);
#   - the first start (0118): the launcher says when the desktop is up,
#     and the Mac gets one notification that RenkuOS is ready; the Welcome
#     window waits for the restart renku_grow_boot asks for on a new
#     overlay (it comes up on the third boot below);
#   - the power button: QMP system_powerdown alone powers the guest off
#     (0049).
# A failed check leaves fail-<n>.txt (the guest's syslog and processes, the
# launcher's last lines) and fail-<n>.ppm (the screen) in $E2E_DIR.
# Second boot, from a new overlay (the old one deleted, as qemu-renkuos.sh
# does for a new ISO) and the same home disk:
#   - a file written in the first boot is still in the home folder, and the
#     SSH key with it;
#   - the app installed in the first boot is installed again (0052);
#   - no second notification that RenkuOS is ready, and the Welcome window
#     waits again (a new overlay, 0118);
#   - renku_grow_boot left BFS its setting on the boot volume (0046, 0108).
# Then a boot of that same overlay, after the session saved and picked up:
#   - /boot fills the overlay, the home folder is intact, and renku_grow_boot
#     has nothing more to do (and took its setting away);
#   - the Welcome window comes up, once, in the Mac's language (welcome.ppm),
#     and closes (0118); and on the boot after that it does not, but opens
#     when asked, in Korean too (welcome-ko.ppm).
# And a last one: the power button pressed right after the ssh login (under
# TCG before the desktop is up, the login's scripts running) powers the
# guest off (0109).
#
# An image from before 0048-0050 is skipped (exit 0) unless E2E_REQUIRE=1;
# the app checks are skipped for an image without 0052.
#
# Environment: BOOT_TIMEOUT (seconds, default 600), STEP_TIMEOUT (default
# 300), SSH_TIMEOUT (sshd's banner and a login, default STEP_TIMEOUT), E2E_NET, E2E_REQUIRE, and anything run-qemu-renku-arm64.sh takes (RENKU_*), e.g.
# RENKU_TCG=1. Logs and screenshots stay in $E2E_DIR (default: a new
# temporary directory, printed at the end).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/desktop-e2e.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ -f "$ISO" ] || { echo "no such ISO: $ISO" >&2; exit 1; }
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
STEP_TIMEOUT="${STEP_TIMEOUT:-300}"
E2E_DIR="${E2E_DIR:-$(mktemp -d)}"
mkdir -p "$E2E_DIR"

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
take_port VNC_PORT
take_port FORWARD_PORT
[ "$VNC_PORT" -gt 5900 ] || VNC_PORT=$((VNC_PORT + 5900))
SHARE_KEY="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"

export RENKU_ISO="$ISO"
export RENKU_DISK="$E2E_DIR/vm.img"	# the live overlay and home disk go next to it
export RENKU_QMP="$E2E_DIR/qmp.sock"
export RENKU_SERIAL="$E2E_DIR/serial.log"
# the kernel debugger's input, for a guest that stops answering (kdl-dump.py)
export RENKU_SERIAL_INPUT="$E2E_DIR/serial.sock"
export RENKU_SHARE=0 RENKU_SHARE_PORT="$SHARE_PORT" RENKU_SSH_PORT="$SSH_PORT"
export RENKU_SHARE_KEY="$SHARE_KEY" RENKU_VNC="127.0.0.1:$((VNC_PORT - 5900))"
export RENKU_RES="${RENKU_RES:-1280x800}" RENKU_MEM="${RENKU_MEM:-4096}" RENKU_AUDIO=none
export RENKU_REPORT_DIR="$E2E_DIR/reports"
export RENKU_FORWARD="$FORWARD_PORT:2280"
# renku_scroll's port, forwarded as for the dylib (a test reaches it from
# 10.0.2.2, as the dylib does: see the trackpad check)
take_port SCROLL_TEST_PORT
export RENKU_SCROLL_PORT="$SCROLL_TEST_PORT"
# The clipboard (0065): on a Mac through the dylib, onto a pasteboard of the
# test's own, never the Mac's; elsewhere tests/clipboard-peer.py stands in
# for the dylib, through a port forwarded here
CLIP_BOARD="renku-e2e-$$"
take_port CLIP_PEER_PORT
if [ "$(uname -s)" = Darwin ]; then
	export RENKU_CLIPBOARD_PASTEBOARD="$CLIP_BOARD" RENKU_CLIPBOARD_PORT="$CLIP_PEER_PORT"
	export RENKU_CLIPBOARD_DIR="$E2E_DIR/clipboard-files"	# the files RenkuOS copies (0079)
	# the Mac's own input source stays out of it: the test sends its own
	export RENKU_INPUT_SOURCE=0
else
	RENKU_FORWARD="$RENKU_FORWARD,$CLIP_PEER_PORT:2285"
fi
# The camera (0111): the launcher's test pattern, never a camera of the
# machine's own -- unless E2E_CAMERA=mac, run by hand on a Mac with a camera
# by someone who allows it: macOS asks once, and the camera's light comes on
# while CodyCam runs. Its pictures stay in E2E_DIR (camera.ppm), the
# person's own: nothing here sends them anywhere.
E2E_CAMERA="${E2E_CAMERA:-test}"
case "$E2E_CAMERA" in
	test) export RENKU_CAMERA=test ;;
	mac) [ "$(uname -s)" = Darwin ] || { echo "E2E_CAMERA=mac: a Mac's camera, on a Mac" >&2; exit 2; }
		export RENKU_CAMERA=1 ;;
	*) echo "E2E_CAMERA is test or mac, not $E2E_CAMERA" >&2; exit 2 ;;
esac
# The Mac's languages and time zone, as the test gives them (0074), and
# where the Mac's crash reports and shortcuts go (0075, 0074)
export RENKU_MAC_LOCALE="languages=en_GB,en;conventions=en_GB;timezone=Asia/Seoul"
export RENKU_MAC_APPS_DIR="$E2E_DIR/Applications"
# The Mac's memory pressure, as the test sets it (0073)
export RENKU_PRESSURE_FILE="$E2E_DIR/pressure" RENKU_PRESSURE_DELAY=5 RENKU_PRESSURE_INTERVAL=2
echo 1 > "$RENKU_PRESSURE_FILE"

# The Mac's CUPS, stood in for, and one printer to offer (0057)
export RENKU_CUPS_SOCKET="$E2E_DIR/cups.sock" RENKU_PRINTERS_LIST="$E2E_DIR/printers"
printf '# renku printers\ne2e_queue\tE2E Printer\t1\n' > "$RENKU_PRINTERS_LIST"
python3 -I "$DIR/tests/cups-standin.py" "$RENKU_CUPS_SOCKET" "$E2E_DIR" &
CUPS_STANDIN=$!
# Files from the guest's "To Mac" folder, and notifications, land here
# instead of in ~/Downloads and Notification Center (0058)
export RENKU_TO_MAC_DIR="$E2E_DIR/to-mac" RENKU_NOTIFY_CMD="$E2E_DIR/notify.sh"
mkdir -p "$RENKU_TO_MAC_DIR"
printf '#!/bin/sh\nprintf "%%s|%%s|%%s\\n" "$1" "$2" "$3" >> "%s/notifications"\n' "$E2E_DIR" > "$RENKU_NOTIFY_CMD"
chmod +x "$RENKU_NOTIFY_CMD"
# The Mac folder RenkuOS gets as /Mac (0064), not ~/RenkuOS: a space in its
# path, and a name macOS keeps decomposed (NFD Hangul)
export RENKU_MAC_FOLDER="$E2E_DIR/mac folder"
mkdir -p "$RENKU_MAC_FOLDER"
printf 'from the mac\n' > "$RENKU_MAC_FOLDER/e2e-from-mac.txt"
printf 'hangul\n' > "$RENKU_MAC_FOLDER/$(printf '\341\204\222\341\205\241\341\206\253').txt"
# One more folder, over virtio-9p (0119): /host9p in RenkuOS. A name kept
# decomposed, modes and a modification time of the host's, and a file
# larger than many 9P messages.
export RENKU_9P_FOLDER="$E2E_DIR/host9p"
mkdir -p "$RENKU_9P_FOLDER"
printf 'from the host\n' > "$RENKU_9P_FOLDER/e2e-9p.txt"
printf 'hangul\n' > "$RENKU_9P_FOLDER/$(printf '\341\204\222\341\205\241\341\206\253').txt"
chmod 640 "$RENKU_9P_FOLDER/e2e-9p.txt"
touch -t 202001020304.05 "$RENKU_9P_FOLDER/e2e-9p.txt"
head -c 40000000 /dev/urandom > "$RENKU_9P_FOLDER/e2e-9p-big.bin"
ARGS=(--live --headless)
[ "${RENKU_TCG:-0}" = "1" ] && ARGS+=(--tcg)
OVERLAY="$E2E_DIR/renku-arm64-live-overlay.qcow2"
SHARE="http://127.0.0.1:$SHARE_PORT/$SHARE_KEY/RenkuOS"

KEY="$E2E_DIR/id_ed25519"
rm -f "$KEY" "$KEY.pub"
ssh-keygen -q -t ed25519 -N '' -C renku-e2e -f "$KEY"
# A failed connection (ssh's own 255: refused, or "timed out during banner
# exchange" on a runner short of CPU) is tried again, twice: what failed was
# getting there, not the command (tools/ci-flaky.py counted those).
guest() {
	local try rc
	for try in 1 2 3; do
		rc=0
		ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
			-o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
			-o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1 "$@" || rc=$?
		[ "$rc" = 255 ] && [ -z "${GUEST_NO_RETRY:-}" ] || return "$rc"
		sleep 3
	done
	return "$rc"
}

desktop_up() { local p; p="$(guest ps)" && grep -q /system/Tracker <<<"$p" && grep -q /system/Deskbar <<<"$p"; }
webpositive_up() { guest ps | grep -q WebPositive; }
launcher_gone() { ! kill -0 "$LAUNCHER" 2>/dev/null; }
plain() { tr -d '\033' | sed 's/\[[0-9;]*m//g'; }	# no terminal colours

FAILED=0
FAILS=0
# What the guest was doing when a check failed, next to the logs CI keeps:
# fail-<n>.txt (the check, the guest's syslog, its processes, the
# launcher's last lines) and fail-<n>.ppm (its screen). The guest may be the
# trouble: each part gives up quickly. tools/ci-flaky.py counts the FAIL lines.
diagnose() {	# $1 = the check
	local n="$FAILS" out="$E2E_DIR/fail-$FAILS.txt"
	{
		echo "check:    $1"
		echo "time:     $(date -u +%FT%TZ) (boot ${BOOT:-?})"
		echo "--- guest syslog (last 150 lines)"
		ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
			-o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
			-o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1 \
			'tail -n 150 /var/log/syslog; echo "--- guest processes"; ps; echo "--- guest memory"; sysinfo -mem 2>/dev/null' \
			2>&1 || echo "(no answer over SSH)"
		echo "--- launcher (last 40 lines)"
		tail -n 40 "${LOG:-/dev/null}" 2>/dev/null | plain
	} > "$out" 2>&1
	[ -S "${RENKU_QMP:-}" ] && qmp screendump "$E2E_DIR/fail-$n.ppm" >/dev/null 2>&1 || true
	echo "      (what the guest was doing: $(basename "$out"))"
	# (the launcher starts the serial log afresh each boot)
	cp "$RENKU_SERIAL" "$E2E_DIR/fail-$n-serial.log" 2>/dev/null || true
	# a guest that answers nothing: where its CPUs are, what its threads
	# wait on -- and the end of this test: what comes after would only
	# resume the stuck session the launcher saves
	if grep -q '(no answer over SSH)' "$out" 2>/dev/null; then
		guest_stuck "fail-$n"
		exit 1
	fi
}
guest_stuck() {	# $1 = file name prefix
	cpu_samples "$E2E_DIR/$1-cpus.txt"
	[ "${E2E_KDL:-1}" = 1 ] && [ -S "${RENKU_QMP:-}" ] || return 0
	python3 -I "$DIR/tests/kdl-dump.py" "$RENKU_QMP" "$RENKU_SERIAL" \
		"$E2E_DIR/$1-kdl.log" 2>&1 | sed 's/^/      /' || true
}
# Every vCPU's registers, a few times over: PCs that stay put in one place
# are a spin, the idle loop on all of them a deadlock of sleeping threads
# (Build ISO run 49781374534: a guest that stopped answering on its first
# boot, with nothing on the serial console). Symbols: the kernel-symbols
# artifact of the run that built the ISO.
cpu_samples() {	# $1 = file
	[ -S "${RENKU_QMP:-}" ] || return 0
	local i
	for i in 1 2 3 4 5; do
		echo "=== sample $i, $(date -u +%T)"
		qmp_json human-monitor-command '{"command-line": "info registers -a"}' 2>&1 \
			| python3 -I -c 'import json, sys; print(json.load(sys.stdin))' 2>&1
		sleep 2
	done > "$1" 2>&1 || true
	echo "      (its CPUs, sampled: $(basename "$1"))"
}
fail() { echo "FAIL  $*"; FAILED=1; FAILS=$((FAILS + 1)); diagnose "$*" || true; }
pass() { echo "ok    $*"; }

LAUNCHER=""
BOOT=0
start_guest() {
	BOOT=$((BOOT + 1))
	LOG="$E2E_DIR/launcher-$BOOT.log"
	RENKU_SHUTDOWN_REQUEST="${RENKU_SHUTDOWN_REQUEST:-1}" \
		"$DIR/run-qemu-renku-arm64.sh" "${ARGS[@]}" >"$LOG" 2>&1 &
	LAUNCHER=$!
	local start up=0
	start=$(date +%s)
	[ "$BOOT" = 1 ] && FIRST_START=$start
	while [ $(( $(date +%s) - start )) -lt "$BOOT_TIMEOUT" ]; do
		kill -0 "$LAUNCHER" 2>/dev/null || break
		if curl -fs -m 3 -X OPTIONS -D - -o /dev/null "http://127.0.0.1:$SHARE_PORT/" 2>/dev/null \
				| grep -qi '^DAV:'; then
			up=1
			break
		fi
		sleep 3
	done
	if [ "$up" != 1 ]; then
		if kill -0 "$LAUNCHER" 2>/dev/null; then
			fail "boot $BOOT: the guest did not come up within ${BOOT_TIMEOUT}s"
		else
			wait "$LAUNCHER"; local status=$?
			fail "boot $BOOT: the launcher exited ($status) before the guest came up"
		fi
		return 1
	fi
	pass "boot $BOOT: up after $(( $(date +%s) - start ))s"
}

stop_guest() {	# the launcher's own way (SIGTERM, as Ctrl-C), if it still runs
	[ -n "$LAUNCHER" ] || return 0
	if kill -0 "$LAUNCHER" 2>/dev/null; then
		kill -TERM "$LAUNCHER" 2>/dev/null || true
		local i
		for i in $(seq 1 90); do kill -0 "$LAUNCHER" 2>/dev/null || break; sleep 1; done
		kill -TERM "$LAUNCHER" 2>/dev/null || true
	fi
	wait "$LAUNCHER" 2>/dev/null || true
	LAUNCHER=""
}

COMPLETED=0
finish() {
	stop_guest
	write_metrics 2>/dev/null || true
	# a check that ended the script (set -e) is no pass
	[ "$COMPLETED" = 1 ] || [ "$FAILED" = 1 ] || { echo "FAIL  the test stopped before its end"; FAILED=1; }
	kill "$CUPS_STANDIN" 2>/dev/null || true
	echo
	for f in "$E2E_DIR"/launcher-*.log; do
		[ -f "$f" ] || continue
		echo "--- $f"
		cat "$f"
	done
	echo "--- serial log, last 40 lines ($RENKU_SERIAL)"
	tail -n 40 "$RENKU_SERIAL" 2>/dev/null || true
	echo
	echo "logs and screenshots: $E2E_DIR"
	[ "$FAILED" = 0 ] && echo "desktop e2e test passed" || echo "desktop e2e test FAILED"
	exit "$FAILED"
}
trap finish EXIT

# QMP: one command; screendump also takes a file name.
qmp() {	# $1 = command, $2 = screendump file
	python3 -I - "$RENKU_QMP" "$@" <<'PY'
import json, socket, sys
path, command = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX)
s.settimeout(30)
s.connect(path)
f = s.makefile("rw")
f.readline()
def send(obj):
    f.write(json.dumps(obj) + "\n"); f.flush()
    while True:
        reply = json.loads(f.readline())
        if "return" in reply or "error" in reply:
            return reply
send({"execute": "qmp_capabilities"})
args = {"filename": sys.argv[3]} if command == "screendump" else {}
reply = send({"execute": command, "arguments": args})
sys.exit(0 if "return" in reply else 1)
PY
}

# QMP: one command with JSON arguments; prints what it returns, as JSON.
qmp_json() {	# $1 = command, $2 = arguments
	local arguments="${2:-}"
	[ -n "$arguments" ] || arguments='{}'
	python3 -I - "$RENKU_QMP" "$1" "$arguments" <<'PY'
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
reply = send({"execute": sys.argv[2], "arguments": json.loads(sys.argv[3])})
print(json.dumps(reply.get("return")))
sys.exit(0 if "return" in reply else 1)
PY
}

# Size and a rough "is anything drawn" for a screendump (PPM, P6).
screen_info() {	# $1 = .ppm -> "W H COLOURS"
	python3 -I - "$1" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
fields, pos = [], 0
while len(fields) < 4:
    while data[pos:pos+1].isspace():
        pos += 1
    if data[pos:pos+1] == b"#":
        pos = data.index(b"\n", pos)
        continue
    end = pos
    while not data[end:end+1].isspace():
        end += 1
    fields.append(data[pos:end]); pos = end
pos += 1
w, h = int(fields[1]), int(fields[2])
pixels = data[pos:pos + w * h * 3]
colours = set(pixels[i:i+3] for i in range(0, len(pixels), 3 * 97))
print(w, h, len(colours))
PY
}

screenshot() {	# $1 = name -> $E2E_DIR/$1.ppm, prints screen_info
	rm -f "$E2E_DIR/$1.ppm"
	qmp screendump "$E2E_DIR/$1.ppm" >/dev/null 2>&1 || return 1
	for _ in 1 2 3 4 5; do [ -s "$E2E_DIR/$1.ppm" ] && break; sleep 1; done
	screen_info "$E2E_DIR/$1.ppm"
}

wait_for() {	# $1 = seconds, rest = command; true once the command is
	local limit="$1" start
	shift
	start=$(date +%s)
	while [ $(( $(date +%s) - start )) -lt "$limit" ]; do
		"$@" >/dev/null 2>&1 && return 0
		sleep 3
	done
	return 1
}

# A VNC client that asks for a desktop size (RFB SetDesktopSize), the way
# QEMU's cocoa window passes its new size on.
vnc_resize() {	# $1 = width, $2 = height
	python3 -I - "$VNC_PORT" "$1" "$2" <<'PY'
import socket, struct, sys, time
port, w, h = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
s = socket.create_connection(("127.0.0.1", port), timeout=20)
def recv(n):
    b = b""
    while len(b) < n:
        chunk = s.recv(n - len(b))
        if not chunk:
            raise SystemExit("vnc: closed")
        b += chunk
    return b
recv(12); s.sendall(b"RFB 003.008\n")
types = recv(recv(1)[0])
if 1 not in types:
    raise SystemExit("vnc: needs no authentication")
s.sendall(b"\x01")
if struct.unpack(">I", recv(4))[0] != 0:
    raise SystemExit("vnc: refused")
s.sendall(b"\x01")
recv(20); recv(struct.unpack(">I", recv(4))[0])
# SetEncodings: raw, DesktopSize, ExtendedDesktopSize
encodings = [0, -223, -308]
s.sendall(struct.pack(">BBH", 2, 0, len(encodings)) + b"".join(struct.pack(">i", e) for e in encodings))
s.sendall(struct.pack(">BBHHBB", 251, 0, w, h, 1, 0) + struct.pack(">IHHHHI", 0, 0, 0, w, h, 0))
time.sleep(2)
s.close()
PY
}

# The numbers the trend follows (.github/workflows/build.yml, tools/trend.py):
# written at the end, whatever passed
FIRST_START=0 METRIC_LOGIN="" METRIC_DESKTOP="" METRIC_MEMORY=""
write_metrics() {
	python3 -I - "$E2E_DIR/metrics.json" "$E2E_DIR/perf.json" "$METRIC_LOGIN" "$METRIC_DESKTOP" "$METRIC_MEMORY" <<'PY'
import json, os, sys
out, perf, *values = sys.argv[1:]
names = ("login_seconds", "desktop_seconds", "memory_used_mb")
metrics = {n: int(v) for n, v in zip(names, values) if v.isdigit()}
if os.path.exists(perf):	# tests/perf-bench.sh's
    try:
        metrics.update(json.load(open(perf)))
    except ValueError:
        pass
json.dump(metrics, open(out, "w"))
PY
}

# A screenshot compared with tests/baselines/<name>.png, past the parts that
# change by themselves (the clock); a missing baseline is recorded, for
# copying into tests/baselines/ (E2E_DIR/<name>.png)
screen_compare() {	# $1 = name
	local out
	if ! screenshot "$1" >/dev/null; then
		fail "no screenshot for the $1 comparison"
		return
	fi
	if out="$(python3 -I "$DIR/tests/screen-compare.py" "$E2E_DIR/$1.ppm" \
			"$DIR/tests/baselines/$1.png" "$E2E_DIR/$1" 2>&1)"; then
		pass "the screen ($1) looks as it did: $out"
	elif [ $? = 2 ]; then
		echo "note  $1: $out"
	else
		fail "the screen ($1) changed: $out (the difference: $1-diff.png, the screen: $1.png)"
	fi
}

# --- first boot -------------------------------------------------------------
rm -f "$OVERLAY" "$OVERLAY.clean"
# the power button alone, below: the launcher must not also ask renku_webdavd
RENKU_SHUTDOWN_REQUEST=0 start_guest || exit 1

# An image from before 0048-0050 has none of what follows: CI tries the
# latest release, which may be one. E2E_REQUIRE=1 (the ISO just built)
# fails instead.
skip_old_image() {
	if [ "${E2E_REQUIRE:-0}" = "1" ]; then
		fail "$1"
	else
		echo "skip  $1 -- an image from before arm64-patch 0048-0050; nothing to test"
	fi
	COMPLETED=1
	exit "$FAILED"
}
# The same for one check of something newer: the rest still runs.
skip_check() {
	if [ "${E2E_REQUIRE:-0}" = "1" ]; then
		fail "$1"
	else
		echo "skip  $1 -- an image from before it"
	fi
}

# SSH, with this test's key, through the share: put_key, ssh_login and the
# rest are in tests/ssh-login.sh, shared with the window test.
SSH_TIMEOUT="${SSH_TIMEOUT:-$STEP_TIMEOUT}"
ssh_diagnose_more() {
	echo "      QEMU: $(qmp_json query-status 2>&1 | head -c 200)"
	screenshot ssh-failed >/dev/null 2>&1 || true
	# (a guest that answers nothing: the failure's own diagnosis looks
	# into it, see guest_stuck)
}
# shellcheck source=tests/ssh-login.sh
. "$DIR/tests/ssh-login.sh"

if ! wait_for 60 put_key; then
	skip_old_image "the share does not take this run's key (HTTP $(curl -s -m 10 -o /dev/null \
		-w '%{http_code}' -T "$KEY.pub" "$SHARE/$AUTH_KEYS"))"
fi
key_on_share || echo "      the share took the key, but does not give it back yet"
if ! ssh_login "$SSH_TIMEOUT" "ssh with a key put in through the share" 1; then
	fail "ssh: no login with the key put in through the share within ${SSH_TIMEOUT}s"
	exit 1
fi
guest 'test -x /bin/renku_resize' || skip_old_image "no /bin/renku_resize in the image"
METRIC_LOGIN=$(( $(date +%s) - FIRST_START ))
# when Tracker and Deskbar run, counted from the first start (checked again
# below; this is only the time, for the trend, see metric())
wait_for "$STEP_TIMEOUT" desktop_up && METRIC_DESKTOP=$(( $(date +%s) - FIRST_START ))

if guest 'df' | plain | grep -A1 '^/boot/home ' | grep -q bfs \
		&& guest 'cat /boot/home/config/settings/renku_home_image' >/dev/null 2>&1; then
	pass "the home folder is the RenkuOS Home volume"
else
	fail "the home folder is not on a volume of its own"
fi

# C++ exceptions in a program the cross-compiler linked as ports outside
# Haiku's build do (tests/cxx-exceptions.sh): one with an unwinder of its
# own aborted on its first throw. timeout: an abort waits for debug_server.
if [ -n "${E2E_CXX_BIN:-}" ] && [ -f "$E2E_CXX_BIN" ]; then
	curl -fs -m 30 -T "$E2E_CXX_BIN" "$SHARE/cxx-exceptions" >/dev/null || true
	cxx="$(guest 'chmod +x ~/cxx-exceptions && timeout -s KILL 60 ~/cxx-exceptions 2>&1' 2>&1 || true)"
	if [ "$cxx" = "cxx-exceptions: ok" ]; then
		pass "C++ exceptions are caught in a program the cross-compiler linked"
	else
		fail "C++ exceptions in a program the cross-compiler linked: $(printf '%s' "$cxx" | tr '\n' ' ' | head -c 300)"
	fi
fi

if wait_for "$STEP_TIMEOUT" desktop_up; then
	pass "Tracker and Deskbar run"
else
	fail "no Tracker and Deskbar after ${STEP_TIMEOUT}s"
fi

# The first start (0118): the launcher's "desktop:" line and one
# notification that RenkuOS is ready. The Welcome window comes up once for
# the home disk, on a desktop renku_grow_boot asks no restart on (check_welcome,
# on every boot below)
welcome_count() { guest 'ps' 2>/dev/null | grep -c '/system/apps/Welcome' || true; }
desktop_said() { grep -q '^desktop:' "$LOG"; }
ready_notes() { grep -c '^RenkuOS is ready|' "$E2E_DIR/notifications" 2>/dev/null || true; }
WELCOME_TESTED=0
WELCOME_SEEN=0
check_welcome() {	# $1 = which boot
	[ "$WELCOME_TESTED" = 1 ] || return 0
	if ! wait_for "$STEP_TIMEOUT" desktop_said; then
		fail "$1: the launcher never said the desktop is up"
		return 0
	fi
	local i decided="" title count
	if [ "$WELCOME_SEEN" = 1 ]; then
		# the desktop's jobs started (renku_mac answered), and a while
		# more: Welcome would have shown itself by then
		sleep 30
		if [ "$(welcome_count)" = 0 ]; then
			pass "$1: no Welcome window, it was shown on an earlier boot"
		else
			fail "$1: Welcome runs again ($(welcome_count))"
		fi
		return 0
	fi
	for i in $(seq 1 60); do
		if welcome_shown; then decided=shown; break; fi
		if grow_restart_pending; then decided=restart; break; fi
		sleep 2
	done
	case "$decided" in
		restart)
			sleep 10
			if [ "$(welcome_count)" = 0 ] && ! welcome_shown; then
				pass "$1: Welcome waits for the restart renku_grow_boot asks for"
			else
				fail "$1: Welcome came up under renku_grow_boot's restart alert"
			fi ;;
		shown)
			WELCOME_SEEN=1
			title="$(guest 'hey application/x-vnd.Renku-Welcome get Title of Window 0' 2>/dev/null \
				| sed -n 's/.*"result" (B_STRING_TYPE) : "\(.*\)"$/\1/p')"
			count="$(welcome_count)"
			if [ "$title" = Welcome ] && [ "$count" = 1 ]; then
				pass "$1: the Welcome window is up (\"$title\", one of it)"
			else
				fail "$1: the Welcome window: title \"$title\", $count running"
			fi
			sleep 2
			screenshot welcome >/dev/null || true
			guest 'hey application/x-vnd.Renku-Welcome quit' >/dev/null 2>&1 || true
			gone() { [ "$(welcome_count)" = 0 ]; }
			wait_for 30 gone && pass "$1: the Welcome window closes" || fail "$1: Welcome still runs after quit" ;;
		*)
			fail "$1: no Welcome window, and no restart asked for, within 120s" ;;
	esac
}
if guest 'test -x /system/apps/Welcome'; then
	WELCOME_TESTED=1
	if wait_for 60 desktop_said; then
		pass "the launcher says the desktop is up ($(grep -m1 '^desktop:' "$LOG" | sed 's/^desktop: *//'))"
	else
		fail "the launcher never said the desktop is up"
	fi
	notes_one() { [ "$(ready_notes)" = 1 ]; }
	if wait_for 30 notes_one; then
		pass "the Mac got one notification that RenkuOS is ready ($(grep -m1 '^RenkuOS is ready|' "$E2E_DIR/notifications" | cut -d'|' -f2))"
	else
		fail "notifications that RenkuOS is ready: $(ready_notes)"
	fi
	check_welcome "boot 1"
else
	skip_check "no Welcome in the image (0118)"
fi
sleep 5
read -r W H COLOURS < <(screenshot desktop || echo "0 0 0")
if [ "$COLOURS" -ge 8 ]; then
	pass "the screen shows a desktop (${W}x${H}, $COLOURS colours sampled)"
else
	fail "the screen looks blank (${W}x${H}, $COLOURS colours sampled)"
fi

# The memory the guest uses with the desktop up and nothing else opened yet,
# for the trend (see metric())
METRIC_MEMORY="$(guest 'sysinfo -mem' 2>/dev/null | python3 -I -c '
import re, sys
m = re.search(r"used/max\s+(\d+)\s*/\s*\d+", sys.stdin.read())
if m:
    print(int(m.group(1)) // 1048576)
' 2>/dev/null || true)"

# Disks, the network and drawing, for the trend too (tests/perf-bench.sh):
# before anything else opens, so nothing else competes. E2E_PERF=0 skips it.
if [ "${E2E_PERF:-1}" = 1 ]; then
	# shellcheck source=tests/perf-bench.sh
	( . "$DIR/tests/perf-bench.sh" "$E2E_DIR/perf.json" ) || echo "      perf-bench did not finish"
fi

# The desktop as it looked when it was right (tests/baselines/, see
# tests/screen-compare.py): light, then dark. Only with E2E_SCREENS=1 (the
# ISO just built): an earlier image is compared with nothing of its time.
if [ "${E2E_SCREENS:-0}" = 1 ]; then
	screen_compare desktop-light
	if guest 'screenmode --dark-mode on' >/dev/null 2>&1; then
		sleep 3
		screen_compare desktop-dark
		guest 'screenmode --dark-mode off' >/dev/null 2>&1 || true
		sleep 2
	else
		fail "the dark desktop: screenmode --dark-mode on failed (0090)"
	fi
fi

if [ "${E2E_NET:-1}" = "1" ]; then
	if guest 'curl -sI -m 30 https://example.com' 2>/dev/null | head -1 | grep -q ' 200'; then
		pass "the guest reaches https://example.com"
	else
		fail "no HTTPS from the guest"
	fi
fi

if curl -fs -m 10 -X OPTIONS -D - -o /dev/null "http://127.0.0.1:$FORWARD_PORT/" 2>/dev/null \
		| grep -qi '^DAV:'; then
	pass "RENKU_FORWARD: Mac port $FORWARD_PORT reaches the guest's port 2280"
else
	fail "RENKU_FORWARD: nothing answers on Mac port $FORWARD_PORT"
fi

# an app installed now is on the list renku_apps keeps in the home folder
TEST_APP=rtemperature
APPS_TESTED=0
if [ "${E2E_NET:-1}" = "1" ] && guest 'test -x /bin/renku_apps'; then
	APPS_TESTED=1
	if guest "pkgman install -y $TEST_APP" >"$E2E_DIR/pkgman.log" 2>&1; then
		on_list() { guest 'cat /boot/home/config/settings/renku/apps' 2>/dev/null | grep -qx "$TEST_APP"; }
		if wait_for 90 on_list; then
			pass "$TEST_APP installed with pkgman is on renku_apps' list"
		else
			fail "$TEST_APP is installed but not on ~/config/settings/renku/apps"
		fi
	else
		fail "pkgman install $TEST_APP failed (pkgman.log)"
	fi
elif [ "${E2E_NET:-1}" = "1" ]; then
	echo "skip  no /bin/renku_apps in the image (arm64-patch 0052)"
fi

guest '(/system/apps/WebPositive about:blank >/dev/null 2>&1 &)' || true
if wait_for "$STEP_TIMEOUT" webpositive_up; then
	sleep 15
	read -r _ _ COLOURS2 < <(screenshot webpositive || echo "0 0 0")
	if ! cmp -s "$E2E_DIR/desktop.ppm" "$E2E_DIR/webpositive.ppm"; then
		pass "WebPositive runs and the screen changed ($COLOURS2 colours sampled)"
	else
		fail "WebPositive runs but the screen did not change"
	fi
	guest 'hey WebPositive quit' >/dev/null 2>&1 || guest 'kill WebPositive' >/dev/null 2>&1 || true
else
	fail "WebPositive did not start within ${STEP_TIMEOUT}s"
fi

# the screen follows the host's proposed size
vnc_resize 1024 768 || true
resized() { read -r w h _ < <(screenshot resized || echo "0 0 0"); [ "$w" = 1024 ] && [ "$h" = 768 ]; }
if wait_for 60 resized; then
	pass "the screen followed the proposed size (1024x768)"
else
	read -r w h _ < <(screenshot resized || echo "0 0 0")
	fail "the screen stayed ${w}x${h} after a 1024x768 proposal"
fi

# HarfBuzz for FreeType (0053): app_server has it loaded
if guest 'ls /boot/system/packages' 2>/dev/null | grep -q '^harfbuzz-'; then
	if guest 'listimage app_server' 2>/dev/null | grep -q libharfbuzz; then
		pass "app_server has HarfBuzz loaded"
	else
		fail "harfbuzz is installed but app_server did not load it"
	fi
else
	skip_check "no harfbuzz package (0053)"
fi

# The Korean input method (0055), on the image without switching it to Korean
if guest 'ls /boot/system/packages' 2>/dev/null | grep -q '^koreanime-'; then
	if guest 'test -e /boot/system/settings/koreanime/keep_locale && test -e /boot/system/add-ons/input_server/methods/KoreanIME'; then
		pass "koreanime is installed, with keep_locale"
	else
		fail "koreanime is installed, but without its add-on or keep_locale"
	fi
else
	skip_check "no koreanime package (0055)"
fi

# Printing (0057): the offered printer, set up by renku-mac-printers once
# the network is up
if guest 'test -e /boot/system/add-ons/Print/PDF' 2>/dev/null; then
	printer="/boot/home/config/settings/printers/E2E Printer"
	for i in $(seq 1 30); do
		guest "test -d '$printer'" 2>/dev/null && break
		sleep 2
	done
	attrs="$(guest "catattr -d 'Driver Name' '$printer'; echo; catattr -d transport '$printer'; echo; catattr -d transport_address '$printer'; echo; catattr -d renku:mac-queue '$printer'" 2>/dev/null | tr -d '\0' | sed '/^$/d' || true)"
	# (one value a line: catattr ends some with a newline of its own)
	if [ "$attrs" = "$(printf 'PDF\nIPP\nipp://10.0.2.100:631/printers/e2e_queue\ne2e_queue')" ]; then
		pass "the Mac's printer is set up, PDF through IPP"
	else
		fail "the Mac's printer is not set up as offered: $(printf '%s' "$attrs" | tr '\n' ' ')"
	fi
	active="$(guest 'hey -o print_server get ActivePrinter' 2>/dev/null | tr -d '\r' || true)"
	case "$active" in
		*"E2E Printer"*) pass "it is the default printer" ;;
		*) fail "the default printer is \"$active\", not the Mac's default" ;;
	esac
	if [ -n "${E2E_PRINT_BIN:-}" ] && [ -f "$E2E_PRINT_BIN" ]; then
		curl -fs -m 30 -T "$E2E_PRINT_BIN" "$SHARE/print-page" >/dev/null || true
		guest 'chmod +x ~/print-page && ~/print-page' >"$E2E_DIR/print-page.log" 2>&1 || true
		for i in $(seq 1 60); do
			grep -aqs '%PDF-1' "$E2E_DIR"/ipp-*.bin 2>/dev/null && break
			sleep 2
		done
		if grep -aq '%%EOF' "$E2E_DIR"/ipp-*.bin 2>/dev/null; then
			pass "a printed page reached the Mac's CUPS as a PDF"
			# drawn, not a picture of the page: glyphs and paths, and the
			# text (Hangul too) in its text layer
			if python3 -I - "$E2E_DIR"/ipp-*.bin <<'PY'
import re, sys, zlib
data = b"".join(open(name, "rb").read() for name in sys.argv[1:])
data = data[data.find(b"%PDF"):]
content = b""
for stream in re.finditer(rb"stream\n(.*?)\nendstream", data, re.S):
    try:
        content += zlib.decompress(stream.group(1))
    except zlib.error:
        pass
wanted = [b"/RenkuText", b"<0052>", b"<D55C>", b" Do", b" c\n"]
sys.exit(0 if all(w in data + content for w in wanted) else 1)
PY
			then
				pass "the PDF is drawn, its text (Hangul too) searchable"
			else
				fail "the PDF has no text layer or no drawing in it"
			fi
		else
			fail "no PDF reached the Mac's CUPS (print-page.log in $E2E_DIR)"
		fi
	fi
else
	skip_check "no PDF printer driver (0057)"
fi

# A file put in the Desktop's "To Mac" folder is moved to the Mac (the
# launcher does it through the share; any image)
guest 'mkdir -p ~/Desktop/"To Mac" && printf "to the mac\n" > ~/Desktop/"To Mac"/e2e-to-mac.txt' || true
moved=0
for i in $(seq 1 30); do
	if [ "$(cat "$RENKU_TO_MAC_DIR/e2e-to-mac.txt" 2>/dev/null)" = "to the mac" ] \
		&& ! guest 'test -e ~/Desktop/"To Mac"/e2e-to-mac.txt'; then
		moved=1
		break
	fi
	sleep 2
done
if [ "$moved" = 1 ]; then
	pass "a file in \"To Mac\" was moved to the Mac"
else
	fail "a file in \"To Mac\" did not reach the Mac (launcher.log in $E2E_DIR)"
fi

# A file dropped from the Mac lands where it was dropped (0062): uploaded
# and asked for as the dylib does, at the bottom left of the screen, where
# no window is, so on the Desktop
if guest 'test -x /bin/renku_drop'; then
	drops="$SHARE/config/cache/renku-drops"
	for i in $(seq 1 15); do
		curl -sf -o /dev/null -I "$drops/.ready" && break
		sleep 2
	done
	curl -sf -X MKCOL "$drops/e2e-drop" >/dev/null || true
	printf 'dropped\n' | curl -sf -T - "$drops/e2e-drop/e2e-dropped.txt" >/dev/null || true
	printf 'renku-drop 1\n0.0300 0.9700\ne2e-dropped.txt\nend\n' \
		| curl -sf -T - "$drops/e2e-drop.part" >/dev/null || true
	curl -sf -X MOVE -H "Destination: $drops/e2e-drop.drop" "$drops/e2e-drop.part" >/dev/null || true
	for i in $(seq 1 15); do
		[ "$(guest 'cat ~/Desktop/e2e-dropped.txt' 2>/dev/null)" = dropped ] && break
		sleep 2
	done
	if [ "$(guest 'cat ~/Desktop/e2e-dropped.txt' 2>/dev/null)" = dropped ] \
		&& ! guest 'test -e ~/config/cache/renku-drops/e2e-drop'; then
		pass "a file dropped from the Mac landed on the Desktop"
	else
		fail "a file dropped from the Mac did not land (launcher.log in $E2E_DIR)"
	fi
else
	skip_check "dropping into a folder window (0062)"
fi

# The Mac folder is the volume /Mac (0064): read, written and listed both
# ways, a name composed as Haiku keeps it
if guest 'test -e /boot/system/add-ons/userlandfs/renku_macfs'; then
	for i in $(seq 1 15); do
		guest 'test -f /Mac/e2e-from-mac.txt' && break
		sleep 2
	done
	got="$(guest 'cat /Mac/e2e-from-mac.txt; ls /Mac; df /Mac' 2>/dev/null || true)"
	guest 'printf "from renku\n" > /Mac/e2e-from-renku.txt && mkdir /Mac/e2e-dir && mv /Mac/e2e-from-renku.txt /Mac/e2e-dir/' || true
	if printf '%s' "$got" | grep -q '^from the mac$' \
		&& printf '%s' "$got" | grep -q "^$(printf '\355\225\234').txt$" \
		&& [ "$(cat "$RENKU_MAC_FOLDER/e2e-dir/e2e-from-renku.txt" 2>/dev/null)" = "from renku" ]; then
		pass "the Mac folder is /Mac in RenkuOS, both ways"
	else
		fail "the Mac folder is not /Mac in RenkuOS (got: $(printf '%s' "$got" | tr '\n' '|'))"
	fi
else
	skip_check "the Mac folder as a volume (0064)"
fi

# A host folder over virtio-9p is /host9p (0119): read, listed, written,
# renamed and removed both ways, with the host's modes and times, and a
# 40 MB file intact each way
host_sum() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | cut -c1-64; }
host_stat() { perl -e '@s = stat shift; printf "%o %d\n", $s[2] & 07777, $s[9]' "$1"; }
if guest 'test -e /boot/system/add-ons/kernel/file_systems/9p'; then
	for i in $(seq 1 15); do
		guest 'test -f /host9p/e2e-9p.txt' && break
		sleep 2
	done
	got="$(guest 'cat /host9p/e2e-9p.txt; ls /host9p; stat -c "%a %Y" /host9p/e2e-9p.txt; df /host9p' 2>/dev/null || true)"
	if printf '%s' "$got" | grep -q '^from the host$' \
		&& printf '%s' "$got" | grep -q "^$(printf '\341\204\222\341\205\241\341\206\253').txt$" \
		&& printf '%s' "$got" | grep -q "^640 $(perl -e 'print((stat shift)[9])' "$RENKU_9P_FOLDER/e2e-9p.txt")$"; then
		pass "a host folder is /host9p over virtio-9p: contents, names, mode and time"
	else
		fail "a host folder over virtio-9p is not /host9p as it is on the host (got: $(printf '%s' "$got" | tr '\n' '|'))"
	fi

	guest "cd /host9p && printf 'from renku\\n' > \"$(printf '\353\240\214\354\277\240').txt\" && mkdir e2e-9p-dir \
		&& printf 'moved\\n' > e2e-9p-moved.txt && mv e2e-9p-moved.txt e2e-9p-dir/ \
		&& printf 'gone\\n' > e2e-9p-gone.txt && rm e2e-9p-gone.txt \
		&& printf 'more\\n' >> e2e-9p-dir/e2e-9p-moved.txt \
		&& printf 'x\\n' > e2e-9p-mode.txt && chmod 751 e2e-9p-mode.txt && touch -d @1600000000 e2e-9p-mode.txt" || true
	if [ "$(cat "$RENKU_9P_FOLDER/$(printf '\353\240\214\354\277\240').txt" 2>/dev/null)" = "from renku" ] \
		&& [ "$(cat "$RENKU_9P_FOLDER/e2e-9p-dir/e2e-9p-moved.txt" 2>/dev/null | tr '\n' ' ')" = "moved more " ] \
		&& [ ! -e "$RENKU_9P_FOLDER/e2e-9p-gone.txt" ] && [ ! -e "$RENKU_9P_FOLDER/e2e-9p-moved.txt" ] \
		&& [ "$(host_stat "$RENKU_9P_FOLDER/e2e-9p-mode.txt")" = "751 1600000000" ]; then
		pass "RenkuOS writes, renames, removes, and sets modes and times in /host9p"
	else
		fail "RenkuOS's changes in /host9p did not reach the host as made (mode/time: $(host_stat "$RENKU_9P_FOLDER/e2e-9p-mode.txt" 2>&1); $(ls -la "$RENKU_9P_FOLDER" 2>&1 | tr '\n' '|'))"
	fi

	big_sum="$(host_sum "$RENKU_9P_FOLDER/e2e-9p-big.bin")"
	guest_big="$(guest 'sha256sum /host9p/e2e-9p-big.bin; cp /host9p/e2e-9p-big.bin /host9p/e2e-9p-big-copy.bin && sync' 2>/dev/null | cut -c1-64 || true)"
	if [ "$guest_big" = "$big_sum" ] \
		&& [ "$(host_sum "$RENKU_9P_FOLDER/e2e-9p-big-copy.bin" 2>/dev/null)" = "$big_sum" ]; then
		pass "a 40 MB file reads and writes intact through /host9p"
	else
		fail "a 40 MB file through /host9p is not intact (host $big_sum, RenkuOS read ${guest_big:-nothing}, copy back $(host_sum "$RENKU_9P_FOLDER/e2e-9p-big-copy.bin" 2>&1))"
	fi
else
	skip_check "a host folder over virtio-9p (0119)"
fi

# RenkuOS's clipboard and the Mac's are one (0065)
if guest 'test -x /bin/renku_clipboard'; then
	mac_text="from the mac $(printf '\355\225\234')"
	renku_text="from renku $(printf '\352\270\200')"
	if [ "$(uname -s)" = Darwin ]; then
		pasteboard() {	# set <text> | get, on the test's own pasteboard
			osascript -l JavaScript -e 'function run(a) { ObjC.import("AppKit");
				var b = $.NSPasteboard.pasteboardWithName(a[0]);
				if (a[1] == "set") { b.clearContents; b.setStringForType(a[2], $.NSPasteboardTypeString); return ""; }
				return ObjC.unwrap(b.stringForType($.NSPasteboardTypeString)) || ""; }' "$CLIP_BOARD" "$@"
		}
		pasteboard set "$mac_text"
	else
		: > "$E2E_DIR/clipboard-peer"
		printf 'from the mac, a file\n' > "$E2E_DIR/mac-copied.txt"
		python3 -I "$DIR/tests/clipboard-peer.py" "$CLIP_PEER_PORT" "$mac_text" "$E2E_DIR/clipboard-peer" \
			"$E2E_DIR/mac-copied.txt" &
		CLIP_PEER=$!
		pasteboard() { tail -n 1 "$E2E_DIR/clipboard-peer"; }
	fi
	got_in=""
	for i in $(seq 1 20); do
		got_in="$(guest 'renku_clipboard --paste' 2>/dev/null || true)"
		[ "$got_in" = "$mac_text" ] && break
		sleep 2
	done
	guest "printf '%s' '$renku_text' | renku_clipboard --copy" || true
	got_out=""
	for i in $(seq 1 10); do
		got_out="$(pasteboard get 2>/dev/null || true)"
		[ "$got_out" = "$renku_text" ] && break
		sleep 1
	done
	if [ "$got_in" = "$mac_text" ] && [ "$got_out" = "$renku_text" ]; then
		pass "the clipboard goes both ways"
	else
		fail "the clipboard does not go both ways (in RenkuOS: '$got_in', on the Mac: '$got_out')"
	fi

	# Files (0079): one copied on the Mac is on RenkuOS's clipboard as
	# Tracker's copy, and one copied in Tracker reaches the Mac
	if guest 'renku_clipboard --files' >/dev/null 2>&1; then
		if [ "$(uname -s)" = Darwin ]; then
			printf 'from the mac, a file\n' > "$E2E_DIR/mac-copied.txt"
			osascript -l JavaScript -e 'function run(a) { ObjC.import("AppKit");
				var b = $.NSPasteboard.pasteboardWithName(a[0]); b.clearContents;
				b.writeObjects($([$.NSURL.fileURLWithPath(a[1])])); return ""; }' \
				"$CLIP_BOARD" "$E2E_DIR/mac-copied.txt"
			mac_files() {
				osascript -l JavaScript -e 'function run(a) { ObjC.import("AppKit");
					var b = $.NSPasteboard.pasteboardWithName(a[0]);
					var u = b.readObjectsForClassesOptions($([$.NSURL]), $());
					var r = []; for (var i = 0; i < u.count; i++) r.push(ObjC.unwrap(u.objectAtIndex(i).path));
					return r.join("\n"); }' "$CLIP_BOARD" 2>/dev/null
			}
		else
			mac_files() { ls -d "$E2E_DIR"/clipboard-peer.files/*/* 2>/dev/null | tail -n 1; }
		fi
		files_in() {
			local path
			path="$(guest 'renku_clipboard --files' 2>/dev/null | grep 'mac-copied.txt$' | head -1)"
			[ -n "$path" ] && [ "$(guest "cat '$path'" 2>/dev/null)" = "from the mac, a file" ]
		}
		guest 'printf "from renku, a file\n" > ~/renku-copied.txt && renku_clipboard --copy-files ~/renku-copied.txt' || true
		files_out() {
			local path
			path="$(mac_files | grep 'renku-copied.txt$' | head -1)"
			[ -n "$path" ] && [ "$(cat "$path" 2>/dev/null)" = "from renku, a file" ]
		}
		in_ok=0; out_ok=0
		wait_for 60 files_out && out_ok=1
		# (the Mac's file goes in once the pasteboard changes: set it again)
		[ "$(uname -s)" = Darwin ] && osascript -l JavaScript -e 'function run(a) { ObjC.import("AppKit");
			var b = $.NSPasteboard.pasteboardWithName(a[0]); b.clearContents;
			b.writeObjects($([$.NSURL.fileURLWithPath(a[1])])); return ""; }' \
			"$CLIP_BOARD" "$E2E_DIR/mac-copied.txt" >/dev/null
		wait_for 60 files_in && in_ok=1
		if [ "$in_ok" = 1 ] && [ "$out_ok" = 1 ]; then
			pass "files copied go both ways, for Tracker's Paste and the Finder's"
		else
			fail "files copied do not go both ways (into RenkuOS: $in_ok, to the Mac: $out_ok)"
			guest 'renku_clipboard --files; ls -R ~/config/cache/renku-clipboard; grep renku_clipboard /var/log/syslog | tail -3' 2>&1 | sed 's/^/      /' || true
			echo "      on the Mac: $(mac_files | tr '\n' ' ')"
		fi
	else
		skip_check "files on the clipboard (0079)"
	fi
	[ -n "${CLIP_PEER:-}" ] && kill "$CLIP_PEER" 2>/dev/null || true
else
	skip_check "the clipboard (0065)"
fi

# The keymap and Korean input follow the Mac's input source (0072), sent as
# the dylib sends it
if guest 'grep -q x-renku-input-source /bin/renku_clipboard'; then
	keymap_is() {	# $1 = a keymap's name: is it RenkuOS's current one
		# (no cmp on the image; input_server saves Key_map again with its own lock_settings,
		# key_map's 14th uint32, bytes 53-56: the same keymap otherwise)
		guest "x() { head -c 52 \"\$1\"; tail -c +57 \"\$1\"; }; [ \"\$(x ~/config/settings/Key_map | sha256sum)\" = \"\$(x '/boot/system/data/Keymaps/$1' | sha256sum)\" ]"
	}
	input_source() {	# $1 = lines; waits up to 20 s for keymap $2, three times
		# (on a Mac the dylib is connected too, and renku_clipboard keeps
		# only the newest connection: the dylib, put off by this one,
		# connects again and can put this one off before its message is
		# read -- 2 in 40 on an M4. Only a test has two peers: send again.)
		local try
		for try in 1 2 3; do
			python3 -I "$DIR/tests/input-source-peer.py" "$CLIP_PEER_PORT" "$1" || return 1
			for i in $(seq 1 10); do keymap_is "$2" && return 0; sleep 2; done
		done
		return 1
	}
	if input_source "keymap=French (Mac);hangul=2" "French (Mac)" \
		&& guest 'grep -q "Korean input method, 2-beolsik, in Korean mode: No error" /var/log/syslog' \
		&& input_source "keymap=US;hangul=0" "US" \
		&& guest 'grep -q "Korean input method in English mode" /var/log/syslog'; then
		pass "the keymap and Korean input follow the Mac's input source"
	else
		fail "the Mac's input source did not reach RenkuOS's keymap and Korean input"
		guest 'grep renku_clipboard /var/log/syslog | tail -5; ls -l ~/config/settings/Key_map; od -An -tx1 -N64 ~/config/settings/Key_map; od -An -tx1 -N64 "/boot/system/data/Keymaps/French (Mac)"' 2>&1 | sed 's/^/      /' || true
	fi
else
	skip_check "the Mac's input source (0072)"
fi

# The camera (0111): "Mac Camera" is the guest's video input, and CodyCam
# shows it -- the launcher's test pattern (RENKU_CAMERA=test), colour bars,
# through the media kit: frames reach CodyCam, the bars are on the screen,
# and the camera is let go once CodyCam quits.
camera_log() { guest 'grep "Mac Camera:" /var/log/syslog' 2>/dev/null || true; }
camera_first_frame() { camera_log | grep -q "Mac Camera: the first frame went out"; }
camera_bars() {	# the test pattern's yellow, cyan and magenta on the screen
	screenshot camera >/dev/null || return 1
	python3 -I - "$E2E_DIR/camera.ppm" <<'PY'
import sys
import re
data = open(sys.argv[1], "rb").read()
head = re.match(rb"P6\s+(\d+)\s+(\d+)\s+\d+\s", data)
w, h = int(head.group(1)), int(head.group(2))
pixels = data[head.end():head.end() + w * h * 3]
want = {"yellow": (1, 1, 0), "cyan": (0, 1, 1), "magenta": (1, 0, 1)}
count = dict.fromkeys(want, 0)
for i in range(0, len(pixels) - 2, 3):
    rgb = pixels[i:i + 3]
    for name, on in want.items():
        if all(v > 235 if o else v < 20 for v, o in zip(rgb, on)):
            count[name] += 1
print(" ".join("%s=%d" % kv for kv in count.items()))
sys.exit(0 if min(count.values()) >= 500 else 1)
PY
}
camera_picture() {	# E2E_CAMERA=mac: CodyCam's view is a picture, not one colour
	screenshot camera >/dev/null || return 1
	python3 -I - "$E2E_DIR/camera.ppm" <<'PY'
import sys
import re
data = open(sys.argv[1], "rb").read()
head = re.match(rb"P6\s+(\d+)\s+(\d+)\s+\d+\s", data)
w, h = int(head.group(1)), int(head.group(2))
pixels = data[head.end():head.end() + w * h * 3]
# CodyCam's video view: the window's middle, a box of the screen's centre
x0, x1, y0, y1 = w // 3, 2 * w // 3, h // 3, 2 * h // 3
seen = set()
for y in range(y0, y1, 4):
    row = (y * w) * 3
    for x in range(x0, x1, 4):
        r, g, b = pixels[row + 3 * x: row + 3 * x + 3]
        seen.add((r >> 4, g >> 4, b >> 4))
print("colours=%d" % len(seen))
sys.exit(0 if len(seen) >= 40 else 1)
PY
}
if guest 'test -e /boot/system/add-ons/media/mac_camera.media_addon && test -e /boot/system/apps/CodyCam'; then
	guest '(/boot/system/apps/CodyCam >/dev/null 2>&1 &)' || true
	if wait_for 90 camera_first_frame; then
		sleep 5
		bars="" shown=0
		for i in 1 2 3 4 5; do
			if [ "$E2E_CAMERA" = mac ]; then
				if bars="$(camera_picture)"; then shown=1; break; fi
			elif bars="$(camera_bars)"; then shown=1; break; fi
			sleep 3
		done
		if [ "$shown" = 1 ] && [ "$E2E_CAMERA" = mac ]; then
			pass "CodyCam shows the Mac's own camera ($bars; camera.ppm)"
		elif [ "$shown" = 1 ]; then
			pass "CodyCam shows the Mac Camera's test pattern ($bars)"
		else
			fail "CodyCam runs, but the camera's picture is not on the screen (${bars:-no screen}; camera.ppm)"
		fi
		guest 'hey CodyCam quit' >/dev/null 2>&1 || true
		frames=""
		for i in $(seq 1 20); do
			frames="$(camera_log | sed -n 's/.*Mac Camera: hung up after \([0-9]*\) frames.*/\1/p' | tail -1)"
			[ -n "$frames" ] && break
			sleep 2
		done
		if [ -n "$frames" ] && [ "$frames" -ge 10 ]; then
			pass "the Mac Camera sent $frames frames ($([ "$E2E_CAMERA" = mac ] && echo "the Mac's camera" || echo "the launcher's test pattern")), and let the camera go when CodyCam quit"
		else
			fail "the Mac Camera kept the camera after CodyCam quit, or sent too few frames (${frames:-none})"
		fi
	else
		fail "no frame of the Mac Camera reached CodyCam ($(camera_log | tail -3 | tr '\n' ' '))"
	fi
else
	skip_check "the Mac's camera (0111)"
fi

# A notification shown in RenkuOS is shown on the Mac too (0058)
if guest 'grep -qs renku-mac-notifications /boot/system/servers/notification_server'; then
	guest 'notify --title "E2E" "hello from RenkuOS"' >/dev/null 2>&1 || true
	for i in $(seq 1 20); do
		grep -qs '^E2E|hello from RenkuOS|' "$E2E_DIR/notifications" && break
		sleep 2
	done
	if grep -qs '^E2E|hello from RenkuOS|' "$E2E_DIR/notifications"; then
		pass "a notification reached the Mac"
	else
		fail "no notification reached the Mac"
	fi
else
	skip_check "notifications on the Mac (0058)"
fi

# The trackpad scrolling device listens (0060); what it is sent is the
# launcher's dylib's, which needs the window
if guest 'test -e /boot/system/add-ons/input_server/devices/renku_scroll'; then
	# (input_server's devices start in turn, and its listener retries every
	# 2 s until the network stack takes it: a few tries)
	# From the host, through the port forwarded to it, as the dylib does:
	# QEMU takes the connection here at once and closes it again when the
	# guest refuses its own; the device keeps one from 10.0.2.2 open. (Not
	# from 127.0.0.1 inside the guest: there one connection to the port
	# after another, each closed at once, makes the next fail now and then
	# while the device is listening all along -- soak run 49958631755.)
	scroll_listens() {
		python3 -I - "$SCROLL_TEST_PORT" <<'PY'
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
s.sendall(b"0 0\n")
s.settimeout(3)
try:
    sys.exit(1 if s.recv(16) == b"" else 0)
except socket.timeout:
    sys.exit(0)
except OSError:
    sys.exit(1)
PY
	}
	listens=0
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		scroll_listens && { listens=1; break; }
		sleep 3
	done
	if [ "$listens" = 1 ]; then
		pass "the trackpad scrolling device listens"
	else
		fail "nothing listens for trackpad scrolling on port 2283"
		guest 'curl -sv -m 2 telnet://127.0.0.1:2283 </dev/null 2>&1 | tail -3; ps -a | grep -v grep | grep -i -B1 -A1 "renku scroll"; grep -i "input_server\|renku_scroll\|AddOnManager" /var/log/syslog | tail -5' \
			2>&1 | sed 's/^/      /' || true
	fi
else
	skip_check "trackpad scrolling (0060)"
fi

# The memory balloon follows a target (0061): down by 256 MB, and back
actual() { qmp_json query-balloon | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["actual"])'; }
if guest 'test -e /boot/system/add-ons/kernel/busses/virtio/virtio_balloon'; then
	full=$((RENKU_MEM * 1048576))
	qmp_json balloon "{\"value\": $((full - 268435456))}" >/dev/null || true
	down=0
	for i in $(seq 1 30); do
		[ "$(actual 2>/dev/null || echo "$full")" -le $((full - 268435456)) ] && { down=1; break; }
		sleep 2
	done
	qmp_json balloon "{\"value\": $full}" >/dev/null || true
	up=0
	for i in $(seq 1 30); do
		[ "$(actual 2>/dev/null || echo 0)" -ge "$full" ] && { up=1; break; }
		sleep 2
	done
	if [ "$down" = 1 ] && [ "$up" = 1 ]; then
		pass "the memory balloon gave 256 MB to the host and took it back"
	else
		fail "the memory balloon did not follow its target (down=$down up=$up)"
	fi
else
	skip_check "the memory balloon (0061)"
fi

# The Mac's languages and time zone, applications opened from the Mac and
# its shortcuts to them (0074), a crash's report on the Mac (0075)
if guest 'test -x /bin/renku_mac'; then
	locale_taken() {
		guest 'grep -q "renku_mac: the Mac.s time zone, Asia/Seoul: No error" /var/log/syslog \
			&& grep -q "renku_mac: the Mac.s languages, en_GB,en: No error" /var/log/syslog \
			&& test -f ~/config/settings/renku/mac-locale'
	}
	if wait_for 60 locale_taken; then
		pass "RenkuOS took the Mac's languages and time zone"
	else
		fail "RenkuOS did not take the Mac's languages and time zone"
		guest 'grep renku_mac /var/log/syslog | tail -5' 2>&1 | sed 's/^/      /' || true
	fi

	apps_listed() {
		grep -q "	application/x-vnd.Haiku-StyledEdit	" "$E2E_DIR/renku-apps/list" 2>/dev/null
	}
	if wait_for 90 apps_listed; then
		n="$(grep "	application/x-vnd.Haiku-StyledEdit	" "$E2E_DIR/renku-apps/list" | cut -f1)"
		if [ "$(wc -c < "$E2E_DIR/renku-apps/$n.rgba" 2>/dev/null | tr -d ' ')" = 65536 ]; then
			pass "RenkuOS's applications reached the Mac, with their icons ($(wc -l < "$E2E_DIR/renku-apps/list" | tr -d ' ') of them)"
		else
			fail "StyledEdit's icon did not reach the Mac"
		fi
	else
		fail "RenkuOS's list of applications did not reach the Mac"
	fi

	opened="$("$DIR/run-qemu-renku-arm64.sh" --live --open=application/x-vnd.Haiku-StyledEdit 2>&1 || true)"
	stylededit_up() { guest ps | grep -q /StyledEdit; }
	if [ "$opened" = "open:     asked RenkuOS to open application/x-vnd.Haiku-StyledEdit" ] \
		&& wait_for 30 stylededit_up; then
		pass "--open started StyledEdit in RenkuOS"
		guest 'hey StyledEdit quit' >/dev/null 2>&1 || true
	else
		fail "--open did not start StyledEdit ($opened)"
	fi

	shortcuts="$("$DIR/run-qemu-renku-arm64.sh" --live --mac-apps 2>&1 || true)"
	bundle="$RENKU_MAC_APPS_DIR/StyledEdit (RenkuOS).app/Contents"
	if grep -q -- "--open=application/x-vnd.Haiku-StyledEdit" "$bundle/MacOS/open-in-renkuos" 2>/dev/null \
		&& { [ "$(uname -s)" != Darwin ] || [ -s "$bundle/Resources/icon.icns" ]; }; then
		pass "--mac-apps made the Mac's shortcuts (${shortcuts#shortcuts: })"
	else
		fail "--mac-apps made no shortcut to StyledEdit ($shortcuts)"
	fi

	# a crash: a program of 124 bytes whose first instruction is undefined
	# (an ELF with nothing but that, which runtime_loader starts), killed by
	# debug_server as this test's own settings say (taken away after)
	perl -e 'print pack("a4CCCCa8", "\x7fELF", 2, 1, 1, 0, ""),
		pack("vvVQQQVvvvvvv", 3, 183, 1, 120, 64, 0, 0, 64, 56, 1, 0, 0, 0),
		pack("VVQQQQQQ", 1, 5, 0, 0, 0, 124, 124, 0x1000), pack("V", 0)' > "$E2E_DIR/renku-crash-test"
	guest 'cat > ~/renku-crash-test && chmod +x ~/renku-crash-test \
		&& mkdir -p ~/config/settings/system/debug_server \
		&& printf "executable_actions {\n\trenku-crash-test kill\n}\n" > ~/config/settings/system/debug_server/settings' \
		< "$E2E_DIR/renku-crash-test"
	GUEST_NO_RETRY=1 guest '~/renku-crash-test' >/dev/null 2>&1 || true
	crash_kept() { ls "$E2E_DIR/reports/crashes"/renku-crash-test-*.report >/dev/null 2>&1 \
		&& grep -q "^crash:    renku-crash-test quit unexpectedly" "$LOG"; }
	if wait_for 60 crash_kept; then
		pass "a crash in RenkuOS left its report on the Mac ($(basename "$(ls "$E2E_DIR/reports/crashes"/renku-crash-test-*.report | head -1)"))"
	else
		fail "a crash in RenkuOS left no report on the Mac"
		guest 'grep -i "debug_server\|crash-test" /var/log/syslog | tail -5' 2>&1 | sed 's/^/      /' || true
	fi
	guest 'rm -f ~/config/settings/system/debug_server/settings ~/renku-crash-test' || true
else
	skip_check "the Mac's languages, shortcuts and crash reports (0074, 0075)"
fi

# The Mac short of memory (0073): the launcher takes what RenkuOS can spare,
# from its statistics, and gives it back once the Mac has memory again
# (QEMU has the statistics once RenkuOS sent them: last-update; until then,
# and from an image without 0073, each is 2^64-1)
stats="$(qmp_json qom-get '{"path": "/machine/peripheral/balloon0", "property": "guest-stats"}' 2>/dev/null || true)"
stats_ok() {
	python3 -I -c 'import json, sys
s = json.loads(sys.argv[1]); a = s["stats"]["stat-available-memory"]
sys.exit(0 if s.get("last-update", 0) > 0 and 0 < a < int(sys.argv[2]) else 1)' "$1" "$((RENKU_MEM * 1048576))" 2>/dev/null
}
if stats_ok "$stats"; then
	full=$((RENKU_MEM * 1048576))
	echo 2 > "$RENKU_PRESSURE_FILE"
	low="$full"
	for i in $(seq 1 45); do
		low="$(actual 2>/dev/null || echo "$full")"
		[ "$low" -le $((full - 536870912)) ] && break
		sleep 2
	done
	guest true && responsive=1 || responsive=0
	echo 1 > "$RENKU_PRESSURE_FILE"
	back=0
	for i in $(seq 1 90); do
		[ "$(actual 2>/dev/null || echo 0)" -ge "$full" ] && { back=1; break; }
		sleep 2
	done
	if [ "$low" -le $((full - 536870912)) ] && [ "$responsive" = 1 ] && [ "$back" = 1 ]; then
		pass "short of memory, the Mac got $(( (full - low) / 1048576 )) MB from RenkuOS, and gave it back"
	else
		fail "memory pressure: RenkuOS had $((low / 1048576)) MB of $RENKU_MEM (responsive=$responsive, back=$back)"
		grep '^memory:' "$LOG" | tail -5 | sed 's/^/      /' || true
	fi
elif guest 'grep -q x-renku-input-source /bin/renku_clipboard'; then
	# an image with 0072 has 0073 too
	fail "no balloon statistics from RenkuOS: $stats"
else
	skip_check "balloon statistics (0073)"
fi

# The clock after QEMU was stopped (as the Mac sleeping): the launcher
# sets it through renku_webdavd (0047's POST /.renku/time) on RESUME
clock_off() { local g; g="$(guest 'date +%s' 2>/dev/null)" || { echo 999; return; }; echo $(( $(date +%s) - g )); }
if [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$SHARE_PORT/.renku/time?s=1")" = 404 ]; then
	skip_check "renku_webdavd takes no time (0047)"
else
	qmp stop || fail "QMP stop failed"
	sleep 30
	qmp cont || fail "QMP cont failed"
	clock_right() { local d; d="$(clock_off)"; [ "${d#-}" -le 3 ]; }
	if wait_for 60 clock_right; then
		pass "the guest's clock is right again after 30 s stopped"
	else
		fail "the guest's clock is $(clock_off) s behind after 30 s stopped"
	fi
fi

# Time Machine: the overlay is excluded, the home disk is not
HOME_DISK="$E2E_DIR/renku-arm64-live-home.qcow2"
if command -v tmutil >/dev/null 2>&1; then
	# (the home disk by its own attribute: a folder such as /tmp can be
	# excluded as a whole)
	if tmutil isexcluded "$OVERLAY" | grep -q '^\[Excluded\]' \
		&& ! xattr "$HOME_DISK" 2>/dev/null | grep -q com_apple_backup_excludeItem; then
		pass "Time Machine: the overlay is excluded, the home disk is not"
	else
		fail "Time Machine: $(tmutil isexcluded "$OVERLAY" | cut -c1-12) overlay; home disk attributes: $(xattr "$HOME_DISK" | tr '\n' ' ')"
	fi
fi

# A file written and deleted: its clusters stay allocated in the home disk
# until the next boot's fstrim discards them (0054), measured below
TRIM_TESTED=0
if guest 'grep -q x-vnd.Renku-fstrim /boot/system/data/launch/system' 2>/dev/null; then
	# and a file that stays, to see the trim leaves what is in use alone
	if guest 'dd if=/dev/urandom of=/boot/home/e2e-kept-data bs=1048576 count=20 2>/dev/null && dd if=/dev/zero of=/boot/home/e2e-big bs=1048576 count=300 2>/dev/null && sync && rm /boot/home/e2e-big && sync'; then
		TRIM_TESTED=1
		KEPT_SUM="$(guest 'sha256sum /boot/home/e2e-kept-data' | cut -c1-64)"
	else
		fail "could not write 300 MB to the home folder"
	fi
else
	skip_check "no fstrim at boot (0054)"
fi

# The boot volume, on the overlay QEMU's USB disk holds: 32 MB written and
# deleted there comes back to the Mac with fstrim (0076)
if guest 'fstrim -f /boot 2>&1' 2>/dev/null | grep -q '^Trimmed'; then
	used() { du -k "$OVERLAY" | cut -f1; }
	if guest 'dd if=/dev/zero of=/boot/system/var/e2e-big bs=1048576 count=32 && sync'; then
		written="$(used)"
		guest 'rm /boot/system/var/e2e-big && sync && fstrim -f /boot' >/dev/null 2>&1 || true
		trimmed="$(used)"
		if [ $(( (written - trimmed) / 1024 )) -ge 24 ]; then
			pass "fstrim gave the boot volume's deleted 32 MB back to the Mac ($((written / 1024)) -> $((trimmed / 1024)) MB)"
		else
			fail "fstrim of the boot volume gave nothing back ($((written / 1024)) -> $((trimmed / 1024)) MB)"
		fi
	else
		fail "could not write 32 MB to the boot volume"
		guest 'df /boot; ls -ld /boot/system/var' 2>&1 | sed 's/^/      /' || true
	fi
	guest 'rm -f /boot/system/var/e2e-big' || true
else
	skip_check "no fstrim of the boot volume (0076)"
fi

# The network interface taken down and up again while data comes in from the
# Mac and goes out to the net: the stack's receiving thread and an interface
# being changed wait for each other's locks (0110: a handler registered
# while a packet was being handled deadlocked the whole stack). The guest
# does it by itself (the SSH session goes with the interface); the Mac
# downloads a file from the share meanwhile. (Down drops the route DHCP gave;
# auto-config asks for it again, as net_server does on a new link. An SSH
# session open across a down waits for TCP to give up, a quarter of an hour:
# guest() has the server answer every 10 s instead.)
NET_DEV="$(guest "ifconfig | grep -o '^/dev/net/[^ ]*' | head -1" 2>/dev/null || true)"
if [ -n "$NET_DEV" ] && head -c 8388608 /dev/urandom > "$E2E_DIR/link-file" \
		&& curl -fs -m 60 -T "$E2E_DIR/link-file" "$SHARE/e2e-link-file" >/dev/null; then
	guest "rm -f /tmp/e2e-link-done; nohup sh -c '
		sleep 3
		( while [ ! -e /tmp/e2e-link-done ]; do curl -s -m 10 -o /dev/null https://example.com; done ) &
		for i in 1 2 3; do ifconfig $NET_DEV down; sleep 2; ifconfig $NET_DEV up; sleep 8; done
		ifconfig $NET_DEV auto-config; sleep 3
		echo done > /tmp/e2e-link-done' </dev/null >/dev/null 2>&1 &" || true
	LINK_START=$(date +%s)
	( while [ $(( $(date +%s) - LINK_START )) -lt 40 ]; do
		curl -s -m 5 -o /dev/null "$SHARE/e2e-link-file" || sleep 1
	done ) &
	MAC_TRAFFIC=$!
	link_done() { guest 'test -e /tmp/e2e-link-done'; }
	if wait_for 150 link_done; then
		wait "$MAC_TRAFFIC" 2>/dev/null || true
		pass "the network interface went down and up 3 times with traffic both ways, and the guest still answers ($(( $(date +%s) - LINK_START ))s)"
		if [ "${E2E_NET:-1}" = "1" ] && ! wait_for 60 eval "guest 'curl -sI -m 20 https://example.com' 2>/dev/null | head -1 | grep -q ' 200'"; then
			fail "after the interface went down and up, the guest no longer reaches https://example.com"
		fi
	else
		wait "$MAC_TRAFFIC" 2>/dev/null || true
		fail "the guest stopped answering after its network interface went down and up ($NET_DEV)"
	fi
	guest 'rm -f /boot/home/e2e-link-file' >/dev/null 2>&1 || true
else
	fail "the interface test: no network device in ifconfig, or the share took no file ($NET_DEV)"
fi
rm -f "$E2E_DIR/link-file"

guest 'echo kept > /boot/home/e2e-kept && sync' || fail "could not write to the home folder"

# QEMU's power button alone
qmp system_powerdown || fail "QMP system_powerdown failed"
if wait_for 180 launcher_gone; then
	wait "$LAUNCHER" 2>/dev/null || true
	LAUNCHER=""
	if grep -q '^snapshot: ' "$E2E_DIR/launcher-1.log"; then
		pass "the power button shut the guest down cleanly"
	else
		fail "QEMU ended after the power button, but not by a guest shutdown"
	fi
else
	fail "the guest did not power off within 180s of the power button"
	stop_guest
fi

# MB of the home disk that hold data (qemu-img map), and that the file
# takes on the Mac (du)
allocated_mb() {
	qemu-img map --output=json "$HOME_DISK" 2>/dev/null | python3 -I -c '
import json, sys
print(sum(e["length"] for e in json.load(sys.stdin) if e.get("data")) // 1048576)'
}
file_mb() { du -k "$HOME_DISK" | awk '{ print int($1 / 1024) }'; }
if [ "$TRIM_TESTED" = 1 ]; then
	ALLOCATED_BEFORE="$(allocated_mb)"
	FILE_BEFORE="$(file_mb)"
fi

# --- second boot, from a new overlay ------------------------------------------
rm -f "$OVERLAY" "$OVERLAY.clean"
# no virtio-9p folder from here on: QEMU saves no session with one mounted,
# and this boot ends by saving one
unset RENKU_9P_FOLDER
start_guest || exit 1
# a new overlay makes new host keys too (0016): the same wait as the first
# boot, but the key is not put again -- it has to be the one kept
if ssh_login "$SSH_TIMEOUT" "ssh with the key kept in the home folder"; then
	if [ "$(guest 'cat /boot/home/e2e-kept' 2>/dev/null)" = kept ]; then
		pass "the home folder kept its file across a new overlay"
	else
		fail "the file written in the home folder is gone"
	fi
else
	fail "ssh: the key in the home folder is gone after a new overlay"
fi
# The boot volume grows into the overlay (0046): at login renku_grow_boot
# stretches the partition and leaves BFS its setting where the boot loader
# reads it, on the boot volume (0108) -- not in the home folder, a volume of
# its own here. The file system grows on the next boot, the last one below.
grow_setting() { guest 'test -f /boot/system/settings/kernel/drivers/bfs'; }
boot_size_mb() {	# the boot volume's size, MiB
	guest 'df /boot' | plain | awk '
		/Block Size:/ { gsub(/[()]/, ""); for (i = 1; i <= NF; i++) if ($i == "byte") bs = $(i - 1) }
		/Total Blocks:/ { gsub(/[()]/, ""); for (i = 1; i <= NF; i++) if ($i == "blocks") n = $(i - 1) }
		END { if (bs && n) print int(bs * n / 1048576) }'
}
GROW_TESTED=0
if wait_for 60 grow_setting; then
	GROW_TESTED=1
	BOOT_MB_BEFORE="$(boot_size_mb)"
	pass "renku_grow_boot left BFS its setting on the boot volume (/boot: ${BOOT_MB_BEFORE:-?} MiB)"
else
	skip_check "no setting for BFS on the boot volume after renku_grow_boot (0108)"
fi
if [ "$TRIM_TESTED" = 1 ]; then
	if [ -n "$KEPT_SUM" ] && [ "$(guest 'sha256sum /boot/home/e2e-kept-data' | cut -c1-64)" = "$KEPT_SUM" ]; then
		pass "a file in the home folder is intact after the boot's fstrim"
	else
		fail "the file written before the boot's fstrim reads differently now"
	fi
fi
if [ "$WELCOME_TESTED" = 1 ]; then
	check_welcome "boot 2"
	if [ "$(ready_notes)" = 1 ]; then
		pass "no second notification that RenkuOS is ready"
	else
		fail "boot 2: $(ready_notes) notifications that RenkuOS is ready"
	fi
fi
if [ "$APPS_TESTED" = 1 ]; then
	reinstalled() { guest 'ls /boot/system/packages' 2>/dev/null | grep -q "^$TEST_APP-"; }
	if wait_for "$STEP_TIMEOUT" reinstalled; then
		pass "$TEST_APP was installed again on the new overlay"
	else
		fail "$TEST_APP was not installed again within ${STEP_TIMEOUT}s"
	fi
fi
# SIGTERM saves the session (as quitting the window does), and the next
# start picks it up: a process started before is still there, the clock
# is the Mac's
guest 'nohup sleep 86400 >/dev/null 2>&1 & echo $! > /boot/home/e2e-sleeper' || true
SLEEPER="$(guest 'cat /boot/home/e2e-sleeper' 2>/dev/null || true)"
stop_guest
if grep -q '^suspend:  saved' "$E2E_DIR/launcher-2.log" && [ -f "$OVERLAY.vmstate" ]; then
	pass "SIGTERM saved the session ($(du -h "$OVERLAY.vmstate" | cut -f1 | tr -d ' ') on disk)"
else
	fail "SIGTERM did not save the session: $(grep -E '^(suspend|shutdown):' "$E2E_DIR/launcher-2.log" | tail -2 | tr '\n' ' ')"
fi
RESUME_START=$(date +%s)
start_guest || exit 1
if grep -q '^resume:   picking up' "$E2E_DIR/launcher-3.log" && [ ! -f "$OVERLAY.vmstate" ]; then
	pass "the saved session was picked up after $(( $(date +%s) - RESUME_START ))s"
else
	fail "the saved session was not picked up: $(grep '^resume:' "$E2E_DIR/launcher-3.log" | tr '\n' ' ')"
fi
if [ -n "$SLEEPER" ] && wait_for 30 guest "kill -0 $SLEEPER"; then
	pass "a process started before the save runs on"
else
	fail "the process started before the save is gone (pid ${SLEEPER:-none})"
fi
guest_clock_right() {
	local g
	g="$(guest 'date +%s' 2>/dev/null)" || return 1
	[ $(( $(date +%s) - g )) -le 10 ] && [ $(( g - $(date +%s) )) -le 10 ]
}
if wait_for 30 guest_clock_right; then
	pass "the resumed guest's clock is the Mac's"
else
	fail "the resumed guest's clock is off: $(guest 'date +%s' 2>/dev/null) against $(date +%s)"
fi
# shut down from inside: a clean shutdown, and nothing left to resume
qmp system_powerdown || fail "QMP system_powerdown failed"
if wait_for 180 launcher_gone; then
	wait "$LAUNCHER" 2>/dev/null || true
	LAUNCHER=""
	if grep -q '^snapshot: ' "$E2E_DIR/launcher-3.log" && [ ! -f "$OVERLAY.vmstate" ]; then
		pass "the resumed guest shut down cleanly, leaving no session to resume"
	else
		fail "the resumed guest did not shut down cleanly"
	fi
else
	fail "the resumed guest did not power off within 180s of the power button"
	stop_guest
fi

if [ "$TRIM_TESTED" = 1 ]; then
	ALLOCATED_AFTER="$(allocated_mb)"
	FILE_AFTER="$(file_mb)"
	echo "      home disk: $ALLOCATED_BEFORE -> $ALLOCATED_AFTER MB of data, file $FILE_BEFORE -> $FILE_AFTER MB on disk"
	if [ -n "$ALLOCATED_AFTER" ] && [ $((ALLOCATED_BEFORE - ALLOCATED_AFTER)) -ge 250 ]; then
		pass "fstrim at boot freed the deleted 300 MB in the home disk"
	else
		fail "the home disk still holds the deleted 300 MB after a boot ($ALLOCATED_BEFORE -> $ALLOCATED_AFTER MB)"
	fi
fi

# --- third boot, on the same overlay: /boot fills it -------------------------
if [ "$GROW_TESTED" = 1 ]; then
	start_guest || exit 1
	if ssh_login "$SSH_TIMEOUT" "ssh after the boot volume grew"; then
		BOOT_MB_AFTER="$(boot_size_mb)"
		want=$(( ${LIVE_DISK_GB:-16} * 1024 - 64 ))
		if [ -n "$BOOT_MB_AFTER" ] && [ "$BOOT_MB_AFTER" -ge "$want" ]; then
			pass "/boot grew to the overlay: $BOOT_MB_BEFORE -> $BOOT_MB_AFTER MiB"
		else
			fail "/boot did not grow: ${BOOT_MB_BEFORE:-?} -> ${BOOT_MB_AFTER:-?} MiB (want $want at least)"
			guest 'df /boot; ls -l /boot/system/settings/kernel/drivers; grep -i bfs /var/log/syslog | tail -n 5' 2>&1 \
				| sed 's/^/      /' || true
		fi
		if [ "$(guest 'cat /boot/home/e2e-kept' 2>/dev/null)" = kept ]; then
			pass "the home folder is intact after /boot grew"
		else
			fail "the home folder lost its file when /boot grew"
		fi
		check_welcome "boot 4"
		# nothing more to do: no second move, no restart, the setting gone
		again="$(guest '/bin/renku_grow_boot; echo "exit $?"' 2>&1 || true)"
		if grep -q 'already fills' <<<"$again" && grep -q '^exit 0$' <<<"$again" \
				&& ! grow_setting; then
			pass "renku_grow_boot has nothing more to do, and took the setting away"
		else
			fail "renku_grow_boot after the growth: $(tr '\n' ' ' <<<"$again")$(grow_setting && echo '(the setting is still there)')"
		fi
	else
		fail "ssh: no login after the boot volume grew"
	fi
	# the power button as soon as the checks are done, the login's scripts
	# still running (Build ISO run 49926570239 waited for good here: 0109)
	qmp system_powerdown || fail "QMP system_powerdown failed"
	if wait_for 180 launcher_gone; then
		wait "$LAUNCHER" 2>/dev/null || true
		LAUNCHER=""
	else
		fail "the guest did not power off within 180s of the power button"
		stop_guest
	fi
fi

# --- and the boot after: no Welcome window again ----------------------------
if [ "$WELCOME_TESTED" = 1 ]; then
	[ "$WELCOME_SEEN" = 1 ] || fail "the Welcome window never came up"
	if [ "$WELCOME_SEEN" = 1 ] && start_guest; then
		if ssh_login "$SSH_TIMEOUT" "ssh on the boot after Welcome"; then
			check_welcome "boot $BOOT"
			# opened again, as from Deskbar's Applications -- in Korean
			# (welcome-ko.ppm)
			guest '(RENKU_WELCOME_LANG=ko /system/apps/Welcome >/dev/null 2>&1 &)' || true
			welcome_up() { [ "$(welcome_count)" = 1 ]; }
			if wait_for 60 welcome_up; then
				sleep 3
				title="$(guest 'hey application/x-vnd.Renku-Welcome get Title of Window 0' 2>/dev/null \
					| sed -n 's/.*"result" (B_STRING_TYPE) : "\(.*\)"$/\1/p')"
				if [ "$title" = "처음 쓰는 분께" ]; then
					pass "Welcome opens again when asked, in Korean (\"$title\")"
				else
					fail "Welcome opened again, titled \"$title\""
				fi
				screenshot welcome-ko >/dev/null || true
				guest 'hey application/x-vnd.Renku-Welcome quit' >/dev/null 2>&1 || true
			else
				fail "Welcome did not open again when asked"
			fi
		else
			fail "ssh: no login on the boot after Welcome"
		fi
		qmp system_powerdown || fail "QMP system_powerdown failed"
		if wait_for 180 launcher_gone; then
			wait "$LAUNCHER" 2>/dev/null || true
			LAUNCHER=""
		else
			fail "the guest did not power off within 180s of the power button"
			stop_guest
		fi
	fi
fi

# --- one more boot: the power button right after the login -------------------
# Pressed as soon as ssh logs in -- under TCG before the desktop is up, with
# Tracker, Deskbar and the login's scripts (renku-mac-printers in hey)
# starting -- the guest still powers off. A shutdown asked for before the
# first desktop left the registrar and the app server waiting for each other
# for good, the screen black (0109).
if start_guest; then
	if ssh_login "$SSH_TIMEOUT" "ssh before the early power button"; then
		# what ran at the press, asked alongside it so as not to delay it
		# (the desktop is up once app_server runs its thread, d:<uid>:<name>;
		# hey_bounded is 0109's, for an image from before it)
		( guest 'ps; ps -a app_server; grep -c hey_bounded /boot/system/boot/renku-mac-printers' \
			> "$E2E_DIR/early-press-ps.txt" 2>&1 ) &
		PS_PID=$!
		PRESSED=$(date +%s)
		qmp system_powerdown || fail "QMP system_powerdown failed"
		if wait_for 180 launcher_gone; then
			wait "$LAUNCHER" 2>/dev/null || true
			LAUNCHER=""
			wait "$PS_PID" 2>/dev/null || true
			at_press="the desktop not up yet"
			grep -q '^d:[0-9]*:' "$E2E_DIR/early-press-ps.txt" && at_press="the desktop up"
			grep -q renku-mac-printers "$E2E_DIR/early-press-ps.txt" \
				&& at_press="$at_press, renku-mac-printers running"
			pass "the power button right after the login powered the guest off in $(( $(date +%s) - PRESSED ))s ($at_press)"
		else
			wait "$PS_PID" 2>/dev/null || true
			if grep -qx '[1-9][0-9]*' "$E2E_DIR/early-press-ps.txt"; then
				fail "the guest did not power off within 180s of the power button pressed right after the login"
			else
				skip_check "the power button right after the login: no power-off within 180s (0109)"
			fi
			stop_guest
		fi
	else
		fail "ssh: no login before the early power button"
		stop_guest
	fi
fi

COMPLETED=1
