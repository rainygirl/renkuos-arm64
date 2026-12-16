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

free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}
SHARE_PORT="$(free_port)"
SSH_PORT="$(free_port)"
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
	-o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1)
guest() { "${SSH[@]}" "$@"; }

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
