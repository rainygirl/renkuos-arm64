# shellcheck shell=bash
# SSH into the guest with a test's own key, put in through the share.
# Sourced by tests/desktop-e2e.sh and tests/window-e2e.sh; not run on its own.
#
# The share answering says nothing about sshd: on a new overlay
# data/launch/sshd first runs ssh-keygen -A (0016), which under TCG takes
# from seconds to minutes, and then waits for package_daemon to add sshd's
# privilege separation user, and only then execs sshd. A fixed window for
# the login failed now and then (Build ISO run 49471460213, passed on a
# rerun), with nothing to say whether sshd was not up yet, refused the key,
# or the key never got there. So: the key is put until the share has it,
# sshd's banner is waited for, then a login, each within its own bound, and
# a failure says which of them never came.
#
# Wants SHARE, KEY, SSH_PORT and E2E_DIR set, guest (ssh with $KEY) and pass
# defined. ssh_diagnose_more, if the test defines it, says what else it can
# when no login came (QEMU's status, a screendump).

SSH_ERR="$E2E_DIR/ssh-login.err"
AUTH_KEYS="config/settings/ssh/authorized_keys"

put_key() {
	curl -fs -m 10 -X MKCOL "$SHARE/config/settings/ssh/" >/dev/null 2>&1 || true
	curl -fs -m 10 -T "$KEY.pub" "$SHARE/$AUTH_KEYS" >/dev/null
}
key_on_share() { [ "$(curl -fs -m 10 "$SHARE/$AUTH_KEYS" 2>/dev/null)" = "$(cat "$KEY.pub")" ]; }

# QEMU's usermode network accepts a connection to the forwarded port
# whether or not anything listens in the guest: only sshd's banner says it
# is there
ssh_banner() {
	python3 -I - "$SSH_PORT" <<'PY'
import socket, sys
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=10)
    s.settimeout(10)
    banner = s.recv(64)
except OSError:
    sys.exit(1)
sys.exit(0 if banner.startswith(b"SSH-") else 1)
PY
}

ssh_diagnose() {	# $1 = seconds since the wait began, $2 = when sshd answered
	if [ -n "$2" ]; then
		echo "      sshd: answered (SSH banner) after $2s, but no login since"
	else
		echo "      sshd: no SSH banner on port $SSH_PORT within $1s (not listening: host keys"
		echo "            or its privsep user not there yet, or sshd did not start or stay up)"
	fi
	echo "      last ssh error: $(tail -n 3 "$SSH_ERR" 2>/dev/null | tr '\n' ' ')"
	local got
	got="$(curl -s -m 10 -w '\n%{http_code}' "$SHARE/$AUTH_KEYS" 2>&1)"
	echo "      $AUTH_KEYS on the share: HTTP $(tail -n 1 <<<"$got"), $(key_on_share \
		&& echo "this run's key" || echo "NOT this run's key: $(sed '$d' <<<"$got" | head -c 200 | tr '\n' ' ')")"
	echo "      config/settings/ssh on the share: $(curl -s -m 10 -X PROPFIND -H 'Depth: 1' \
		"$SHARE/config/settings/ssh/" 2>&1 | grep -o '<[^>]*href>[^<]*' | sed 's/.*>//' | tr '\n' ' ')"
	if declare -F ssh_diagnose_more >/dev/null; then ssh_diagnose_more; fi
}

ssh_login() {	# $1 = seconds, $2 = the check's name, $3 = 1: put the key again when refused
	local start now banner_at=""
	start=$(date +%s)
	: > "$SSH_ERR"
	while now=$(date +%s); [ $((now - start)) -lt "$1" ]; do
		[ -n "$banner_at" ] || { ssh_banner && banner_at=$((now - start)); } || true
		if [ -n "$banner_at" ]; then
			if guest true 2>"$SSH_ERR" </dev/null; then
				pass "$2 (sshd answered after ${banner_at}s, login after $(( $(date +%s) - start ))s)"
				return 0
			fi
			if [ "${3:-0}" = 1 ] && grep -q 'Permission denied' "$SSH_ERR" && ! key_on_share; then
				echo "      sshd refused the key and the share does not have it: putting it again"
				put_key || true
			fi
		fi
		sleep 3
	done
	ssh_diagnose "$(( $(date +%s) - start ))" "$banner_at"
	return 1
}

# The Welcome window (arm64-patch 0118) comes up once on the first desktop
# of a home folder, and a test that picks or counts windows wants it gone:
# close_welcome waits (at most $1 s, default 120) for it to have been shown
# -- it writes ~/config/settings/renku/welcome as it shows the window --
# and quits it. True at once for an image without it; false when it never
# came.
# On a new overlay renku_grow_boot (0046) asks, in an alert, to restart,
# and Welcome waits for the desktop after that: then there is none to close.
welcome_shown() { guest 'test -f /boot/home/config/settings/renku/welcome' 2>/dev/null; }
grow_restart_pending() {
	local p
	p="$(guest ps 2>/dev/null)" && grep -q renku_grow_boot <<<"$p" && grep -q alert <<<"$p"
}
close_welcome() {
	local limit="${1:-120}" waited=0
	guest 'test -x /system/apps/Welcome' 2>/dev/null || return 0
	until welcome_shown; do
		grow_restart_pending && return 0
		[ "$waited" -lt "$limit" ] || return 1
		sleep 2
		waited=$((waited + 2))
	done
	guest 'hey application/x-vnd.Renku-Welcome quit' >/dev/null 2>&1 \
		|| guest 'kill Welcome' >/dev/null 2>&1 || true
	sleep 1
	return 0
}
