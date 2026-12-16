#!/usr/bin/env python3
"""The Mac's end of renku_clipboard (arm64-patch 0065), for tests/desktop-e2e.sh
where the launcher's dylib is not (Linux): connects to PORT, sends TEXT as the
clipboard, then writes the text/plain of every clipboard RenkuOS sends to
OUT, one line each, until the connection ends or after 300 s.

With FILE as well (0079), FILE goes to RenkuOS as copied files a few seconds
after TEXT (application/x-renku-files, a tar archive of it), and the files
RenkuOS sends are unpacked into OUT.files/<n>/."""
import io
import os
import socket
import sys
import tarfile
import threading
import time

port, text, out = int(sys.argv[1]), sys.argv[2].encode(), sys.argv[3]
send_file = sys.argv[4] if len(sys.argv) > 4 else None
deadline = time.time() + 300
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
s.sendall(b"clip 1\ntext/plain %d\n" % len(text) + text)


def send_files():
    # after the text has been taken, so that the two do not race
    time.sleep(8)
    archive = io.BytesIO()
    with tarfile.open(fileobj=archive, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        tar.add(send_file, arcname=os.path.basename(send_file))
    data = archive.getvalue()
    s.sendall(b"clip 1\napplication/x-renku-files %d\n" % len(data) + data)


if send_file:
    threading.Thread(target=send_files, daemon=True).start()

f = s.makefile("rb")
s.settimeout(max(1, deadline - time.time()))
received = 0
try:
    while True:
        line = f.readline()
        if not line.startswith(b"clip "):
            break
        for _ in range(int(line[5:])):
            kind, length = f.readline().rsplit(b" ", 1)
            data = f.read(int(length))
            if kind == b"text/plain":
                with open(out, "ab") as o:
                    o.write(data + b"\n")
            elif kind == b"application/x-renku-files":
                received += 1
                folder = "%s.files/%d" % (out, received)
                os.makedirs(folder, exist_ok=True)
                with tarfile.open(fileobj=io.BytesIO(data)) as tar:
                    tar.extractall(folder, filter="data")
except (OSError, ValueError):
    pass
