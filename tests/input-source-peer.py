#!/usr/bin/env python3
"""The Mac's input source to renku_clipboard (arm64-patch 0072), for
tests/desktop-e2e.sh: connects to PORT as the launcher's dylib does, sends
LINES ("keymap=...", "hangul=...", separated by ";") as an
application/x-renku-input-source item, and closes after a moment. Waits up
to 60 s for the guest to take the connection."""
import socket
import sys
import time

port, lines = int(sys.argv[1]), sys.argv[2].replace(";", "\n").encode()
deadline = time.time() + 60
while True:
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
        # QEMU takes the connection before the guest does: wait for a close
        s.settimeout(0.5)
        try:
            if s.recv(1, socket.MSG_PEEK) == b"":
                raise OSError("closed")
        except socket.timeout:
            pass
        break
    except OSError:
        if time.time() > deadline:
            sys.exit(1)
        time.sleep(2)
s.settimeout(None)
s.sendall(b"clip 1\napplication/x-renku-input-source %d\n" % len(lines) + lines)
time.sleep(2)
s.close()
