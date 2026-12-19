#!/usr/bin/env python3
"""A Linux desktop's end of renku_clipboard (arm64-patch 0065): what the
qemu-notch dylib does on a Mac, for run-qemu-renku-arm64.sh on Linux.

    linux-clipboard.py PORT [LAUNCHER_PID]

PORT is 127.0.0.1's end of the launcher's hostfwd to the guest's port 2285.
Both ways the same message: "clip <count>\\n", then for each item "<MIME
type> <length>\\n" and its bytes. Text (text/plain) and pictures (image/png)
go both ways, through wl-copy/wl-paste on Wayland or xclip on X11; the
host's clipboard is looked at once a second (neither says when it changes).
What one side set is not sent back. Ends when LAUNCHER_PID is gone.
"""
import hashlib
import os
import shutil
import socket
import subprocess
import sys
import threading
import time

PORT = int(sys.argv[1])
LAUNCHER = int(sys.argv[2]) if len(sys.argv) > 2 else 0
CLIP_MAX = 64 * 1024 * 1024
WAYLAND = bool(os.environ.get("WAYLAND_DISPLAY")) and shutil.which("wl-paste") and shutil.which("wl-copy")
X11 = bool(os.environ.get("DISPLAY")) and shutil.which("xclip")
if not WAYLAND and not X11:
    sys.exit("clipboard: needs wl-clipboard (Wayland) or xclip (X11)")

lock = threading.Lock()
sock = None
generation = 0   # connections made so far
# the digest of what each side last had: not sent back
last_host = None
# xclip and wl-copy take the selection a moment after they start: until
# then the host still shows what it had, which is not news for RenkuOS
quiet_until = 0.0


def alive():
    if not LAUNCHER:
        return True
    try:
        os.kill(LAUNCHER, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def run(cmd, data=None):
    try:
        return subprocess.run(cmd, input=data, capture_output=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return b""


def host_types():
    if WAYLAND:
        out = run(["wl-paste", "--list-types"])
    else:
        out = run(["xclip", "-selection", "clipboard", "-o", "-t", "TARGETS"])
    return set(out.decode(errors="replace").split())


def host_get():
    """The host's clipboard: (MIME type, bytes) or None."""
    types = host_types()
    if not types:
        return None
    if "image/png" in types:
        kind, want = "image/png", "image/png"
    elif types & {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING", "TEXT"}:
        kind = "text/plain"
        want = "text/plain;charset=utf-8" if WAYLAND else "UTF8_STRING"
        if want not in types:
            want = "text/plain" if WAYLAND else "STRING"
    else:
        return None
    if WAYLAND:
        data = run(["wl-paste", "--no-newline", "--type", want])
    else:
        data = run(["xclip", "-selection", "clipboard", "-o", "-t", want])
    return (kind, data) if data else None


def host_set(kind, data):
    want = kind
    if kind == "text/plain":
        want = "text/plain;charset=utf-8" if WAYLAND else "UTF8_STRING"
    # (both stay running as the selection's owner, in the background)
    if WAYLAND:
        cmd = ["wl-copy", "--type", want]
    else:
        cmd = ["xclip", "-selection", "clipboard", "-t", want, "-i"]
    try:
        p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
        p.stdin.write(data)
        p.stdin.close()
    except OSError:
        pass


def digest(item):
    return None if item is None else hashlib.sha256(item[0].encode() + b"\0" + item[1]).hexdigest()


def send(item):
    """The connection's generation it went out on, or 0."""
    with lock:
        s, gen = sock, generation
    if s is None:
        return 0
    kind, data = item
    try:
        s.sendall(b"clip 1\n%s %d\n" % (kind.encode(), len(data)) + data)
        return gen
    except OSError:
        return 0


def read_exact(f, n):
    data = f.read(n)
    if data is None or len(data) != n:
        raise OSError("short read")
    return data


def receive(s):
    """What RenkuOS copies, onto the host's clipboard, until the connection ends."""
    global last_host, quiet_until
    f = s.makefile("rb")
    try:
        while True:
            line = f.readline()
            if not line.startswith(b"clip "):
                return
            count = int(line[5:])
            if count < 0 or count > 16:
                return
            items = {}
            for _ in range(count):
                kind, length = f.readline().rstrip(b"\n").rsplit(b" ", 1)
                length = int(length)
                if length > 256 * 1024 * 1024:
                    return
                items[kind.decode(errors="replace")] = read_exact(f, length)
            for kind in ("image/png", "text/plain"):
                if kind in items and len(items[kind]) <= CLIP_MAX:
                    item = (kind, items[kind])
                    last_host = digest(item)
                    quiet_until = time.time() + 2
                    host_set(*item)
                    break
    except (OSError, ValueError):
        return


def connect():
    """The guest's renku_clipboard, through QEMU: None until it answers."""
    try:
        s = socket.create_connection(("127.0.0.1", PORT), timeout=5)
    except OSError:
        return None
    # QEMU takes the connection before the guest does: a close says no one is there
    s.settimeout(0.5)
    try:
        if s.recv(1, socket.MSG_PEEK) == b"":
            s.close()
            return None
    except socket.timeout:
        pass
    except OSError:
        s.close()
        return None
    s.settimeout(None)
    return s


def connection_loop():
    global sock, generation
    while alive():
        s = connect()
        if s is None:
            time.sleep(3)
            continue
        with lock:
            sock = s
            generation += 1
        receive(s)
        with lock:
            sock = None
        s.close()
        time.sleep(2)


threading.Thread(target=connection_loop, daemon=True).start()
# what the host has now is not sent when RenkuOS starts: only what changes
last_host = digest(host_get())
pending = None
# What the host copied last and on which connection it went: QEMU takes a
# connection before RenkuOS listens, and what was sent on one that then
# closed never got there -- it goes again on the next, while the host
# still has it
last_sent, sent_gen = None, 0
while alive():
    time.sleep(1)
    if time.time() < quiet_until:
        continue
    item = host_get()
    d = digest(item)
    if item is not None and d != last_host and len(item[1]) <= CLIP_MAX:
        pending = item
    with lock:
        gen = generation
    if pending is None and item is not None and d == last_sent and gen != sent_gen:
        pending = item
    if pending is not None:
        went = send(pending)
        if went:
            last_host = last_sent = digest(pending)
            sent_gen = went
            pending = None
