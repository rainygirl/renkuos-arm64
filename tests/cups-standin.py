#!/usr/bin/env python3
"""Stands in for the Mac's CUPS in tests/desktop-e2e.sh.

    python3 -I tests/cups-standin.py <socket> <dir>

Listens on a Unix socket, as macOS's CUPS does, for what
run-qemu-renku-arm64.sh's cups-relay.pl hands over from the guest; answers
every IPP request with success (a job id for a Print-Job) and keeps the
request in <dir>/ipp-<n>.bin: the HTTP head, an empty line, the body
(chunked bodies joined). A Print-Job's document follows its IPP attributes
in the body; tests/desktop-e2e.sh looks for the PDF in it.
"""

import os
import socket
import struct
import sys


def read_request(conn):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = conn.recv(65536)
        if not chunk:
            return None, None
        data += chunk
    head, _, body = data.partition(b"\r\n\r\n")
    length = 0
    chunked = False
    for line in head.split(b"\r\n"):
        name, _, value = line.partition(b":")
        name = name.strip().lower()
        if name == b"content-length":
            length = int(value)
        elif name == b"transfer-encoding" and b"chunked" in value.lower():
            chunked = True
    if not chunked:
        while len(body) < length:
            chunk = conn.recv(65536)
            if not chunk:
                break
            body += chunk
        return head, body
    raw, body = body, b""
    while True:
        while b"\r\n" not in raw:
            chunk = conn.recv(65536)
            if not chunk:
                return head, body
            raw += chunk
        size_line, _, raw = raw.partition(b"\r\n")
        size = int(size_line.split(b";")[0], 16)
        if size == 0:
            return head, body
        while len(raw) < size + 2:
            chunk = conn.recv(65536)
            if not chunk:
                return head, body + raw
            raw += chunk
        body += raw[:size]
        raw = raw[size + 2:]


def attr(tag, name, value):
    return (struct.pack(">BH", tag, len(name)) + name
            + struct.pack(">H", len(value)) + value)


def main():
    path, out = sys.argv[1], sys.argv[2]
    if os.path.exists(path):
        os.unlink(path)
    server = socket.socket(socket.AF_UNIX)
    server.bind(path)
    server.listen(4)
    count = 0
    while True:
        conn, _ = server.accept()
        with conn:
            head, body = read_request(conn)
            if head is None:
                continue
            count += 1
            with open(os.path.join(out, "ipp-%d.bin" % count), "wb") as f:
                f.write(head + b"\r\n\r\n" + body)
            request_id = body[4:8] if len(body) >= 8 else b"\0\0\0\1"
            ipp = (b"\x01\x01\x00\x00" + request_id + b"\x01"
                   + attr(0x47, b"attributes-charset", b"utf-8")
                   + attr(0x48, b"attributes-natural-language", b"en-us")
                   + b"\x02" + attr(0x21, b"job-id", struct.pack(">I", count))
                   + b"\x03")
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\n"
                         b"Content-Length: %d\r\nConnection: close\r\n\r\n"
                         % len(ipp) + ipp)


if __name__ == "__main__":
    main()
