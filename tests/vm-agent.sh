#!/usr/bin/env bash
# vm_agent (arm64-patch 0083-0086) from the host: RenkuOS under a SPICE
# client such as UTM, as RenkuOS's own launcher never runs it.
#
#   tests/vm-agent.sh path/to/renku-arm64-live.iso
#
# Boots the ISO headless through run-qemu-renku-arm64.sh with SPICE's agent
# and WebDAV ports on UNIX sockets (RENKU_AGENT_SOCKETS); tests/vm-agent/
# vm_agent_test.py plays the client (air/OS's test, with a shared folder
# added): text and pictures both ways, a file dropped onto the window, files
# copied on the host pasted in RenkuOS, and the client's shared folder as
# /Mac, read and written. The launcher's own clipboard and Mac folder are
# off, so all of it goes through vm_agent. Pictures need Pillow (skipped
# without it).
#
# Environment: BOOT_TIMEOUT (default 900), VM_AGENT_DIR, RENKU_*.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/vm-agent.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ -f "$ISO" ] || { echo "no such ISO: $ISO" >&2; exit 1; }
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
E2E_DIR="${VM_AGENT_DIR:-$(mktemp -d)}"
mkdir -p "$E2E_DIR"
# (a UNIX socket's path is short: its own folder under /tmp)
SOCKETS="$(mktemp -d /tmp/rva.XXXXXX)"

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
SHARE_KEY="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"

export RENKU_ISO="$ISO"
export RENKU_DISK="$E2E_DIR/vm.img"
export RENKU_QMP="$SOCKETS/qmp" RENKU_SERIAL="$E2E_DIR/serial.log"
export RENKU_SHARE=0 RENKU_SHARE_PORT="$SHARE_PORT" RENKU_SSH_PORT="$SSH_PORT"
export RENKU_SHARE_KEY="$SHARE_KEY"
export RENKU_RES="${RENKU_RES:-1280x800}" RENKU_MEM="${RENKU_MEM:-4096}" RENKU_AUDIO=none
export RENKU_RESUME=0 RENKU_CLIPBOARD=0 RENKU_MAC_FOLDER=0 RENKU_PRINTERS=0
export RENKU_AGENT_SOCKETS="$SOCKETS"
ARGS=(--live --headless)
[ "${RENKU_TCG:-0}" = "1" ] && ARGS+=(--tcg)
SHARE="http://127.0.0.1:$SHARE_PORT/$SHARE_KEY/RenkuOS"

KEY="$E2E_DIR/id_ed25519"
rm -f "$KEY" "$KEY.pub"
ssh-keygen -q -t ed25519 -N '' -C renku-vm-agent -f "$KEY"
SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no
	-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5
	-o BatchMode=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=3
	-p "$SSH_PORT" baron@127.0.0.1)
# (a command that never comes back is ended: the test goes on)
guest() { timeout "${GUEST_LIMIT:-180}" "${SSH[@]}" "$@"; }

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; }
pass() { echo "ok    $*"; }

LOG="$E2E_DIR/launcher.log"
"$DIR/run-qemu-renku-arm64.sh" "${ARGS[@]}" >"$LOG" 2>&1 &
LAUNCHER=$!
# the client at once: vm_agent looks for it when the desktop starts
BOOT_WAIT="$BOOT_TIMEOUT" python3 -I "$DIR/tests/vm-agent/vm_agent_test.py" "$SOCKETS" "${SSH[@]}" \
	>"$E2E_DIR/vm_agent_test.log" 2>&1 &
CLIENT=$!

finish() {
	# (VM_AGENT_HOLD=<file>: the guest stays up until that file is gone, to
	# look into it -- SSH: the key and port in launcher.log's directory)
	if [ -n "${VM_AGENT_HOLD:-}" ]; then
		echo "holding: rm $VM_AGENT_HOLD to end (ssh -i $KEY -p $SSH_PORT baron@127.0.0.1)"
		while [ -e "$VM_AGENT_HOLD" ] && kill -0 "$LAUNCHER" 2>/dev/null; do sleep 2; done
	fi
	kill "$CLIENT" 2>/dev/null || true
	if kill -0 "$LAUNCHER" 2>/dev/null; then
		kill -TERM "$LAUNCHER" 2>/dev/null || true
		for _ in $(seq 1 120); do kill -0 "$LAUNCHER" 2>/dev/null || break; sleep 1; done
		kill -TERM "$LAUNCHER" 2>/dev/null || true
	fi
	wait "$LAUNCHER" 2>/dev/null || true
	echo
	echo "--- launcher log ($LOG)"
	cat "$LOG"
	echo "--- serial log, last 40 lines"
	tail -n 40 "$RENKU_SERIAL" 2>/dev/null || true
	rm -rf "$SOCKETS"
	echo
	[ "$FAILED" = 0 ] && echo "vm_agent test passed" || echo "vm_agent test FAILED"
	exit "$FAILED"
}
trap finish EXIT

# --- up, and SSH with this test's key (tests/ssh-login.sh) -------------------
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
[ "$up" = 1 ] || { fail "the guest did not come up within ${BOOT_TIMEOUT}s"; exit 1; }
pass "up after $(( $(date +%s) - start ))s"
# shellcheck source=tests/ssh-login.sh
. "$DIR/tests/ssh-login.sh"
for _ in $(seq 1 20); do put_key && break; sleep 3; done
if ! ssh_login 600 "ssh with the test's key" 1; then
	fail "no SSH login"
	exit 1
fi
if ! guest 'test -x /system/servers/vm_agent && test -x /bin/vm_cliptool'; then
	echo "skip  no vm_agent in this image (from before 0085)"
	kill "$CLIENT" 2>/dev/null || true
	exit 0
fi

# --- the client's checks -----------------------------------------------------
status=0
wait "$CLIENT" || status=$?
sed -e 's/^PASS /ok    /' -e 's/^FAIL /FAIL  /' "$E2E_DIR/vm_agent_test.log"
if [ "$status" != 0 ]; then
	FAILED=1
	echo "      vm_agent's syslog lines:"
	guest 'grep -i "vm_agent" /var/log/syslog | tail -n 30' 2>&1 | sed 's/^/      /' || true
fi

# --- Clipper (0089): what is copied goes in its history -----------------------
if ! guest 'test -x /system/apps/Clipper'; then
	echo "skip  Clipper: not in this image (from before 0089)"
else
	guest 'test -e /system/add-ons/input_server/filters/clipper_shortcuts && test -e /system/add-ons/input_server/devices/clipper_paste' \
		&& pass "Clipper's input_server add-ons are there" || fail "Clipper's input_server add-ons are missing"
	guest '(/system/apps/Clipper >/dev/null 2>&1 &) ; sleep 4' || true
	mark="clipper-$(od -An -tx1 -N6 /dev/urandom | tr -d ' \n')"
	guest "vm_cliptool set-text $mark" >/dev/null 2>&1 || true
	seen=0
	for _ in $(seq 1 10); do
		sleep 1
		guest "grep -aqs $mark ~/config/settings/Clipper/history" && { seen=1; break; }
	done
	[ "$seen" = 1 ] && pass "a copied text is in Clipper's saved history" \
		|| fail "Clipper did not keep what was copied"
	guest 'ps | grep -q /system/apps/Clipper' && pass "Clipper runs in the background" || fail "Clipper is not running"
fi

# --- an SMB share (0088), where the caller runs a server ----------------------
# SMB_PORT, SMB_SHARE, SMB_USER, SMB_PASS, SMB_DIR: a Samba (or any SMB2/3)
# server on this machine's 127.0.0.1:$SMB_PORT, the guest's 10.0.2.2, sharing
# SMB_DIR (CI starts one, .github/workflows/build.yml).
if [ -z "${SMB_PORT:-}" ]; then
	echo "skip  SMB share (no SMB_PORT)"
elif ! guest 'test -e /system/add-ons/userlandfs/smbfs'; then
	echo "skip  SMB share: no smbfs in this image (from before 0088)"
else
	echo "from the Mac's side $(date)" > "$SMB_DIR/from-host.txt"
	opts="smbfs server=10.0.2.2:$SMB_PORT share=$SMB_SHARE user=$SMB_USER password=$SMB_PASS name=TestShare"
	if guest "mkdir -p /tmp/smb && mount -t userlandfs -p '$opts' /tmp/smb" 2>&1; then
		pass "smbfs mounted //10.0.2.2:$SMB_PORT/$SMB_SHARE"
		got="$(guest 'cat /tmp/smb/from-host.txt' 2>&1 || true)"
		[ "$got" = "$(cat "$SMB_DIR/from-host.txt")" ] && pass "a file on the share read" \
			|| fail "a file on the share read as: $got"
		guest 'head -c 3000000 /dev/urandom > /tmp/smb-big && cp /tmp/smb-big /tmp/smb/big.bin && sync && md5sum /tmp/smb-big | cut -c1-32' \
			> "$E2E_DIR/smb-md5" 2>&1 || true
		sleep 2
		want="$(cat "$E2E_DIR/smb-md5")"
		have="$(md5sum "$SMB_DIR/big.bin" 2>/dev/null | cut -c1-32)"
		[ -n "$want" ] && [ "$want" = "$have" ] && pass "3 MB written to the share, the same on the server" \
			|| fail "a file written to the share: $want here, $have on the server"
		guest 'mkdir /tmp/smb/folder && mv /tmp/smb/big.bin /tmp/smb/folder/ && ls /tmp/smb/folder' >/dev/null 2>&1 || true
		[ -f "$SMB_DIR/folder/big.bin" ] && pass "a folder made and a file moved into it" \
			|| fail "mkdir/mv on the share"
		guest 'rm -r /tmp/smb/folder' >/dev/null 2>&1 || true
		[ ! -e "$SMB_DIR/folder" ] && pass "removed from the share" || fail "rm -r on the share"
		echo "changed on the server" > "$SMB_DIR/later.txt"
		seen=0
		for _ in $(seq 1 15); do
			guest 'cat /tmp/smb/later.txt' 2>/dev/null | grep -q "changed on the server" && { seen=1; break; }
			sleep 2
		done
		[ "$seen" = 1 ] && pass "a file added on the server shows up" || fail "a file added on the server never showed"
		guest 'unmount /tmp/smb' && pass "unmounted" || fail "unmount /tmp/smb"
	else
		fail "mount -t userlandfs smbfs"
		guest 'grep -i "smbfs\|userlandfs" /var/log/syslog | tail -n 20' 2>&1 | sed 's/^/      /' || true
	fi
fi
