#!/bin/bash
#
# Boots a live ISO in QEMU's window on a Mac -- the window, the dylib
# (tools/qemu-notch) and all -- and does what a person would do with it,
# through the dylib's test socket (QEMU_NOTCH_TEST, see qemu-notch.m):
#
#   - the window at rest: what QEMU marks as changed in its view, a second
#     of an idle desktop, stays a small part of the screen (0063's damage
#     rectangles), and QEMU's CPU time is reported;
#   - a file dropped on a folder window lands in that folder (0062);
#   - files copied go both ways through the dylib, on a pasteboard of the
#     test's own (0079);
#   - seamless (0067): RenkuOS's windows become the Mac's, the Deskbar and a
#     folder window among them; each shows what the guest's screen shows
#     there (compared with a QMP screendump); a new RenkuOS window gets a
#     Mac window; a click on a window behind another gives it the focus,
#     and the Mac's key window follows; the Mac's menu bar shows the
#     front window's menus, and an item chosen there is chosen in RenkuOS
#     (0080); files dragged out of one are fetched for the Finder (0081);
#     a window another covers in RenkuOS shows its own pixels there (0095);
#     after the restart renku_grow_boot asks for, the Welcome window (0118);
#     with two displays RenkuOS's screen spans both; leaving
#     seamless puts QEMU's window back;
#   - full screen with a second display (0112): RenkuOS's screen spans both,
#     the second display's window shows its part and passes a click on, the
#     Deskbar stays on the main display's part; unplugged, one display again;
#   - closing the window saves the session, and the next start picks it up
#     (2D; with virgl it shuts the guest down, and the next start boots
#     afresh); the power button then shuts the guest down;
#   - by default (RENKU_GPU unset or auto) the launcher takes virgl, and
#     goes to 2D where it should: a session saved in 2D is picked up in 2D
#     once, then quitting shuts it down; a QEMU that cannot open its OpenGL
#     display, and a guest with no desktop, are started again in 2D, with a
#     line saying why (RENKU_GPU_TEST_FAIL).
#
#   The GPU: virgl by default, which takes the QEMU with virgl of a release
#   (the launcher fetches it; RENKU_QEMU_DIR, RENKU_VIRGL_RELEASE...);
#   RENKU_GPU=2d for the 2D path, RENKU_GPU=virgl for virgl without the
#   fallbacks' part.
#
#   tests/window-e2e.sh path/to/renku-arm64-live.iso
#
# Opens windows on the screen: only where that is wanted (CI's macOS
# runners): set E2E_WINDOWS=1. TCG where the Mac offers no hypervisor (CI).
# Environment: BOOT_TIMEOUT (default 900), SSH_TIMEOUT (sshd's banner and a
# login, default 300; see tests/ssh-login.sh), E2E_DIR, RENKU_*.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/window-e2e.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ "$(uname -s)" = Darwin ] || { echo "skip  QEMU's window is the Mac's: macOS only"; exit 0; }
[ "${E2E_WINDOWS:-0}" = 1 ] || { echo "this opens QEMU windows on the screen; E2E_WINDOWS=1 to run it" >&2; exit 2; }
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
SSH_TIMEOUT="${SSH_TIMEOUT:-300}"
E2E_DIR="${E2E_DIR:-$(mktemp -d)}"
mkdir -p "$E2E_DIR"
SOCKS="$(mktemp -d /tmp/rwe.XXXXXX)"	# unix sockets want short paths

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
take_port SEAM_PORT
SHARE_KEY="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"

export RENKU_ISO="$ISO"
export RENKU_DISK="$E2E_DIR/vm.img"
export RENKU_QMP="$SOCKS/qmp" RENKU_SERIAL="$E2E_DIR/serial.log"
export RENKU_SHARE=0 RENKU_SHARE_PORT="$SHARE_PORT" RENKU_SSH_PORT="$SSH_PORT"
export RENKU_SHARE_KEY="$SHARE_KEY" RENKU_SEAMLESS_PORT="$SEAM_PORT"
export RENKU_RES="${RENKU_RES:-1280x800}" RENKU_MEM="${RENKU_MEM:-4096}" RENKU_AUDIO=none
export RENKU_PRINTERS=0 RENKU_TO_MAC=0 RENKU_MAC_FOLDER=0 RENKU_UPDATE=0 RENKU_SNAPSHOT=0
export RENKU_NOTIFY_CMD=/usr/bin/true RENKU_REPORT_DIR="$E2E_DIR/reports"
export RENKU_CLIPBOARD_PASTEBOARD="renku-window-e2e-$$" RENKU_CLIPBOARD_DIR="$E2E_DIR/clipboard-files"
export RENKU_NOTCH_TEST="$SOCKS/notch"
# (what the dylib tells renku_windows of the Mac's appearance: dark here,
# whatever the runner's, which is not switched)
export RENKU_APPEARANCE_FORCE=dark
if [ "$(sysctl -n kern.hv_support 2>/dev/null || echo 0)" != 1 ]; then
	TCG=1
	ARGS=(--live --window --tcg)
else
	TCG=0
	ARGS=(--live --window)
fi
OVERLAY="$E2E_DIR/renku-arm64-live-overlay.qcow2"
SHARE="http://127.0.0.1:$SHARE_PORT/$SHARE_KEY/RenkuOS"
# The GPU the launcher is to take (see above)
case "${RENKU_GPU:-auto}" in
	2d)    GPU_WANT=2d; GPU_AUTO=0 ;;
	virgl) GPU_WANT=virgl; GPU_AUTO=0 ;;
	*)     GPU_WANT=virgl; GPU_AUTO=1 ;;
esac

KEY="$E2E_DIR/id_ed25519"
rm -f "$KEY" "$KEY.pub"
ssh-keygen -q -t ed25519 -N '' -C renku-window-e2e -f "$KEY"
# (a failed connection -- ssh's own 255 -- is tried again, twice, as in
# tests/desktop-e2e.sh)
# a command that may never come back (an ssh whose remote end waits on a
# RenkuOS app that does not answer, osascript) is ended after $1 seconds:
# the test goes on, and says so
limit() {	# $1 = seconds, rest = command
	perl -e 'alarm shift; exec @ARGV or exit 127' "$@"
}
guest() {
	local try rc
	for try in 1 2 3; do
		rc=0
		limit "${GUEST_LIMIT:-180}" ssh -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
			-o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1 "$@" || rc=$?
		if [ "$rc" = 142 ]; then
			echo "      (guest: no answer within ${GUEST_LIMIT:-180}s, ended: $*)" >&2
			return "$rc"
		fi
		[ "$rc" = 255 ] || return "$rc"
		sleep 3
	done
	return "$rc"
}
# where the test is, with the time: the log shows where it stopped
section() { echo "--- $(date -u +%H:%M:%S) $*"; }
desktop_up() { local p; p="$(guest ps)" && grep -q /system/Tracker <<<"$p" && grep -q /system/Deskbar <<<"$p"; }

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; diagnose 2>&1 || true; }
pass() { echo "ok    $*"; }
note() { echo "      $*"; }
# put_key, ssh_login: sshd's banner, then a login, and which never came
# shellcheck source=tests/ssh-login.sh
. "$DIR/tests/ssh-login.sh"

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

# One command to the dylib's test socket; prints the answer (all its lines).
notch() {
	python3 -I - "$RENKU_NOTCH_TEST" "$*" <<'PY'
import socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(60)
s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode() + b"\n")
f = s.makefile("rb")
first = f.readline().decode().rstrip("\n")
print(first)
# "windows", "dock" and "menubar" say how many lines follow
parts = first.split()
command = sys.argv[2].split()[0]
if parts and parts[0] == "ok" and command in ("windows", "dock", "menubar", "displays", "span"):
    for _ in range(int(parts[3] if command == "dock" else parts[1])):
        print(f.readline().decode().rstrip("\n"))
PY
}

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

# What renku_windows says, straight from it: one snapshot, as lines
# "<token> <flags> <l> <t> <r> <b> ...\t<signature>\t<app>\t<title>" (the
# first line is the header).
guest_windows() {
	python3 -I - "$SEAM_PORT" <<'PY'
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=10)
f = s.makefile("rb")
header = f.readline().decode()
print(header.rstrip())
for _ in range(int(header.split()[1])):
    print(f.readline().decode().rstrip())
PY
}

LAUNCHER=""
BOOT=0
start_guest() {
	BOOT=$((BOOT + 1))
	LOG="$E2E_DIR/launcher-$BOOT.log"
	"$DIR/run-qemu-renku-arm64.sh" "${ARGS[@]}" >"$LOG" 2>&1 &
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

# What the guest was doing when something failed
diagnose() {
	echo "      QEMU: $(qmp query-status 2>&1 | head -c 200)"
	local q
	q="$(pgrep -f "qemu-system-aarch64.*$RENKU_QMP" | head -1)"
	[ -n "$q" ] && echo "      QEMU process: $(ps -o %cpu=,rss=,time= -p "$q")"
	echo "      host: $(uptime)"
	qmp screendump "$E2E_DIR/failed-$(date +%s).ppm" >/dev/null 2>&1 || true
	echo "      share: $(curl -s -m 30 -o /dev/null -w '%{http_code} in %{time_total}s' -X OPTIONS \
		"http://127.0.0.1:$SHARE_PORT/" 2>&1)"
	echo "      ssh port: $(nc -z -w 5 127.0.0.1 "$SSH_PORT" >/dev/null 2>&1 && echo open || echo closed)"
	# the share without this run's key answers only if the guest got no keys
	echo "      share without the key: $(curl -s -m 30 -o /dev/null -w '%{http_code}' -X PROPFIND \
		-H 'Depth: 0' "http://127.0.0.1:$SHARE_PORT/RenkuOS/" 2>&1), with it: $(curl -s -m 30 \
		-o /dev/null -w '%{http_code}' -X PROPFIND -H 'Depth: 0' "$SHARE/" 2>&1)"
	local keys
	for keys in "${TMPDIR:-/tmp}"/renku-arm64.*/keys /tmp/renku-arm64.*/keys; do
		[ -f "$keys" ] && echo "      keys file: $keys ($(wc -l < "$keys") lines)"
	done
	echo "      $(qemu-system-aarch64 --version | head -1); $(brew list --versions libslirp 2>/dev/null)"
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
	[ "$FAILED" = 0 ] && echo "window e2e test passed" || echo "window e2e test FAILED"
	exit "$FAILED"
}
trap finish EXIT

section "first boot"
# --- first boot, in a window --------------------------------------------------
rm -f "$OVERLAY" "$OVERLAY.clean" "$OVERLAY.vmstate" "$OVERLAY.vmstate.info"
start_guest || exit 1
# (under TCG the share can answer before it has this run's key, or before
# the home volume is there: try for a while)
if ! wait_for 300 put_key; then
	fail "the share does not take this run's key (HTTP $(curl -s -m 60 -o /dev/null -w '%{http_code}' \
		-T "$KEY.pub" "$SHARE/config/settings/ssh/authorized_keys"))"
	# A guest that got no keys serves the share without one: go on through
	# that, and ask the host's key channel from inside the guest
	SHARE="http://127.0.0.1:$SHARE_PORT/RenkuOS"
	wait_for 60 put_key || exit 1
	ssh_login "$SSH_TIMEOUT" "ssh through the share without its key" 1 || exit 1
	echo "      from the guest, 10.0.2.100:2281 says: $(guest 'nc -w 5 10.0.2.100 2281 </dev/null 2>&1 | head -c 400' \
		| tr -c '[:print:]' '.' | sed -E 's/[0-9a-f]{32}/<key>/g')"
	echo "      renku_webdavd: $(guest 'grep -h renku_webdavd /var/log/syslog* 2>/dev/null | tail -3' | tr '\n' '|')"
fi
ssh_login "$SSH_TIMEOUT" "ssh with a key put in through the share" 1 \
	|| { fail "ssh: no login with the key put in through the share within ${SSH_TIMEOUT}s"; exit 1; }
wait_for 300 desktop_up && pass "Tracker and Deskbar run" || { fail "no desktop"; exit 1; }
# (the Welcome window, 0118, is not one of the windows the checks below pick)
close_welcome 180 || note "no Welcome window within 180 s"
[ "$(notch cpu | cut -d' ' -f1)" = ok ] && pass "the dylib's test socket answers" \
	|| { fail "no test socket at $RENKU_NOTCH_TEST"; exit 1; }
# virgl (docs/virgl-plan.md): the QEMU of RENKU_QEMU_DIR, its GL display and
# device, and a picture that is not blank
if [ "$GPU_WANT" = virgl ]; then
	if grep -q -- 'virtio-gpu-gl-pci' "$RENKU_SERIAL.qemu-args" 2>/dev/null \
			&& grep -q -- ',gl=' "$RENKU_SERIAL.qemu-args"; then
		pass "virgl: virtio-gpu-gl-pci on a GL display ($(head -1 "$RENKU_SERIAL.qemu-args"))"
	else
		fail "virgl: not in QEMU's arguments: $(grep -h '^gpu:' "$E2E_DIR"/launcher-*.log | tr '\n' ' ')"
	fi
	# no RENKU_QEMU_DIR: the release's, which the launcher fetched and
	# checked itself (tools/qemu-virgl/fetch.sh)
	if [ -z "${RENKU_QEMU_DIR:-}" ]; then
		fetched="$(grep -h '^gpu:      QEMU with virgl: ' "$E2E_DIR"/launcher-*.log | head -1)"
		[ -n "$fetched" ] && pass "virgl: the launcher's own QEMU with virgl, as the release signs it (${fetched#gpu:      QEMU with virgl: })" \
			|| fail "virgl: the launcher took no QEMU with virgl of a release: $(grep -h -E '^(gpu|qemu-virgl):' "$E2E_DIR"/launcher-*.log | tr '\n' ' ')"
	fi
	# (the desktop's first frames are the bare background: a while to draw)
	for _ in $(seq 1 30); do
		qmp screendump "$E2E_DIR/virgl-screen.ppm" || true
		colours="$(python3 -I - "$E2E_DIR/virgl-screen.ppm" <<'PY' 2>&1
import sys
data = open(sys.argv[1], "rb").read()
parts = data.split(b"\n", 3)    # P6, size, max, pixels
pixels = parts[3]
print(len(set(pixels[i:i + 3] for i in range(0, len(pixels), 3 * 97))))
PY
)"
		[ "${colours:-0}" -gt 8 ] 2>/dev/null && break
		sleep 2
	done
	if [ "${colours:-0}" -gt 8 ] 2>/dev/null; then
		pass "virgl: the screen shows the desktop ($colours colours in a sample)"
	else
		fail "virgl: the screen looks blank ($colours)"
	fi
	# the guest's half (arm64-patch 0114): a clear on the host, read back
	rc=0
	out="$(guest 'virgl_probe 2>&1; echo "exit $?"' 2>&1)" || rc=$?
	echo "$out" | sed 's/^/      /'
	case "$(echo "$out" | sed -n 's/^exit //p' | tail -1)" in
		0)   pass "virgl: virgl_probe -- the host cleared a render target and it came back" ;;
		127) note "virgl: no virgl_probe in this image (before arm64-patch 0114)" ;;
		*)   fail "virgl: virgl_probe failed (ssh $rc)"
		     guest 'grep -h -i -E "virtio_gpu|virgl" /var/log/syslog* 2>/dev/null | tail -20' 2>&1 | sed 's/^/      /' || true ;;
	esac
	# The image's own (arm64-patch 0115, mesa_virgl): glprobe is on it
	if guest 'test -x /boot/system/bin/glprobe' 2>/dev/null; then
		out="$(guest "rm -f /tmp/glprobe.out; ( /boot/system/bin/glprobe >/tmp/glprobe.out 2>&1; echo \"exit \$?\" >>/tmp/glprobe.out ) </dev/null >/dev/null 2>&1 &
			for i in \$(seq 1 60); do grep -q '^exit ' /tmp/glprobe.out 2>/dev/null && break; sleep 1; done
			cat /tmp/glprobe.out; grep -q '^exit ' /tmp/glprobe.out || killall -9 glprobe 2>/dev/null" 2>&1)" || true
		echo "$out" | sed 's/^/      /'
		renderer="$(echo "$out" | sed -n 's/^GL_RENDERER: //p' | head -1)"
		case "$renderer:$(echo "$out" | sed -n 's/^exit //p' | tail -1)" in
			*virgl*:0) pass "virgl: the image's OpenGL (mesa_virgl) draws on the host's GPU ($renderer)" ;;
			*) fail "virgl: the image's glprobe: renderer '$renderer', $(echo "$out" | grep -E '^(ok|FAIL)' | head -1)" ;;
		esac
	else
		note "virgl: no OpenGL on this image (before arm64-patch 0115)"
	fi
	# OpenGL through Mesa's Virgl add-on (tools/mesa-virgl), when given one:
	# put in the home folder's non-packaged add-ons, which the GL kit looks
	# at first, with glprobe
	if [ -n "${E2E_VIRGL_GL_DIR:-}" ] && [ -f "$E2E_VIRGL_GL_DIR/Virgl" ]; then
		guest 'mkdir -p ~/config/non-packaged/add-ons/opengl ~/config/non-packaged/bin' || true
		# (with its symbols when there is such a build: crash reports name them)
		addon="$E2E_VIRGL_GL_DIR/Virgl"
		[ -f "$E2E_VIRGL_GL_DIR/Virgl.unstripped" ] && addon="$E2E_VIRGL_GL_DIR/Virgl.unstripped"
		guest 'cat > ~/config/non-packaged/add-ons/opengl/Virgl && chmod 755 ~/config/non-packaged/add-ons/opengl/Virgl' \
			< "$addon" || true
		guest 'cat > ~/config/non-packaged/bin/glprobe && chmod 755 ~/config/non-packaged/bin/glprobe' \
			< "$E2E_VIRGL_GL_DIR/glprobe" || true
		for mode in virgl software; do
			env=""
			[ "$mode" = software ] && env="LIBGL_ALWAYS_SOFTWARE=1"
			[ "$mode" = virgl ] && env="RENKU_VIRGL_TRACE=1"
			# (in the background, its output in a file: a glprobe that hangs
			# still shows how far it got, and its threads)
			out="$(guest "rm -f /tmp/glprobe.out; ( $env ~/config/non-packaged/bin/glprobe >/tmp/glprobe.out 2>&1; echo \"exit \$?\" >>/tmp/glprobe.out ) </dev/null >/dev/null 2>&1 &
				for i in \$(seq 1 60); do grep -q '^exit ' /tmp/glprobe.out 2>/dev/null && break; sleep 1; done
				grep -v '^virgl: ' /tmp/glprobe.out
				grep '^virgl: ' /tmp/glprobe.out | head -80 | sed 's/^/trace /'
				if ! grep -q '^exit ' /tmp/glprobe.out; then
					echo 'glprobe: no end after 60 s; its threads:'
					ps -a 2>/dev/null | grep -A40 glprobe | head -60
					killall -9 glprobe 2>/dev/null
				fi" 2>&1)" || true
			echo "$out" | sed 's/^/      /'
			renderer="$(echo "$out" | sed -n 's/^GL_RENDERER: //p' | head -1)"
			code="$(echo "$out" | sed -n 's/^exit //p' | tail -1)"
			if [ "$mode" = virgl ]; then
				case "$renderer" in
					*virgl*|*Virgl*|*VIRGL*) [ "$code" = 0 ] \
						&& pass "virgl: OpenGL through Mesa's virgl ($renderer): the triangle came back" \
						|| fail "virgl: glprobe on $renderer failed" ;;
					*) fail "virgl: glprobe's renderer is '$renderer', not virgl" ;;
				esac
			elif [ "$code" = 0 ]; then
				pass "virgl: LIBGL_ALWAYS_SOFTWARE=1 still draws, on $renderer"
			else
				fail "virgl: LIBGL_ALWAYS_SOFTWARE=1 glprobe failed ($renderer)"
			fi
		done
		# E2E_VIRGL_HPKG_OUT: the add-on and glprobe as a package
		# (tools/mesa-virgl/PackageInfo), made by the guest's own `package`
		if [ -n "${E2E_VIRGL_HPKG_OUT:-}" ] && [ -f "$DIR/tools/mesa-virgl/PackageInfo" ]; then
			mkdir -p "$E2E_VIRGL_HPKG_OUT"
			guest 'rm -rf /tmp/mesa_virgl && mkdir -p /tmp/mesa_virgl/add-ons/opengl /tmp/mesa_virgl/bin \
				&& cp ~/config/non-packaged/bin/glprobe /tmp/mesa_virgl/bin/ \
				&& cat > /tmp/mesa_virgl/.PackageInfo' < "$DIR/tools/mesa-virgl/PackageInfo" || true
			guest 'cat > /tmp/mesa_virgl/add-ons/opengl/Virgl && chmod 755 /tmp/mesa_virgl/add-ons/opengl/Virgl' \
				< "$E2E_VIRGL_GL_DIR/Virgl" || true
			name="mesa_virgl-$(sed -n 's/^version[[:space:]]*//p' "$DIR/tools/mesa-virgl/PackageInfo")-arm64.hpkg"
			if guest "package create -C /tmp/mesa_virgl /tmp/$name >/dev/null && package list /tmp/$name | tail -5" \
					&& guest "cat /tmp/$name" > "$E2E_VIRGL_HPKG_OUT/$name" && [ -s "$E2E_VIRGL_HPKG_OUT/$name" ]; then
				pass "virgl: $name made in the guest ($(wc -c < "$E2E_VIRGL_HPKG_OUT/$name") bytes)"
			else
				fail "virgl: no package made"
			fi
		fi
		guest '~/config/non-packaged/bin/glprobe --keep </dev/null >/dev/null 2>&1 &' || true
		sleep 4
		qmp screendump "$E2E_DIR/virgl-glprobe.ppm" || true
	fi
	# Frame rates: glprobe --bench, on the host's GPU and in software
	probe=""
	for p in '~/config/non-packaged/bin/glprobe' /boot/system/bin/glprobe; do
		guest "test -x $p" 2>/dev/null && { probe="$p"; break; }
	done
	if [ -n "$probe" ]; then
		# (virgl twice: as it is, unfenced, and with every command fenced as
		# before; RENKU_VIRGL_STATS: where a frame's time goes, the last
		# two seconds' of it)
		for mode in virgl virgl-fenced software; do
			env="RENKU_VIRGL_STATS=1"
			[ "$mode" = virgl-fenced ] && env="$env RENKU_VIRGL_FENCED=1"
			[ "$mode" = software ] && env="LIBGL_ALWAYS_SOFTWARE=1"
			out="$(guest "rm -f /tmp/glbench.out; ( $env $probe --bench 10 >/tmp/glbench.out 2>&1 ) </dev/null >/dev/null 2>&1 &
				for i in \$(seq 1 90); do grep -q '^fps: \|FAIL' /tmp/glbench.out 2>/dev/null && break; sleep 1; done
				sleep 1; grep -E '^(GL_RENDERER|fps|OpenGL add-on registered):' /tmp/glbench.out
				n=\$(grep -n '^virgl stats: [0-9]* frames' /tmp/glbench.out | tail -1 | cut -d: -f1)
				[ -n \"\$n\" ] && tail -n +\$n /tmp/glbench.out | grep '^virgl stats'
				killall -9 glprobe 2>/dev/null; true" 2>&1)" || true
			fps="$(echo "$out" | sed -n 's/^fps: \([0-9.]*\).*/\1/p' | head -1)"
			renderer="$(echo "$out" | sed -n 's/^GL_RENDERER: //p' | head -1)"
			echo "$out" | grep -v '^fps:\|^GL_RENDERER' | sed 's/^/      /' || true
			if [ -n "$fps" ]; then
				pass "virgl: $fps frames a second on $renderer, $mode (20000 lit triangles, 512x512)"
				echo "$mode $fps $renderer" >> "$E2E_DIR/virgl-fps.txt"
				echo "$out" | grep '^virgl stats:' >> "$E2E_DIR/virgl-stats.txt" || true
			else
				note "virgl: no frame rate from glprobe on $mode ($(echo "$out" | tr '\n' ' ' | head -c 200))"
			fi
		done
	fi
	# GLTeapot (arm64-patch 0116), on the host's GPU: its window, from a
	# screendump, is a picture, not an empty view
	if guest 'test -x /boot/system/demos/GLTeapot' 2>/dev/null; then
		# (RENKU_VIRGL_TRACE: the winsys's lines on stderr, which is not
		# buffered, say it is virgl that draws)
		# (a crash writes a report to the Desktop instead of asking)
		guest 'mkdir -p ~/config/settings/system/debug_server && printf "default_action report\n" > ~/config/settings/system/debug_server/settings' || true
		guest 'rm -f /tmp/teapot.out; RENKU_VIRGL_TRACE=1 /boot/system/demos/GLTeapot </dev/null >/tmp/teapot.out 2>&1 &' || true
		teapot=""
		for _ in $(seq 1 30); do
			teapot="$(guest_windows 2>/dev/null | grep -i 'teapot' | head -1 || true)"
			[ -n "$teapot" ] && break
			sleep 2
		done
		sleep 8
		qmp screendump "$E2E_DIR/virgl-teapot.ppm" || true
		echo "      GLTeapot: $(guest 'grep -v "^virgl: " /tmp/teapot.out; grep -c "^virgl: " /tmp/teapot.out' 2>&1 | tr '\n' ' ' | head -c 300)"
		if [ -n "$teapot" ]; then
			read -r _ _ l t r b _ <<<"$teapot"
			result="$(python3 -I - "$E2E_DIR/virgl-teapot.ppm" "$l" "$t" "$r" "$b" <<'PY' 2>&1
import sys
data = open(sys.argv[1], "rb").read()
head = data.split(b"\n", 3)
w, h = map(int, head[1].split())
pixels = head[3]
l, t, r, b = (int(float(v)) for v in sys.argv[2:6])
# inside the window, below its title bar and menu
colours, lit, total = set(), 0, 0
for y in range(max(t + 45, 0), min(b - 5, h), 3):
    for x in range(max(l + 5, 0), min(r - 5, w), 3):
        p = pixels[(y * w + x) * 3:(y * w + x) * 3 + 3]
        colours.add(p)
        total += 1
        if max(p) > 40:
            lit += 1
print(len(colours), round(lit * 100 / max(total, 1)))
PY
)"
			colours="${result% *}"; lit="${result#* }"
			# (a shaded teapot is many colours; an empty view is black)
			crashed="$(guest_windows 2>/dev/null | grep -c 'Crashed program' || true)"
			if [ "${crashed:-0}" = 0 ] && [ "${colours:-0}" -gt 30 ] 2>/dev/null \
					&& [ "${lit:-0}" -gt 5 ] 2>/dev/null; then
				pass "virgl: GLTeapot draws its teapot on the host's GPU ($colours colours, ${lit}% of its view lit)"
			else
				fail "virgl: GLTeapot's view is no picture ($colours colours, ${lit}% lit, crash dialogs: $crashed)"
				guest 'for f in ~/Desktop/*.report; do [ -f "$f" ] && head -120 "$f"; done' 2>&1 | sed 's/^/      /' || true
			fi
		else
			fail "virgl: no GLTeapot window ($(guest 'cat /tmp/teapot.out' 2>&1 | head -c 300))"
		fi
		guest 'grep -q "^virgl: submit" /tmp/teapot.out' && pass "virgl: GLTeapot on virgl (its command streams go to the host)" \
			|| fail "virgl: GLTeapot not on virgl: $(guest 'cat /tmp/teapot.out' 2>&1 | head -c 300)"
	else
		note "virgl: no GLTeapot on this image (before arm64-patch 0116)"
	fi
	# no GL window left for the tests below, which take windows by their
	# flags (the first folder window, the minimized one)
	guest 'killall -9 GLTeapot glprobe 2>/dev/null; kill -9 $(ps | grep -E "GLTeapot|glprobe" | grep -v grep | sed -E "s/.* ([0-9]+) +[0-9]+ +[0-9]+ +[0-9]+ *$/\1/") 2>/dev/null; true' || true
	for _ in $(seq 1 20); do
		guest_windows 2>/dev/null | grep -qiE 'teapot|glprobe' || break
		sleep 1
	done
	note "virgl: windows after the GL part: $(guest_windows 2>/dev/null | cut -f1,4 | tr '\n\t' '| ')"
	# E2E_VIRGL_ONLY=1: only that, then the launcher shuts the guest down
	if [ "${E2E_VIRGL_ONLY:-0}" = 1 ]; then
		COMPLETED=1
		exit 0
	fi
fi
dark_mode() { [ "$(guest 'screenmode --dark-mode' 2>/dev/null)" = on ]; }
wait_for 60 dark_mode && pass "RenkuOS turned dark with the Mac (0090, 0094)" \
	|| fail "RenkuOS is not dark: screenmode says '$(guest 'screenmode --dark-mode' 2>&1 | head -c 200)'"
sleep 20

# The window at rest: an idle desktop changes little (0063)
read -r _ calls0 area0 view < <(notch damage)
read -r _ user0 system0 < <(notch cpu)
sleep 30
read -r _ calls1 area1 _ < <(notch damage)
read -r _ user1 system1 < <(notch cpu)
share="$(python3 -c "print(round(($area1 - $area0) / 30 / max($view, 1), 3))")"
cpu="$(python3 -c "print(round(($user1 + $system1 - $user0 - $system0) / 30 * 100))")"
note "idle: $(( (calls1 - calls0) / 30 )) updates a second, $share of the screen a second; QEMU ${cpu}% of a core ($( [ "$TCG" = 1 ] && echo TCG || echo hvf))"
if python3 -c "import sys; sys.exit(0 if $share < 0.5 else 1)"; then
	pass "an idle desktop repaints little of the window ($share of the screen a second)"
else
	fail "an idle desktop repaints $share of the screen a second"
fi

# A file dropped on a folder window lands in that folder (0062)
guest 'open /boot/home' || true
home=""
for _ in $(seq 1 20); do
	home="$(guest_windows 2>/dev/null | awk 'NR > 1 && $2 == 1 && !/x-vnd\.Be-TSKB/' | head -1)"
	[ -n "$home" ] && break
	sleep 2
done
read -r screen_w screen_h < <(guest_windows | head -1 | awk '{print $3, $4}')
if [ -n "$home" ]; then
	read -r _ _ l t r b _ <<<"$home"
	x="$(python3 -c "print(($l + $r) / 2 / $screen_w)")"
	y="$(python3 -c "print(($t + $b) / 2 / $screen_h)")"
	printf 'dropped\n' > "$E2E_DIR/e2e-window-drop.txt"
	notch drop "$x" "$y" "$E2E_DIR/e2e-window-drop.txt" >/dev/null
	if wait_for 60 guest 'test -f /boot/home/e2e-window-drop.txt'; then
		pass "a file dropped on the home folder's window landed in it"
	else
		fail "a file dropped on the home folder's window is not in it ($(guest 'ls /boot/home/Desktop' 2>/dev/null | tr '\n' ' '); dropped at $x,$y on $home; windows: $(guest_windows 2>/dev/null | cut -f1,4 | tr '\n\t' '| '))"
	fi
else
	fail "no folder window opened (renku_windows: $(guest_windows 2>&1 | tr '\n' '|'))"
fi

# The Mac's input source, from the dylib (0072): a French layout makes
# RenkuOS's keymap French (Mac); the Korean 2-set input turns RenkuOS's Korean
# input method on; ABC puts the keymap back to US
if guest 'grep -q x-renku-input-source /bin/renku_clipboard'; then
	# (no cmp on the image; input_server saves Key_map again with its own lock_settings, key_map's
	# 14th uint32, bytes 53-56: the same keymap otherwise)
	keymap_is() { guest "x() { head -c 52 \"\$1\"; tail -c +57 \"\$1\"; }; [ \"\$(x ~/config/settings/Key_map | sha256sum)\" = \"\$(x '/boot/system/data/Keymaps/$1' | sha256sum)\" ]"; }
	told="$(notch inputsource com.apple.keylayout.French)"
	if [ "$told" = "ok keymap=French (Mac);hangul=0" ] && wait_for 30 keymap_is "French (Mac)" \
		&& [ "$(notch inputsource com.apple.inputmethod.Korean.2SetKorean com.apple.inputmethod.Korean.2SetKorean)" = "ok keymap=US;hangul=2" ] \
		&& wait_for 30 guest 'grep -q "Korean input method, 2-beolsik, in Korean mode: No error" /var/log/syslog' \
		&& [ "$(notch inputsource com.apple.keylayout.ABC)" = "ok keymap=US;hangul=0" ] \
		&& wait_for 30 keymap_is US; then
		pass "the keymap and Korean input follow the Mac's input source"
	else
		fail "the Mac's input source did not reach RenkuOS (the dylib said: $told)"
		guest 'grep renku_clipboard /var/log/syslog | tail -5' 2>&1 | sed 's/^/      /' || true
	fi
else
	note "(no input source on this image: 0072)"
fi

section "files on the clipboard (0079)"
# Files copied (0079), through the dylib: one copied in the Finder is on
# RenkuOS's clipboard as Tracker's copy; one copied in Tracker is on the Mac's
# pasteboard, unpacked into RENKU_CLIPBOARD_DIR
if guest 'renku_clipboard --files' >/dev/null 2>&1; then
	board_files() {	# set <path> | get
		limit 60 osascript -l JavaScript -e 'function run(a) { ObjC.import("AppKit");
			var b = $.NSPasteboard.pasteboardWithName(a[0]);
			if (a[1] == "set") { b.clearContents; b.writeObjects($([$.NSURL.fileURLWithPath(a[2])])); return ""; }
			var u = b.readObjectsForClassesOptions($([$.NSURL]), $());
			var r = []; for (var i = 0; i < u.count; i++) r.push(ObjC.unwrap(u.objectAtIndex(i).path));
			return r.join("\n"); }' "$RENKU_CLIPBOARD_PASTEBOARD" "$@" 2>/dev/null
	}
	printf 'from the mac, a file\n' > "$E2E_DIR/mac-copied.txt"
	board_files set "$E2E_DIR/mac-copied.txt" >/dev/null
	files_in() {
		local path
		path="$(guest 'renku_clipboard --files' 2>/dev/null | grep 'mac-copied.txt$' | head -1)"
		[ -n "$path" ] && [ "$(guest "cat '$path'" 2>/dev/null)" = "from the mac, a file" ]
	}
	in_ok=0; out_ok=0
	wait_for 60 files_in && in_ok=1
	guest 'printf "from renku, a file\n" > ~/renku-copied.txt && renku_clipboard --copy-files ~/renku-copied.txt' || true
	files_out() {
		local path
		path="$(board_files get | grep 'renku-copied.txt$' | head -1)"
		[ -n "$path" ] && [ "$(cat "$path" 2>/dev/null)" = "from renku, a file" ]
	}
	wait_for 60 files_out && out_ok=1
	if [ "$in_ok" = 1 ] && [ "$out_ok" = 1 ]; then
		pass "files copied go both ways, for Tracker's Paste and the Finder's"
	else
		fail "files copied do not go both ways (into RenkuOS: $in_ok, to the Mac: $out_ok)"
		echo "      on the Mac: $(board_files get | tr '\n' ' ')"
		guest 'renku_clipboard --files; grep renku_clipboard /var/log/syslog | tail -3' 2>&1 | sed 's/^/      /' || true
	fi
else
	echo "skip  files on the clipboard (0079) -- an image from before it"
fi

section "seamless"
# --- seamless -----------------------------------------------------------------
if [ "$(notch seamless on)" = ok ]; then
	pass "seamless on"
else
	fail "seamless did not start"
fi
sleep 5
WINDOWS="$(notch windows)"
count="$(head -1 <<<"$WINDOWS" | cut -d' ' -f2)"
if [ "${count:-0}" -ge 2 ]; then
	pass "RenkuOS's windows are the Mac's ($count of them)"
else
	fail "seamless shows ${count:-no} windows: $(tr '\n' '|' <<<"$WINDOWS")"
fi

# each shows what the guest's screen shows there
# (but where other RenkuOS windows cover one: there it shows its own pixels,
# 0095, checked by itself below)
qmp screendump "$E2E_DIR/seamless-screen.ppm" || true
sleep 2
covered_tokens=" $(guest_windows 2>/dev/null | awk -F'\t' 'NR > 1 && $5 == 1 {split($1, f, " "); printf "%s ", f[1]}')"
matched=0
skipped=0
while read -r token _ _ _ _ _ gx gy gw gh _; do
	[ -n "${gh:-}" ] || continue
	if [[ "$covered_tokens" == *" $token "* ]]; then
		note "window $token (${gw}x${gh} at $gx,$gy): covered in RenkuOS, not compared"
		skipped=$((skipped + 1))
		continue
	fi
	notch picture "$token" "$E2E_DIR/window-$token.ppm" >/dev/null
	diff="$(python3 -I - "$E2E_DIR/seamless-screen.ppm" "$E2E_DIR/window-$token.ppm" "$gx" "$gy" <<'PY'
import sys
def ppm(path):
    data = open(path, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos+1].isspace(): pos += 1
        end = pos
        while not data[end:end+1].isspace(): end += 1
        fields.append(int(data[pos:end]) if fields else data[pos:end]); pos = end
    return fields[1], fields[2], data[pos+1:]
sw, sh, screen = ppm(sys.argv[1])
ww, wh, window = ppm(sys.argv[2])
gx, gy = int(float(sys.argv[3])), int(float(sys.argv[4]))
total = count = 0
for y in range(0, wh, 7):
    for x in range(0, ww, 7):
        if not (0 <= gx + x < sw and 0 <= gy + y < sh): continue
        a = window[(y * ww + x) * 3:(y * ww + x) * 3 + 3]
        b = screen[((gy + y) * sw + gx + x) * 3:((gy + y) * sw + gx + x) * 3 + 3]
        total += sum(abs(p - q) for p, q in zip(a, b)); count += 3
print(round(total / max(count, 1), 1))
PY
)"
	note "window $token (${gw}x${gh} at $gx,$gy): differs from the screen by $diff on average"
	python3 -c "import sys; sys.exit(0 if $diff < 12 else 1)" && matched=$((matched + 1))
done < <(tail -n +2 <<<"$WINDOWS")
if [ "$matched" -ge 1 ] && [ $((matched + skipped)) = "${count:-0}" ]; then
	pass "each window shows what RenkuOS's screen has there ($skipped covered, not compared)"
else
	fail "$matched of $(( ${count:-0} - skipped )) windows show what RenkuOS's screen has there"
fi

# what changes inside a window, the list of windows the same, shows too:
# Deskbar's clock at the next minute (QEMU marks its view's bounds, the
# guest's pixels: read as the view's points, a Retina Mac painted twice as
# far, and typing showed only once something else repainted)
deskbar="$(notch windows | awk -F'\t' '$2 == "Deskbar" {split($1, f, " "); print f[1], f[7], f[8]; exit}')"
if [ -n "$deskbar" ]; then
	read -r dtoken dx dy <<<"$deskbar"
	minute="$(guest 'date +%H%M' 2>/dev/null)"
	next_minute() { [ "$(guest 'date +%H%M' 2>/dev/null)" != "$minute" ]; }
	wait_for 75 next_minute || true
	sleep 3
	# (the CPU meter next to the clock can move between the two pictures
	# on a busy host: taken again then)
	for _ in 1 2 3; do
		qmp screendump "$E2E_DIR/clock-screen.ppm" || true
		sleep 1
		notch picture "$dtoken" "$E2E_DIR/clock-window.ppm" >/dev/null
		stale="$(python3 -I - "$E2E_DIR/clock-screen.ppm" "$E2E_DIR/clock-window.ppm" "$dx" "$dy" <<'PY'
import sys
def ppm(path):
    data = open(path, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos+1].isspace(): pos += 1
        end = pos
        while not data[end:end+1].isspace(): end += 1
        fields.append(int(data[pos:end]) if fields else data[pos:end]); pos = end
    return fields[1], fields[2], data[pos+1:]
sw, sh, screen = ppm(sys.argv[1])
ww, wh, window = ppm(sys.argv[2])
gx, gy = int(float(sys.argv[3])), int(float(sys.argv[4]))
# (a window partly off an edge of the screen is pictured from that edge: the
# best of the positions a pixel around)
best = None
for oy in (0, 1, -1):
    for ox in (0, 1, -1):
        off = total = 0
        for y in range(wh):
            for x in range(ww):
                X, Y = gx + ox + x, gy + oy + y
                if not (0 <= X < sw and 0 <= Y < sh): continue
                a = window[(y * ww + x) * 3:(y * ww + x) * 3 + 3]
                b = screen[(Y * sw + X) * 3:(Y * sw + X) * 3 + 3]
                total += 1
                off += sum(abs(p - q) for p, q in zip(a, b)) > 120
        if total and (best is None or off * best[1] < best[0] * total):
            best = (off, total)
print(*(best or (0, 0)))
PY
	)"
		read -r off total <<<"$stale"
		[ -n "$total" ] && [ "$total" -gt 0 ] && [ "$off" -le $(( total / 500 )) ] && break
		sleep 2
	done
	if [ -n "$total" ] && [ "$total" -gt 0 ] && [ "$off" -le $(( total / 500 )) ]; then
		pass "a change inside a window shows on the Mac (Deskbar's clock: $off of $total pixels differ)"
	else
		fail "Deskbar's Mac window still shows what was there before its clock changed (${off:-?} of ${total:-?} pixels differ)"
	fi
else
	fail "no Deskbar among the Mac's windows: $(notch windows | tail -n +2 | cut -f2 | tr '\n' '|')"
fi

# a new RenkuOS window gets a Mac window; a click on the one behind it
# gives that one the focus, and the Mac's key window follows
home_token="$(awk 'NR > 1 && $2 == 1 && !/x-vnd\.Be-TSKB/ {print $1; exit}' < <(guest_windows))"
home_title0="$(guest_windows | awk -F'\t' -v t="$home_token" '{split($1, f, " ")} f[1] == t {print $4; exit}')"
guest 'open /boot/system' || true
sleep 6
after="$(notch windows | head -1 | cut -d' ' -f2)"
if [ "${after:-0}" -gt "${count:-0}" ]; then
	pass "a new RenkuOS window got a Mac window ($after now)"
else
	fail "a new RenkuOS window got no Mac window (${after:-?}, before ${count:-?})"
fi
if [ -n "$home_token" ]; then
	# its tab: the top of what its Mac window shows (the window opened
	# since covers the tab's lower part), past the close button at its left
	read -r hx hy <<<"$(notch windows | awk -v t="$home_token" 'NR > 1 && $1 == t {print int($7), int($8); exit}')"
	notch click "$(( ${hx:-0} + 40 ))" "$(( ${hy:-0} + 6 ))" >/dev/null
	sleep 4
	focused="$(guest_windows | awk 'NR > 1 && $2 == 1 {print $1; exit}')"
	NOW="$(notch windows)"
	key="$(awk 'NR > 1 && $6 == 1 {print $1; exit}' <<<"$NOW")"
	active="$(head -1 <<<"$NOW" | cut -d' ' -f9)"
	if [ "$focused" = "$home_token" ] && { [ "$key" = "$home_token" ] || [ "$active" = 0 ]; }; then
		[ "$active" = 0 ] && note "QEMU is not the active app here, so no Mac window is key"
		pass "a click on the window behind gave it the focus, and the Mac's key window followed"
	else
		fail "after the click: RenkuOS's focus ${focused:-none}, the Mac's key window ${key:-none}, wanted $home_token"
	fi
fi
section "a restart in seamless mode"
# the guest restarting (as the first boot does, 0046) takes renku_windows'
# connection away without a word: QEMU's window comes back for the boot,
# and seamless mode once the desktop is up again
seam_count() { notch windows | head -1 | cut -d' ' -f2; }
# each Mac window as big as its RenkuOS window times the Mac's visible part
# over RenkuOS's screen (within 2 points); "verbose" prints those that are not
frames_to_scale() {
	notch windows | awk -v verbose="${1:-}" '
		NR == 1 { vw = $5; vh = $6; sw = $7; sh = $8; next }
		sw > 0 && sh > 0 {
			ww = $9 * vw / sw; wh = $10 * vh / sh
			if ($4 - ww > 2 || ww - $4 > 2 || $5 - wh > 2 || wh - $5 > 2) {
				bad++
				if (verbose != "") printf "%s %sx%s, wanted %.0fx%.0f; ", $1, $4, $5, ww, wh
			}
		}
		END { exit bad > 0 || sw <= 0 }'
}
seam_gone() { [ "$(seam_count)" = 0 ]; }
seam_back() { [ "$(seam_count)" -ge 2 ] 2>/dev/null; }
guest '(sleep 1; shutdown -r) </dev/null >/dev/null 2>&1 &' || true
if wait_for 120 seam_gone; then
	if wait_for 900 seam_back && wait_for 300 desktop_up; then
		pass "after a restart RenkuOS's windows are the Mac's again ($(seam_count) of them)"
		# the first desktop after renku_grow_boot's restart is the one the
		# Welcome window waited for (0118): there, and then closed, not one
		# of the windows the checks below pick
		if guest 'test -x /system/apps/Welcome' 2>/dev/null; then
			if wait_for 120 welcome_shown; then
				pass "the Welcome window came up after the first restart"
				# open since before seamless came back, it stays put while
				# RenkuOS's screen takes the Mac's size: its Mac window
				# still follows the new scale (it kept the old one, many
				# times too big, cut to the screen's height)
				if wait_for 20 frames_to_scale; then
					pass "every Mac window has its RenkuOS window's size, to scale"
				else
					fail "a Mac window not to scale: $(frames_to_scale verbose)"
				fi
			else
				fail "no Welcome window after the first restart"
			fi
			close_welcome 30 || true
		fi
		# the windows are new ones after a restart, with new tokens: the home
		# folder's is found again by its title
		if [ -n "${home_title0:-}" ]; then
			for _ in 1 2 3 4 5 6 7 8 9 10; do
				t="$(guest_windows | awk -F'\t' -v n="$home_title0" '{split($1, f, " ")} $4 == n {print f[1]; exit}')"
				[ -n "$t" ] && { home_token="$t"; break; }
				sleep 3
			done
		fi
	else
		fail "seamless mode did not come back after a restart: $(notch windows | head -1)"
	fi
else
	fail "a restart left the Mac's windows as they were: $(notch windows | head -1)"
fi
section "titles and the Dock"
# who they are: titles, the Dock's icon, the Dock's menu
titles="$(notch windows | tail -n +2 | cut -f2 | tr '\n' '|')"
if grep -q "Deskbar" <<<"$titles" && [ -n "$(tr -d '|' <<<"$titles")" ]; then
	pass "the Mac windows carry RenkuOS's titles ($titles)"
else
	fail "the Mac windows' titles: '$titles'"
fi
DOCK="$(notch dock)"
read -r _ front_app icon_size _ <<<"$(head -1 <<<"$DOCK")"
if [ "$front_app" != "-" ] && [ "$icon_size" != none ]; then
	pass "the Dock shows the icon of the RenkuOS app in front ($front_app, $icon_size)"
else
	fail "the Dock's icon: $(head -1 <<<"$DOCK")"
fi
if grep -q "Tracker" <<<"$DOCK" && grep -q "Deskbar" <<<"$DOCK"; then
	pass "the Dock menu lists RenkuOS's applications and windows ($(( $(wc -l <<<"$DOCK") - 1 )) items)"
else
	fail "the Dock menu: $(tail -n +2 <<<"$DOCK" | tr '\n' '|')"
fi
# the name in bold in the Mac's menu bar: the RenkuOS application's in front
appname="$(notch appname | cut -d' ' -f2-)"
if [ "$appname" = "-" ]; then
	echo "skip  the menu bar's application name -- LaunchServices does not say it here"
elif [ -n "$appname" ] && [ "$appname" != qemu-system-aarch64 ]; then
	pass "the Mac's menu bar is named after the RenkuOS app in front ($appname)"
else
	fail "the Mac's menu bar is named '${appname:-?}', not after the RenkuOS app in front"
fi
section "a minimized window"
# a minimized window: in the Dock menu (marked), and back when chosen there
if [ -n "$home_token" ]; then
	home_title="$(guest_windows | awk -F'\t' -v t="$home_token" '{split($1, f, " ")} f[1] == t {print $4}')"
	guest "hey Tracker set Minimize of Window '$home_title' to true" >/dev/null 2>&1 || true
	sleep 4
	item="$(notch dock | tail -n +2 | awk -v t="$home_token" '$1 == t && $2 == 1 {print NR - 1 " " $3; exit}')"
	read -r index state <<<"$item"
	if [ "${state:-}" = -1 ]; then
		notch dockpick "$index" >/dev/null
		sleep 4
		if guest_windows | awk -v t="$home_token" '$1 == t && $2 == 1 {found = 1} END {exit !found}'; then
			pass "a minimized window is in the Dock menu, and back in front when chosen there"
		else
			fail "the window chosen in the Dock menu did not come back: $(guest_windows | tr '\n' '|')"
		fi
	else
		fail "the minimized window is not marked in the Dock menu ($(notch dock | tr '\n' '|'))"
	fi
fi
section "the Mac's menu bar (0080)"
# the Mac's menu bar shows the menus of the RenkuOS window in front, and an
# item chosen there is chosen in RenkuOS (0080): the folder window's
# Window > Close closes it
if [ -n "$home_token" ] && guest 'grep -q "menus %" /bin/renku_windows' 2>/dev/null; then
	guest "hey Tracker set Minimize of Window '$home_title' to false" >/dev/null 2>&1 || true
	menus_shown() { notch menubar | grep -qx '\* Window'; }
	if wait_for 60 menus_shown; then
		bar="$(notch menubar | tail -n +2 | tr '\n' '|')"
		notch choose "Window/Close" >/dev/null
		closed() { ! guest_windows | awk -v t="$home_token" '$1 == t {found = 1} END {exit !found}'; }
		if wait_for 30 closed; then
			pass "the Mac's menu bar shows RenkuOS's menus ($bar), and Window > Close closed the folder"
		else
			fail "Window > Close chosen on the Mac left the folder window open ($bar)"
		fi
	else
		fail "the Mac's menu bar does not show RenkuOS's menus: $(notch menubar | tr '\n' '|')"
	fi
else
	echo "skip  the Mac's menu bar (0080) -- an image from before it"
fi
section "dragging out (0081)"
# files dragged out of a seamless window, as if to the Finder (0081):
# renku_windows --drag-test drags a folder as Tracker would, and what the
# Mac's drag would drop is fetched from RenkuOS and unpacked
if guest 'grep -q "drag-test" /bin/renku_windows' 2>/dev/null; then
	guest 'mkdir -p /boot/home/drag-out && echo "renku drag out" > /boot/home/drag-out/note.txt' || true
	# (only the test program in the background, its output away from ssh's:
	# "cp && program &" puts the whole list there, and that shell holds
	# ssh's channel until the program ends, which it does not)
	guest 'cp /bin/renku_windows /tmp/renku-drag-test || exit 1
		/tmp/renku-drag-test --drag-test /boot/home/drag-out </dev/null >/dev/null 2>&1 &' || true
	drag_token() { notch windows | tail -n +2 | awk -F'\t' '$2 == "renku drag test" {split($1, f, " "); print f[1]; exit}'; }
	has_drag_window() { [ -n "$(drag_token)" ]; }
	if wait_for 60 has_drag_window; then
		rm -rf "$E2E_DIR/dragged" && mkdir -p "$E2E_DIR/dragged"
		started="$(notch dragout "$(drag_token)" "$E2E_DIR/dragged")"
		drag_done() { [ "$(notch dragresult)" != wait ]; }
		wait_for 120 drag_done || true
		result="$(notch dragresult)"
		if [ "$started" = ok ] && [ "${result%% *}" = ok ] \
			&& [ "$(cat "$E2E_DIR/dragged/drag-out/note.txt" 2>/dev/null)" = "renku drag out" ]; then
			pass "a folder dragged out of a seamless window arrives on the Mac (${result#ok })"
		else
			fail "dragging out: $started, $result; on the Mac: $(ls -R "$E2E_DIR/dragged" 2>&1 | tr '\n' ' ')"
		fi
	else
		fail "the drag test window did not come up: $(notch windows | tail -n +2 | cut -f2 | tr '\n' '|')"
	fi
	guest 'hey application/x-vnd.Renku-windows-drag-test quit' >/dev/null 2>&1 || true
else
	echo "skip  dragging out (0081) -- an image from before it"
fi
section "a covered window's own pixels (0095)"
# two RenkuOS windows, red under blue, the blue one over part of the red one
# (renku_windows --pixels-test): the red one's Mac window is red there too,
# its own pixels -- the Mac's windows need not be stacked as RenkuOS's are
if guest 'grep -q "pixels-test" /bin/renku_windows' 2>/dev/null; then
	guest 'cp /bin/renku_windows /tmp/renku-pixels-test || exit 1
		/tmp/renku-pixels-test --pixels-test </dev/null >/dev/null 2>&1 &' || true
	# the guest's line for a title: token, contents' l t r b, covered
	pixels_line() {
		guest_windows 2>/dev/null | awk -F'\t' -v t="$1" \
			'$4 == t {split($1, f, " "); print f[1], f[3], f[4], f[5], f[6], $5; exit}'
	}
	# which of the two RenkuOS has covered: the back one as a rule, but
	# the application's activation can bring its first window up again
	# (Build ISO run 49954664525) -- either way that one shows its own color
	covered=""
	one_covered() {
		local t
		for t in "renku pixels back" "renku pixels front"; do
			if [ "$(pixels_line "$t" | cut -d' ' -f6)" = 1 ]; then
				covered="$t"
				return 0
			fi
		done
		return 1
	}
	# the color at guest x y in what the back window's Mac window shows
	back_color() {
		local gx gy
		read -r gx gy <<<"$(notch windows | awk -v t="$back" 'NR > 1 && $1 == t {print int($7), int($8); exit}')"
		[ -n "$gx" ] && notch picture "$back" "$E2E_DIR/pixels-back.ppm" >/dev/null || return 1
		python3 -I - "$E2E_DIR/pixels-back.ppm" $(( x - gx )) $(( y - gy )) <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
fields, pos = [], 0
while len(fields) < 4:
    while data[pos:pos+1].isspace(): pos += 1
    end = pos
    while not data[end:end+1].isspace(): end += 1
    fields.append(data[pos:end]); pos = end
w, h, x, y = int(fields[1]), int(fields[2]), int(sys.argv[2]), int(sys.argv[3])
if not (0 <= x < w and 0 <= y < h): sys.exit(1)
print(*data[pos + 1 + (y * w + x) * 3:pos + 4 + (y * w + x) * 3])
PY
	}
	# red for the back window, blue for the front one
	own_color() {
		local r g b
		read -r r g b <<<"$(back_color)"
		if [ "$covered" = "renku pixels back" ]; then
			[ "${r:-0}" -gt 150 ] && [ "${b:-255}" -lt 100 ]
		else
			[ "${b:-0}" -gt 150 ] && [ "${r:-255}" -lt 100 ]
		fi
	}
	if wait_for 60 one_covered; then
		other="renku pixels front"
		[ "$covered" = "renku pixels back" ] || other="renku pixels back"
		read -r back bl bt br bb _ <<<"$(pixels_line "$covered")"
		read -r _ fl ft fr fb _ <<<"$(pixels_line "$other")"
		# a point of the back window's contents under the front one's
		x=$(( ( (bl > fl ? bl : fl) + (br < fr ? br : fr) ) / 2 ))
		y=$(( ( (bt > ft ? bt : ft) + (bb < fb ? bb : fb) ) / 2 ))
		if wait_for 60 own_color; then
			pass "a window covered in RenkuOS shows its own pixels there on the Mac (${covered#renku pixels }, at $x,$y)"
		else
			fail "the covered window (${covered#renku pixels }) shows $(back_color 2>&1 || echo nothing) at $x,$y, not its own color ($(notch pixels "$back"))"
		fi
	else
		fail "the pixels test windows: $(guest_windows 2>&1 | cut -f1,4,5 | tr '\n' '|')"
	fi
	guest 'hey application/x-vnd.Renku-windows-pixels-test quit' >/dev/null 2>&1 || true
else
	echo "skip  a covered window's own pixels (0095) -- an image from before it"
fi
section "two displays"
# two displays side by side, the second a Retina one: RenkuOS's screen spans
# both, in the second's pixels (800+800 points wide, 600 high, at 2x)
two="$(notch screens 0,0,800,600,1 800,0,800,600,2)"
if [ "$two" = "ok 3200x1200" ]; then
	spans() { [ "$(notch windows | head -1 | cut -d' ' -f7-8)" = "3200 1200" ]; }
	if wait_for 60 spans; then
		pass "with two displays RenkuOS's screen spans both, at the denser one's scale (3200x1200)"
	else
		fail "RenkuOS's screen did not follow two displays: $(notch windows | head -1)"
	fi
else
	fail "seamless on two displays: '$two'"
fi
back="$(notch screens)"
real_size() { [ "$(notch windows | head -1 | cut -d' ' -f7-8)" != "3200 1200" ]; }
wait_for 60 real_size || fail "RenkuOS's screen did not come back to the real display: $back, $(notch windows | head -1)"
if [ "$(notch seamless off)" = ok ] && [ "$(notch windows | head -1 | cut -d' ' -f2)" = 0 ]; then
	pass "leaving seamless puts QEMU's window back"
else
	fail "seamless did not end"
fi

section "full screen across two displays"
# --- full screen across displays (0112) --------------------------------------
# CI's runner has one display: the dylib is told of a second, 800x600
# points to the right of the real one, and QEMU's view goes into the
# overlay as full screen does (no Space of its own here). RenkuOS's screen
# spans both: the real display's part the size full screen proposes there
# (RENKU_RES), the other at that scale; the other display's window shows its
# part, a click in it lands there, and the Deskbar stays on the main one.
# Then the second display is unplugged.
ppm_diff() {	# $1 = screen, $2 = window, $3 $4 = where the window is: mean difference
	python3 -I - "$@" <<'PY'
import sys
def ppm(path):
    data = open(path, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos+1].isspace(): pos += 1
        end = pos
        while not data[end:end+1].isspace(): end += 1
        fields.append(int(data[pos:end]) if fields else data[pos:end]); pos = end
    return fields[1], fields[2], data[pos+1:]
sw, sh, screen = ppm(sys.argv[1])
ww, wh, window = ppm(sys.argv[2])
gx, gy = int(float(sys.argv[3])), int(float(sys.argv[4]))
total = count = 0
for y in range(0, wh, 5):
    for x in range(0, ww, 5):
        if not (0 <= gx + x < sw and 0 <= gy + y < sh): continue
        a = window[(y * ww + x) * 3:(y * ww + x) * 3 + 3]
        b = screen[((gy + y) * sw + gx + x) * 3:((gy + y) * sw + gx + x) * 3 + 3]
        total += sum(abs(p - q) for p, q in zip(a, b)); count += 3
print(round(total / max(count, 1), 1) if count else 999)
PY
}
guest_size() { guest_windows | head -1 | awk '{print $3 "x" $4}'; }
one_size="$(guest_size)"
HAS_0112=0
guest 'grep -qs renku_primary_screen /bin/renku_windows' && HAS_0112=1
qemu_window_size() { notch fsinfo | grep -o 'content=QemuCocoaView size=[0-9]*x[0-9]*' | head -1 | sed 's/.*size=//'; }
window_before="$(qemu_window_size)"
notch displays host right:800x600 >/dev/null
if [ "$(notch fullscreen on)" = ok ]; then
	SPAN="$(notch span)"
	read -r _ n span_w span_h hx hy hw hh <<<"$(head -1 <<<"$SPAN")"
	read -r _ ox oy ow oh <<<"$(sed -n 2p <<<"$SPAN")"
	if [ "${n:-0}" = 1 ] && [ "${hx:-}" = 0 ] && [ "${ox:-}" = "${hw:-}" ] \
		&& [ "$span_w" = $(( hw + ow )) ]; then
		pass "full screen spans a second display: RenkuOS's screen ${span_w}x${span_h}, the main display's part ${hw}x${hh}, the other's ${ow}x${oh} at $ox,$oy"
	else
		fail "full screen did not span a second display: $(tr '\n' '|' <<<"$SPAN")"
	fi
	spans_now() { [ "$(guest_size)" = "${span_w}x${span_h}" ]; }
	if [ "${n:-0}" = 1 ] && wait_for 120 spans_now; then
		pass "RenkuOS's screen switched to span both (${span_w}x${span_h})"
		sleep 5
		# the other display's window shows its part of the screen
		qmp screendump "$E2E_DIR/span-screen.ppm" || true
		sleep 1
		if [ "$(notch spanpicture 0 "$E2E_DIR/span-window.ppm" | cut -d' ' -f1)" = ok ]; then
			diff="$(ppm_diff "$E2E_DIR/span-screen.ppm" "$E2E_DIR/span-window.ppm" "$ox" "$oy")"
			if python3 -c "import sys; sys.exit(0 if $diff < 12 else 1)"; then
				pass "the second display's window shows its part of RenkuOS's screen (differs by $diff on average)"
			else
				fail "the second display's window does not show its part of RenkuOS's screen (differs by $diff on average)"
			fi
		else
			fail "the second display's window shows nothing: $(notch spanpicture 0 "$E2E_DIR/span-window.ppm")"
		fi
		if [ "$HAS_0112" = 1 ]; then
			# renku_windows was told where the main display is, and the
			# Deskbar went there (its corner would be the other display's)
			want="$span_w $span_h $hx $hy $(( hx + hw - 1 )) $(( hy + hh - 1 ))"
			told() { [ "$(guest 'cat ~/config/settings/renku_primary_screen' 2>/dev/null)" = "$want" ]; }
			deskbar_home() {
				guest_windows | awk -F'\t' -v l="$hx" -v t="$hy" -v r="$(( hx + hw - 1 ))" -v b="$(( hy + hh - 1 ))" \
					'$2 == "application/x-vnd.Be-TSKB" {split($1, f, " "); if (f[3] >= l && f[5] <= r && f[4] >= t && f[6] <= b) found = 1} END {exit !found}'
			}
			if wait_for 30 told && wait_for 60 deskbar_home; then
				pass "the Deskbar is on the main display's part ($(guest_windows | awk -F'\t' '$2 == "application/x-vnd.Be-TSKB" {split($1, f, " "); print f[3], f[4], f[5], f[6]; exit}'))"
			else
				fail "the Deskbar is not on the main display's part: told '$(guest 'cat ~/config/settings/renku_primary_screen' 2>&1)', want '$want'; Deskbar at $(guest_windows | awk -F'\t' '$2 == "application/x-vnd.Be-TSKB" {split($1, f, " "); print f[3], f[4], f[5], f[6]; exit}')"
			fi
		else
			echo "skip  the Deskbar on the main display's part (0112) -- an image from before it"
		fi
		# a click in the other display's window lands there: on a folder
		# window put there, which another window had the focus from
		# (the home folder's window, in front once opened: its title is the
		# home volume's name)
		guest 'open /boot/home' || true
		sleep 4
		home="$(guest_windows | awk 'NR > 1 && $2 == 1 && !/x-vnd\.Be-TSKB/ {print $1; exit}')"
		home_title="$(guest_windows | awk -F'\t' -v t="$home" '{split($1, f, " ")} f[1] == t {print $4; exit}')"
		l=$(( ox + 60 )); t=$(( oy + 80 )); r=$(( l + 300 )); b=$(( t + 200 ))
		guest "hey Tracker set Frame of Window '$home_title' to 'BRect($l,$t,$r,$b)'" >/dev/null 2>&1 || true
		guest 'open /boot/system' || true
		sleep 4
		moved="$(guest_windows | awk -F'\t' -v t="$home" '{split($1, f, " ")} f[1] == t {print f[3], f[4], f[5], f[6]; exit}')"
		read -r ml mt mr mb <<<"${moved:-0 0 0 0}"
		if [ -n "$home" ] && [ "$ml" -ge "$ox" ] 2>/dev/null; then
			fx="$(python3 -c "print((($ml + $mr) / 2 - $ox) / $ow)")"
			fy="$(python3 -c "print((($mt + $mb) / 2 - $oy) / $oh)")"
			sent="$(notch spanclick 0 "$fx" "$fy")"
			sleep 4
			focused="$(guest_windows | awk 'NR > 1 && $2 == 1 {print $1; exit}')"
			if [ "$focused" = "$home" ]; then
				pass "a click in the second display's window reached the window there ($sent, the window at $ml,$mt-$mr,$mb)"
			else
				fail "a click in the second display's window did not reach the window there: $sent, focus ${focused:-none}, wanted $home at $ml,$mt-$mr,$mb"
			fi
		else
			fail "no folder window on the second display's part (home ${home:-none} '${home_title:-}' at ${moved:-nowhere}, the part at $ox,$oy)"
		fi
	else
		fail "RenkuOS's screen did not switch to span both: $(guest_size), wanted ${span_w:-?}x${span_h:-?}"
	fi
	# the second display unplugged: back to one
	back="$(notch displays host | cut -d' ' -f1-2)"
	one_again() { [ "$(guest_size)" != "${span_w}x${span_h}" ]; }
	if [ "$back" = "ok 0" ] && wait_for 120 one_again; then
		pass "the second display unplugged, full screen is on one display again ($(guest_size))"
	else
		fail "full screen did not go back to one display: '$back', RenkuOS's screen $(guest_size)"
	fi
	if [ "$HAS_0112" = 1 ]; then
		forgotten() { guest 'test ! -e ~/config/settings/renku_primary_screen'; }
		wait_for 30 forgotten && pass "renku_windows forgot the main display's part" \
			|| fail "renku_windows still has the main display's part: $(guest 'cat ~/config/settings/renku_primary_screen' 2>&1)"
	fi
	[ "$(notch fullscreen off)" = ok ] || fail "QEMU's view did not leave the overlay"
	# QEMU fits its window to the guest's screen by shrinking it, and the
	# guest follows the window: out of full screen, the window as it was and
	# RenkuOS's screen its shape (640x480 at least)
	same_shape() { python3 -c "import sys; a, b = '$1'.split('x'), '$2'.split('x'); sys.exit(0 if abs(int(a[0]) / int(a[1]) - int(b[0]) / int(b[1])) < 0.02 else 1)" 2>/dev/null; }
	back_as_before() { [ "$(qemu_window_size)" = "$window_before" ] && same_shape "$(guest_size)" "$window_before"; }
	if [ -n "$window_before" ] && wait_for 60 back_as_before; then
		pass "out of full screen, QEMU's window is its size from before ($window_before points), RenkuOS's screen its shape ($(guest_size))"
	else
		fail "out of full screen, QEMU's window is $(qemu_window_size) points (before: ${window_before:-?}), RenkuOS's screen $(guest_size)"
	fi
else
	fail "QEMU's view did not go into the overlay"
fi
notch displays >/dev/null
note "(before: RenkuOS's screen $one_size)"

section "closing the window"
# --- closing the window saves the session -------------------------------------
notch close >/dev/null || true
if [ "$GPU_WANT" = virgl ]; then
	# (virgl's state does not migrate: the launcher shuts the guest down)
	if wait_launcher 300 && [ ! -f "$OVERLAY.vmstate" ]; then
		pass "closing the window shut the guest down (virgl: no session is saved)"
	else
		fail "closing the window did not shut the guest down: $(grep -E '^(suspend|shutdown):' "$LOG" | tail -2 | tr '\n' ' ')"
	fi
elif wait_launcher 300 && grep -q '^suspend:  saved' "$LOG" && [ -f "$OVERLAY.vmstate" ]; then
	pass "closing the window saved the session ($(grep '^suspend:  saved' "$LOG" | sed 's/.*saved (\([^)]*\)).*/\1/'))"
else
	fail "closing the window did not save the session: $(grep -E '^(suspend|shutdown):' "$LOG" | tail -2 | tr '\n' ' ')"
fi
LAUNCHER=""
start_guest || exit 1
if [ "$GPU_WANT" = virgl ]; then
	wait_for 300 desktop_up || true
	if wait_for 60 guest 'test -f /boot/home/e2e-window-drop.txt'; then
		pass "the next start booted afresh, the home folder kept"
	else
		fail "after a fresh boot the dropped file is gone"
	fi
elif grep -q '^resume:   picking up' "$LOG" && wait_for 60 guest 'test -f /boot/home/e2e-window-drop.txt'; then
	pass "the next start picked the session up"
else
	fail "the session was not picked up: $(grep '^resume:' "$LOG" | tr '\n' ' ')"
fi
qmp system_powerdown || true
# (RENKU_SNAPSHOT=0 here: no clean copy to look for) gone, and no session
# left to pick up, which only a shutdown from inside removes
if wait_launcher 240 && [ ! -f "$OVERLAY.vmstate" ]; then
	pass "the power button shut the guest down"
else
	fail "the guest did not shut down cleanly: launcher $(kill -0 "$LAUNCHER" 2>/dev/null && echo running || echo gone), session $([ -f "$OVERLAY.vmstate" ] && echo left || echo none); $(grep -E '^shutdown:' "$LOG" | tail -1)"
fi
LAUNCHER=""

# --- virgl by default, and where it goes to 2D --------------------------------
if [ "$GPU_AUTO" = 1 ]; then
	no_gl() { ! grep -q -- 'virtio-gpu-gl-pci' "$RENKU_SERIAL.qemu-args"; }
	gpu_lines() { grep -E '^(gpu|resume|suspend|shutdown):' "$LOG" | tr '\n' ' '; }
	power_off() {	# $1 = what
		qmp system_powerdown || true
		if wait_launcher 240; then
			pass "$1: the power button shut it down"
		else
			fail "$1: it did not shut down: $(gpu_lines)"
		fi
		LAUNCHER=""
	}

	section "a session saved in 2D, picked up in 2D once"
	export RENKU_GPU=2d
	start_guest || exit 1
	unset RENKU_GPU
	wait_for 300 desktop_up || fail "RENKU_GPU=2d: no desktop"
	notch close >/dev/null || true
	if wait_launcher 300 && grep -q '^suspend:  saved' "$LOG" && [ -f "$OVERLAY.vmstate" ]; then
		pass "RENKU_GPU=2d: closing the window saved the session"
	else
		fail "RENKU_GPU=2d: closing the window did not save the session: $(gpu_lines)"
	fi
	LAUNCHER=""
	start_guest || exit 1
	if grep -q '^resume:   picking up' "$LOG" && grep -q '^gpu:      2D this once' "$LOG" && no_gl \
			&& wait_for 60 guest 'test -f /boot/home/e2e-window-drop.txt'; then
		pass "by default, the session saved in 2D was picked up in 2D"
	else
		fail "by default, the session saved in 2D: $(gpu_lines)"
	fi
	notch close >/dev/null || true
	if wait_launcher 300 && [ ! -f "$OVERLAY.vmstate" ] && grep -q '^shutdown:' "$LOG"; then
		pass "... and closing the window then shut it down, saving none"
	else
		fail "... closing the window then: $(gpu_lines)"
	fi
	LAUNCHER=""

	section "virgl's QEMU that cannot open its display: 2D"
	export RENKU_GPU_TEST_FAIL=gl
	start_guest || exit 1
	unset RENKU_GPU_TEST_FAIL
	if grep -q '^gpu:      QEMU quit (status [0-9]*) before RenkuOS booted with virgl.* -- starting RenkuOS again in 2D' "$LOG" \
			&& no_gl && wait_for 300 desktop_up; then
		pass "a QEMU that could not open its OpenGL display: started again in 2D, said in a line"
	else
		fail "a QEMU that could not open its OpenGL display: $(gpu_lines)"
	fi
	power_off "2D after virgl's QEMU quit"

	section "virgl with no desktop: 2D"
	export RENKU_GPU_TEST_FAIL=desktop RENKU_GPU_DESKTOP_WAIT=30
	start_guest || exit 1
	unset RENKU_GPU_TEST_FAIL RENKU_GPU_DESKTOP_WAIT
	if wait_for "$BOOT_TIMEOUT" grep -q '^gpu:      RenkuOS did not reach its desktop with virgl in [0-9]*s -- starting RenkuOS again in 2D' "$LOG" \
			&& wait_for 120 no_gl && wait_for 600 desktop_up; then
		pass "no desktop with virgl: RenkuOS shut down and started again in 2D, said in a line"
	else
		fail "no desktop with virgl: $(gpu_lines)"
	fi
	grep -q '^shutdown:  *RenkuOS is shutting down' "$LOG" && note "(the virgl guest was shut down cleanly first)"
	power_off "2D after no desktop with virgl"
fi
COMPLETED=1
