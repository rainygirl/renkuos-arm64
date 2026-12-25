#!/bin/bash
#
# What a download shows (tools/progress.pl): in a log (not a terminal) a few
# plain lines -- the size, how far, the time left -- with no carriage
# returns or terminal escapes; in a terminal one line that updates itself.
# Also: a download that goes on where an earlier one stopped, one that
# fails, and tools/iso-delta.pl's own progress for the blocks it fetches.
# Everything comes from a small HTTP server of the test's own on 127.0.0.1
# that sends slowly enough for the progress to show.
#
#   tests/progress.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
SERVER=""
cleanup() { [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; }
pass() { echo "ok    $*"; }

mkdir -p "$T/www"
# 6 MB, sent at about 3 MB/s: two seconds
head -c 6000000 /dev/urandom > "$T/www/file.bin"

python3 -I - "$T/www" "$T/port" <<'PY' &
import http.server, os, re, sys, time
root, port_file = sys.argv[1], sys.argv[2]

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send_body(self, head):
        path = os.path.join(root, self.path.lstrip("/"))
        if not os.path.isfile(path):
            self.send_error(404)
            return
        size = os.path.getsize(path)
        start, end = 0, size - 1
        m = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range", ""))
        if m:
            start = int(m.group(1))
            end = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
            if start >= size:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.end_headers()
                return
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        if head:
            return
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                chunk = f.read(min(65536, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)
                time.sleep(0.02)

    def do_GET(self):
        self.send_body(False)

    def do_HEAD(self):
        self.send_body(True)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file + ".part", "w") as f:
    f.write(str(server.server_address[1]))
os.rename(port_file + ".part", port_file)
server.serve_forever()
PY
SERVER=$!
disown "$SERVER"	# (no "Terminated" line when it is stopped)
# Up to 30 s: python3's first start on a fresh CI runner (an Intel Mac's)
# took more than the 5 s this once allowed.
for _ in $(seq 1 300); do
	[ -s "$T/port" ] && break
	kill -0 "$SERVER" 2>/dev/null || break
	sleep 0.1
done
[ -s "$T/port" ] || { echo "FAIL  the test's HTTP server did not start"; exit 1; }
URL="http://127.0.0.1:$(cat "$T/port")"
progress() { perl "$DIR/tools/progress.pl" "$@"; }

# ---- in a log: plain lines
rc=0
RENKU_PROGRESS="" progress "Test file" "$T/out.bin" "$URL/file.bin" 2>"$T/plain.txt" </dev/null || rc=$?
if [ "$rc" = 0 ] && cmp -s "$T/out.bin" "$T/www/file.bin"; then
	pass "the file arrives whole"
else
	fail "the download ended $rc, or the file differs"
fi
if LC_ALL=C grep -q "$(printf '[\r\033]')" "$T/plain.txt"; then
	fail "a log gets carriage returns or terminal escapes: $(od -c "$T/plain.txt" | head -3)"
else
	pass "a log gets no carriage returns or terminal escapes"
fi
lines=$(wc -l < "$T/plain.txt" | tr -d ' ')
if [ "$lines" -ge 2 ] && [ "$lines" -le 6 ]; then
	pass "a log gets a few lines ($lines)"
else
	fail "a log gets $lines lines: $(cat "$T/plain.txt")"
fi
if grep -q '^  Test file  .* of 6\.0 MB  *[0-9]*%' "$T/plain.txt"; then
	pass "a line says how far, of how much ($(grep -m1 ' of 6.0 MB' "$T/plain.txt" | sed 's/^ *//'))"
else
	fail "no line says how far, of the size: $(cat "$T/plain.txt")"
fi
if grep -q 'about .* left' "$T/plain.txt"; then
	pass "a line says the time left"
else
	fail "no line says the time left: $(cat "$T/plain.txt")"
fi
if tail -1 "$T/plain.txt" | grep -q '^  Test file  6\.0 MB in '; then
	pass "the last line says it is done ($(tail -1 "$T/plain.txt" | sed 's/^ *//'))"
else
	fail "the last line is not the end: $(tail -1 "$T/plain.txt")"
fi

# ---- in a terminal: one line, rewritten
rm -f "$T/out.bin"
RENKU_PROGRESS=tty progress "Test file" "$T/out.bin" "$URL/file.bin" 2>"$T/tty.txt" </dev/null || true
updates=$(tr -cd '\r' < "$T/tty.txt" | wc -c | tr -d ' ')
newlines=$(tr -cd '\n' < "$T/tty.txt" | wc -c | tr -d ' ')
if [ "$updates" -ge 3 ] && [ "$newlines" = 1 ] && LC_ALL=C grep -q "$(printf '\033')\[K" "$T/tty.txt"; then
	pass "a terminal gets one line, updated $updates times"
else
	fail "a terminal gets $updates updates and $newlines line ends: $(od -c "$T/tty.txt" | head -5)"
fi

# ---- going on where it stopped
head -c 2000000 "$T/www/file.bin" > "$T/out.bin"
RENKU_PROGRESS=plain progress "Test file" "$T/out.bin" "$URL/file.bin" -C - 2>"$T/resume.txt" </dev/null || true
if cmp -s "$T/out.bin" "$T/www/file.bin" && head -1 "$T/resume.txt" | grep -q ' of 6\.0 MB'; then
	pass "a download goes on where it stopped, the size the whole file's ($(head -1 "$T/resume.txt" | sed 's/^ *//'))"
else
	fail "going on: $(cat "$T/resume.txt")"
fi

# ---- a failure
rc=0
RENKU_PROGRESS=plain progress "Missing" "$T/missing.bin" "$URL/missing.bin" 2>"$T/missing.txt" </dev/null || rc=$?
if [ "$rc" != 0 ] && grep -q 'Missing  stopped' "$T/missing.txt"; then
	pass "a failed download ends non-0 ($rc) and says it stopped"
else
	fail "a failed download ended $rc: $(cat "$T/missing.txt")"
fi

# ---- iso-delta.pl: only what changed, with its progress
cp "$T/www/file.bin" "$T/old.iso"
cp "$T/www/file.bin" "$T/www/new.iso"
# a tenth of the blocks changed
python3 -I - "$T/www/new.iso" <<'PY'
import os, sys
with open(sys.argv[1], "r+b") as f:
    for block in range(0, 91, 10):
        f.seek(block * 65536)
        f.write(os.urandom(65536))
PY
perl "$DIR/tools/iso-delta.pl" make "$T/www/new.iso" > "$T/new.blocks"
if RENKU_PROGRESS=plain perl "$DIR/tools/iso-delta.pl" update "$T/old.iso" "$T/new.blocks" \
		"$URL/new.iso" "$T/made.iso" >"$T/delta.out" 2>"$T/delta.txt" </dev/null \
		&& cmp -s "$T/made.iso" "$T/www/new.iso"; then
	pass "iso-delta.pl makes the new image ($(sed 's/^delta: *//' "$T/delta.out"))"
else
	fail "iso-delta.pl: $(cat "$T/delta.out" "$T/delta.txt")"
fi
if tail -1 "$T/delta.txt" | grep -q '^  What changed  .* in ' \
		&& ! LC_ALL=C grep -q "$(printf '[\r\033]')" "$T/delta.txt"; then
	pass "iso-delta.pl says how far it has come, in plain lines ($(wc -l < "$T/delta.txt" | tr -d ' '))"
else
	fail "iso-delta.pl's progress: $(od -c "$T/delta.txt" | head -5)"
fi

echo
[ "$FAILED" = 0 ] && echo "progress test passed" || echo "progress test FAILED"
exit "$FAILED"
