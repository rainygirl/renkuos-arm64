#!/bin/bash
#
# Tests renku_webdavd (arm64-patch 0047) on the build machine itself: the
# server is plain POSIX, so it builds and runs on macOS and Linux as well as
# in the guest. Extracts the source from the patch, so what is tested is
# what goes into the image.
#
#   tests/webdavd.sh
#
# Covers what the Mac side relies on: the share behind its secret path, the
# old /RenkuOS/ path when the launcher offers no keys, the Host check, paths
# confined to the root (symbolic links out of it, ".."), and the shutdown
# and clock requests only with the control key (the clock one writes to a
# file here: the Mac's own clock is not for a test to set).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH="$DIR/arm64-patch/patches/0047-webdav-share-boot-volume.patch"
WORK="$(mktemp -d)"
PIDS=()
cleanup() {
	for p in "${PIDS[@]+"${PIDS[@]}"}"; do
		{ kill "$p" && wait "$p"; } 2>/dev/null || true
	done
	rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0
pass() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; FAILED=$((FAILED + 1)); }
expect() {	# $1 = description, $2 = expected, $3 = actual
	if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

# --- build -----------------------------------------------------------------
awk '/^diff --git a\/src\/bin\/renku_webdavd.cpp/ { f = 1; next }
	f && /^@@/ { s = 1; next }
	s && /^diff --git/ { exit }
	s { print substr($0, 2) }' "$PATCH" > "$WORK/renku_webdavd.cpp"
[ -s "$WORK/renku_webdavd.cpp" ] || { echo "renku_webdavd.cpp not found in $PATCH" >&2; exit 1; }
printf '#!/bin/sh\ntouch "%s/shutdown-ran"\n' "$WORK" > "$WORK/fake-shutdown"
chmod +x "$WORK/fake-shutdown"
CXX="${CXX:-c++}"
"$CXX" -std=c++17 -Wall -Wextra -Werror -O1 -pthread \
	-DSHUTDOWN_COMMAND="\"$WORK/fake-shutdown\"" \
	-DSET_TIME_FILE="\"$WORK/time-set\"" \
	-o "$WORK/webdavd" "$WORK/renku_webdavd.cpp"
pass "builds without warnings"

# --- fixtures --------------------------------------------------------------
ROOT="$WORK/root"
mkdir -p "$ROOT/sub" "$WORK/outside"
echo hello > "$ROOT/sub/a.txt"
echo secret > "$WORK/outside/secret.txt"
ln -s "$WORK/outside" "$ROOT/escape"
ln -s sub "$ROOT/inside-link"

SHARE_KEY="sharekey0123456789abcdef"
CONTROL_KEY="controlkey0123456789abcdef"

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

# What QEMU's guestfwd does in the real setup: answers each connection with
# the keys, one per line, then closes.
start_key_server() {	# $1 = port
	python3 - "$1" "$SHARE_KEY" "$CONTROL_KEY" <<'PYEOF' &
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(8)
while True:
    c, _ = s.accept()
    c.sendall(("%s\n%s\n" % (sys.argv[2], sys.argv[3])).encode())
    c.close()
PYEOF
	PIDS+=($!)
}

start_server() {	# $1 = port, $2 = key port
	"$WORK/webdavd" -p "$1" -r "$ROOT" -k "127.0.0.1:$2" 2>>"$WORK/webdavd.log" &
	PIDS+=($!)
	for _ in $(seq 1 50); do
		curl -s -o /dev/null -X OPTIONS "http://127.0.0.1:$1/" && return 0
		sleep 0.1
	done
	echo "renku_webdavd did not start" >&2
	cat "$WORK/webdavd.log" >&2
	exit 1
}

code() {	# curl args... -> HTTP status
	curl -s -o /dev/null -w '%{http_code}' "$@"
}

# --- a launcher that offers keys -------------------------------------------
take_port KEY_PORT
start_key_server "$KEY_PORT"
take_port PORT
start_server "$PORT" "$KEY_PORT"
BASE="http://127.0.0.1:$PORT"
SHARE="$BASE/$SHARE_KEY/RenkuOS"

expect "OPTIONS answers without the key (the launcher's readiness probe)" \
	200 "$(code -X OPTIONS "$BASE/RenkuOS/")"
expect "the old /RenkuOS/ path is gone once keys exist" \
	404 "$(code -X PROPFIND -H 'Depth: 0' "$BASE/RenkuOS/")"
expect "a wrong share key is refused" \
	404 "$(code -X PROPFIND -H 'Depth: 0' "$BASE/wrongkey0123456789abcdef/RenkuOS/")"
expect "the control key does not open the share" \
	404 "$(code -X PROPFIND -H 'Depth: 0' "$BASE/$CONTROL_KEY/RenkuOS/")"
expect "PROPFIND on the share" \
	207 "$(code -X PROPFIND -H 'Depth: 1' "$SHARE/")"
listing="$(curl -s -X PROPFIND -H 'Depth: 1' "$SHARE/")"
case "$listing" in
	*"/$SHARE_KEY/RenkuOS/sub/"*) pass "hrefs carry the share key" ;;
	*) fail "hrefs carry the share key" ;;
esac
case "$listing" in
	*escape*) fail "a link out of the root is left out of listings" ;;
	*) pass "a link out of the root is left out of listings" ;;
esac
case "$listing" in
	*inside-link*) pass "a link that stays inside the root is listed" ;;
	*) fail "a link that stays inside the root is listed" ;;
esac
expect "GET a file" hello "$(curl -s "$SHARE/sub/a.txt")"
expect "GET through a link that stays inside" hello "$(curl -s "$SHARE/inside-link/a.txt")"
expect "GET through a link out of the root is refused" \
	403 "$(code "$SHARE/escape/secret.txt")"
expect "PUT through a link out of the root is refused" \
	403 "$(code -X PUT --data-binary x "$SHARE/escape/new.txt")"
[ ! -e "$WORK/outside/new.txt" ] && pass "nothing was written outside" || fail "nothing was written outside"
expect "COPY to a destination out of the root is refused" \
	403 "$(code -X COPY -H "Destination: $SHARE/escape/copied.txt" "$SHARE/sub/a.txt")"
expect "\"..\" is refused" \
	404 "$(code --path-as-is "$SHARE/../RenkuOS/sub/a.txt")"
expect "PUT a file" 201 "$(code -X PUT --data-binary 'from the mac' "$SHARE/sub/b.txt")"
expect "...and it lands in the root" "from the mac" "$(cat "$ROOT/sub/b.txt")"
expect "MKCOL" 201 "$(code -X MKCOL "$SHARE/newdir")"
expect "MOVE inside the root" \
	201 "$(code -X MOVE -H "Destination: $SHARE/newdir/b.txt" "$SHARE/sub/b.txt")"
expect "a foreign Host is refused (DNS rebinding)" \
	403 "$(code -X PROPFIND -H 'Depth: 0' -H 'Host: evil.example' "$SHARE/")"

NOW="$(date +%s)"
expect "time without a key is refused" \
	403 "$(code -X POST "$BASE/.renku/time?s=$NOW")"
expect "time with the share key is refused" \
	403 "$(code -X POST -H "Authorization: Bearer $SHARE_KEY" "$BASE/.renku/time?s=$NOW")"
expect "time must be a POST" \
	405 "$(code -H "Authorization: Bearer $CONTROL_KEY" "$BASE/.renku/time?s=$NOW")"
for bad in "" "s=" "s=12x" "s=-5" "s=1000" "t=$NOW" "s=$NOW&x=1" "s=99999999999999999"; do
	expect "time refuses '$bad'" \
		400 "$(code -X POST -H "Authorization: Bearer $CONTROL_KEY" "$BASE/.renku/time?$bad")"
done
[ ! -e "$WORK/time-set" ] && pass "...none of which set the clock" || fail "...none of which set the clock"
expect "time with the control key" \
	204 "$(code -X POST -H "Authorization: Bearer $CONTROL_KEY" "$BASE/.renku/time?s=$NOW")"
expect "...sets the clock to it" "$NOW" "$(cat "$WORK/time-set" 2>/dev/null)"

expect "shutdown without a key is refused" \
	403 "$(code -X POST "$BASE/.renku/shutdown")"
expect "shutdown with the share key is refused" \
	403 "$(code -X POST -H "Authorization: Bearer $SHARE_KEY" "$BASE/.renku/shutdown")"
expect "shutdown must be a POST" \
	405 "$(code -H "Authorization: Bearer $CONTROL_KEY" "$BASE/.renku/shutdown")"
[ ! -e "$WORK/shutdown-ran" ] && pass "...none of which shut down" || fail "...none of which shut down"
expect "shutdown with the control key" \
	202 "$(code -X POST -H "Authorization: Bearer $CONTROL_KEY" "$BASE/.renku/shutdown")"
for _ in $(seq 1 30); do [ -e "$WORK/shutdown-ran" ] && break; sleep 0.1; done
[ -e "$WORK/shutdown-ran" ] && pass "...runs the shutdown command" || fail "...runs the shutdown command"

# --- a launcher from before the keys ---------------------------------------
rm -f "$WORK/shutdown-ran"
take_port PORT2
start_server "$PORT2" "$(free_port)"	# nothing listens on the key port
BASE2="http://127.0.0.1:$PORT2"
expect "no keys offered: the share stays at /RenkuOS/" \
	207 "$(code -X PROPFIND -H 'Depth: 0' "$BASE2/RenkuOS/")"
expect "no keys offered: confinement still applies" \
	403 "$(code "$BASE2/RenkuOS/escape/secret.txt")"
expect "no keys offered: shutdown is never served" \
	403 "$(code -X POST -H 'Authorization: Bearer anything' "$BASE2/.renku/shutdown")"
[ ! -e "$WORK/shutdown-ran" ] && pass "...and did not shut down" || fail "...and did not shut down"

echo
if [ "$FAILED" -gt 0 ]; then
	echo "$FAILED test(s) failed"
	exit 1
fi
echo "all tests passed"
