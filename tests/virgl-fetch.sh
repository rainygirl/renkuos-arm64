#!/bin/bash
#
# The QEMU with virgl as a release publishes it, fetched as the launcher
# fetches it (tools/qemu-virgl/fetch.sh, tools/release-sums.sh), from
# "releases" this test makes on the disk and signs with a key of its own
# (RENKU_RELEASE_TEST_PUBKEY, taken only from a file:// release):
#
#   - the bundle: self-contained (otool -L names nothing outside it or the
#     system), with LICENSES/ for each part and SOURCES;
#   - fetched, checked, unpacked, it runs and has virtio-gpu-gl-pci; asked
#     again, nothing is downloaded;
#   - a tarball that is not the one the signed list gives, a list signed
#     with another key, a release without the bundle: not taken (the one
#     already here kept, if any; else none);
#   - the test key is not taken from a release over http(s);
#   - a ./qemu-virgl of one's own is used as it is, never replaced;
#   - run-qemu-renku-arm64.sh with RENKU_GPU=virgl, and by default: takes
#     the fetched one, or says it goes on in 2D when there is none; with
#     RENKU_GPU=2d, --gpu=2d, --headless, or a session saved in
#     2D to pick up, 2D and nothing fetched (stopped before QEMU starts: no
#     live medium is given).
#
#   tests/virgl-fetch.sh path/to/qemu-virgl-macos-arm64.tar.gz
#
# A Mac with Apple silicon and macOS 15 or later; opens no window, touches
# nothing outside its own temporary directory.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARBALL="${1:?usage: tests/virgl-fetch.sh path/to/qemu-virgl-macos-arm64.tar.gz}"
TARBALL="$(cd "$(dirname "$TARBALL")" && pwd)/$(basename "$TARBALL")"
[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || { echo "skip  a Mac with Apple silicon only"; exit 0; }

T="$(mktemp -d "${TMPDIR:-/tmp}/virgl-fetch.XXXXXX")"
T="$(cd "$T" && pwd)"	# (TMPDIR's own trailing /)
SERVER=""
cleanup() {
	[ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null || true
	rm -rf "$T"
}
trap cleanup EXIT
FAILED=0
pass() { echo "ok    $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }

ASSET=qemu-virgl-macos-arm64.tar.gz
FETCH="$DIR/tools/qemu-virgl/fetch.sh"
mkdir -p "$T/keys" "$T/rel"
for k in test other; do
	openssl ecparam -name prime256v1 -genkey -noout -out "$T/keys/$k.pem"
	openssl ec -in "$T/keys/$k.pem" -pubout -out "$T/keys/$k.pub" 2>/dev/null
done
# release TAG KEY [TARBALL]: a release on the disk with the bundle, its
# SHA256SUMS signed with KEY (and TARBALL published in its place, if given)
release() {
	local d="$T/rel/$1"
	mkdir -p "$d"
	cp "$TARBALL" "$d/$ASSET"
	(cd "$d" && shasum -a 256 "$ASSET" > SHA256SUMS)
	openssl dgst -sha256 -sign "$T/keys/$2.pem" -out "$d/SHA256SUMS.sig" "$d/SHA256SUMS"
	[ -z "${3:-}" ] || cp "$3" "$d/$ASSET"
}
export RENKU_RELEASE_DOWNLOAD="file://$T/rel" RENKU_RELEASE_TEST_PUBKEY="$T/keys/test.pub"

# ---- the bundle itself
mkdir -p "$T/look"
tar -C "$T/look" -xzf "$TARBALL"
B="$T/look/qemu-virgl"
outside="$(otool -L "$B"/bin/* "$B"/lib/*.dylib 2>/dev/null | grep -v ':$' | awk '{print $1}' \
	| grep -v -E '^(@rpath/|@loader_path/|@executable_path/|/System/|/usr/lib/)' | sort -u || true)"
[ -z "$outside" ] && pass "bundle: every library it links is in it or the system's" \
	|| fail "bundle: links outside itself: $(echo $outside)"
for part in qemu virglrenderer libepoxy angle homebrew; do
	[ -n "$(ls -A "$B/LICENSES/$part" 2>/dev/null)" ] || { fail "bundle: no LICENSES/$part"; continue; }
done
[ -d "$B/LICENSES" ] && pass "bundle: LICENSES/ ($(find "$B/LICENSES" -type f | wc -l | tr -d ' ') files: $(ls "$B/LICENSES" | tr '\n' ' '))"
grep -q '^qemu .*GPL-2.0' "$B/SOURCES" && pass "bundle: SOURCES names QEMU's source" || fail "bundle: SOURCES has no QEMU source"
rm -rf "$T/look"

# ---- fetched, and fetched again
release 2099.01.01.1 test
out="$(bash "$FETCH" 2099.01.01.1 "$T/a" 2> "$T/err")" && rc=0 || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$T/a/qemu-virgl" ] \
		&& [ "$(cat "$out/.release")" = "2099.01.01.1 $(shasum -a 256 "$TARBALL" | cut -d' ' -f1)" ] \
		&& "$out/bin/qemu-system-aarch64" -device help | grep -q '"virtio-gpu-gl-pci"'; then
	pass "fetched, checked against the signed list, and it runs with virtio-gpu-gl-pci ($("$out/bin/qemu-system-aarch64" --version | head -1))"
else
	fail "fetch ($rc, $out): $(cat "$T/err")"
fi
out="$(bash "$FETCH" 2099.01.01.1 "$T/a" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$out" = "$T/a/qemu-virgl" ] && ! grep -q downloading "$T/err" \
	&& pass "asked again: the one here, nothing downloaded" || fail "asked again ($rc): $(cat "$T/err")"
# a release with the same bundle: still nothing downloaded
release 2099.01.01.2 test
out="$(bash "$FETCH" 2099.01.01.2 "$T/a" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 0 ] && ! grep -q downloading "$T/err" \
	&& pass "a newer release with the same bundle: nothing downloaded" || fail "same bundle, newer release ($rc): $(cat "$T/err")"

# ---- not taken
head -c 4096 /dev/urandom >> "$T/other.tar.gz"
cat "$TARBALL" >> "$T/other.tar.gz"
release 2099.01.01.3 test "$T/other.tar.gz"
out="$(bash "$FETCH" 2099.01.01.3 "$T/b" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/b/qemu-virgl" ] && grep -q 'not the one released' "$T/err" \
	&& pass "a tarball other than the signed list's: not taken" || fail "tampered tarball taken ($rc): $(cat "$T/err")"
# (one whose list names another bundle than the one here, and publishes
# something else again)
mkdir -p "$T/rel/2099.01.01.6"
(cd "$T/rel/2099.01.01.6" && echo "$(shasum -a 256 < "$T/other.tar.gz" | cut -d' ' -f1)  $ASSET" > SHA256SUMS)
openssl dgst -sha256 -sign "$T/keys/test.pem" -out "$T/rel/2099.01.01.6/SHA256SUMS.sig" "$T/rel/2099.01.01.6/SHA256SUMS"
cp "$TARBALL" "$T/rel/2099.01.01.6/$ASSET"
out="$(bash "$FETCH" 2099.01.01.6 "$T/a" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(cut -d' ' -f1 "$T/a/qemu-virgl/.release")" = 2099.01.01.1 ] && grep -q 'keeping the one here' "$T/err" \
	&& pass "... and the one already here is kept" || fail "tampered, with one here ($rc): $(cat "$T/err")"
release 2099.01.01.4 other
out="$(bash "$FETCH" 2099.01.01.4 "$T/c" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/c/qemu-virgl" ] \
	&& pass "a list signed with another key: not taken" || fail "list signed with another key taken ($rc): $(cat "$T/err")"
mkdir -p "$T/rel/2099.01.01.5"
out="$(bash "$FETCH" 2099.01.01.5 "$T/c" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 1 ] && pass "a release without it: none" || fail "a release without it ($rc): $(cat "$T/err")"

# ---- the test key, over http: not taken
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$T/rel" >/dev/null 2>&1 &
SERVER=$!
for _ in $(seq 1 50); do curl -fs -o /dev/null "http://127.0.0.1:$port/2099.01.01.1/SHA256SUMS" && break; sleep 0.2; done
rc=0
RENKU_RELEASE_DOWNLOAD="http://127.0.0.1:$port" bash "$DIR/tools/release-sums.sh" 2099.01.01.1 "$ASSET" >/dev/null 2>"$T/err" || rc=$?
[ "$rc" = 1 ] && pass "the test key is not taken from a release over http" || fail "test key taken over http ($rc)"
kill "$SERVER" 2>/dev/null || true
wait "$SERVER" 2>/dev/null || true
SERVER=""

# ---- a QEMU of one's own
mkdir -p "$T/own"
cp -R "$T/a/qemu-virgl" "$T/own/qemu-virgl"
rm "$T/own/qemu-virgl/.release"
touch "$T/own/qemu-virgl/mine"
out="$(bash "$FETCH" 2099.01.01.1 "$T/own" 2> "$T/err")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ -f "$T/own/qemu-virgl/mine" ] && ! grep -q downloading "$T/err" \
	&& pass "a ./qemu-virgl of one's own: used as it is" || fail "own QEMU ($rc): $(cat "$T/err")"

# ---- the launcher (stops at the missing live medium, before QEMU)
launch() {	# release cache gpu [options] -> its output
	local rel="$1" cache="$2" gpu="$3"
	shift 3
	env ${gpu:+RENKU_GPU="$gpu"} RENKU_VIRGL_RELEASE="$rel" RENKU_VIRGL_CACHE="$cache" \
		RENKU_ISO="$T/none.iso" RENKU_DISK="$T/run/vm.img" RENKU_QMP="$T/run/qmp" \
		RENKU_SERIAL="$T/run/serial.log" RENKU_SSH_PORT="$port" RENKU_SHARE_PORT="$((port + 1))" \
		RENKU_REPORT_DIR="$T/run/reports" \
		"$DIR/run-qemu-renku-arm64.sh" --live "$@" 2>&1 || true
}
gpu_lines() { grep -E '^(gpu|qemu-virgl|resume):' <<<"$1" | tr '\n' ' '; }
mkdir -p "$T/run"
out="$(launch 2099.01.01.1 "$T/d" virgl)"
grep -q "^gpu:      QEMU with virgl: $T/d/qemu-virgl (2099.01.01.1)" <<<"$out" \
	&& pass "the launcher fetches it and takes it" || fail "launcher: $(gpu_lines "$out")"
out="$(launch 2099.01.01.4 "$T/e" virgl)"
grep -q "^gpu:      no QEMU with virgl .* in 2D" <<<"$out" \
	&& pass "the launcher goes on in 2D when there is none" || fail "launcher, none: $(gpu_lines "$out")"
# virgl by default (RENKU_GPU unset, or auto), with QEMU's window
out="$(launch 2099.01.01.1 "$T/f" "")"
grep -q "^gpu:      QEMU with virgl: $T/f/qemu-virgl (2099.01.01.1)" <<<"$out" \
	&& pass "by default the launcher takes virgl" || fail "launcher, default: $(gpu_lines "$out")"
out="$(launch 2099.01.01.1 "$T/f2" auto)"
grep -q "^gpu:      QEMU with virgl: $T/f2/qemu-virgl" <<<"$out" \
	&& pass "RENKU_GPU=auto: virgl" || fail "launcher, auto: $(gpu_lines "$out")"
out="$(launch 2099.01.01.4 "$T/g" "")"
grep -q "^gpu:      no QEMU with virgl .* in 2D" <<<"$out" \
	&& pass "by default, without a QEMU with virgl: 2D, said in a line" || fail "launcher, default without: $(gpu_lines "$out")"
# ... but not where it is 2D: RENKU_GPU=2d, --gpu=2d, --headless (not
# --install, which would build the missing ISO)
for how in "2d" "--gpu=2d" "--headless"; do
	case "$how" in
		--*) out="$(launch 2099.01.01.1 "$T/h" "" "$how")" ;;
		*) out="$(launch 2099.01.01.1 "$T/h" "$how")" ;;
	esac
	[ ! -e "$T/h/qemu-virgl" ] && ! grep -q '^gpu:' <<<"$out" \
		&& pass "$how: 2D, nothing fetched" || fail "$how: $(gpu_lines "$out")"
done
# a session saved in 2D: picked up in 2D, not with virgl (this one is
# incomplete, and thrown away, but the run stays 2D)
: > "$T/run/renku-arm64-live-overlay.qcow2.vmstate"
out="$(launch 2099.01.01.1 "$T/i" "")"
[ ! -e "$T/i/qemu-virgl" ] && grep -q '^resume:   the saved session is not used: it is incomplete' <<<"$out" \
	&& pass "by default, with a session saved in 2D: 2D for it" || fail "a saved session: $(gpu_lines "$out")"
# with RENKU_GPU=virgl one is not used, and the message says why
: > "$T/run/renku-arm64-live-overlay.qcow2.vmstate"
: > "$T/run/renku-arm64-live-overlay.qcow2.vmstate.info"
out="$(launch 2099.01.01.1 "$T/d" virgl)"
grep -q '^resume:   the saved session is not used: RenkuOS starts with virgl' <<<"$out" \
	&& [ ! -e "$T/run/renku-arm64-live-overlay.qcow2.vmstate" ] \
	&& pass "RENKU_GPU=virgl: a saved session is not used, and it says why" || fail "virgl, saved session: $(gpu_lines "$out")"

[ "$FAILED" = 0 ] && echo "all passed" || { echo "some failed"; exit 1; }
