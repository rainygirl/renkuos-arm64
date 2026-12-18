#!/usr/bin/env python3
"""A screenshot against the one it should look like.

    screen-compare.py SCREEN.ppm BASELINE.png OUT

SCREEN is a QMP screendump (P6). BASELINE is the screen as it looked when it
was right, in tests/baselines/; BASELINE with .png replaced by .mask.json, if
there, lists rectangles [x, y, w, h] that change by themselves (the Deskbar's
clock) and are left out.

Exit 0: the same, past a few pixels (prints how many differ).
Exit 1: changed (OUT.png the screen, OUT-diff.png the difference in red).
Exit 2: no baseline yet (OUT.png the screen, to copy into tests/baselines/).

Python's standard library only: the runners differ in what else they have.
"""
import json
import os
import struct
import sys
import zlib

# a pixel differs when a channel is further off than this (scaling and
# antialiasing are the same from one run to the next: the guest draws it)
CHANNEL = 24
# and the screen has changed when more than this share of them differ
SHARE = 0.001


def read_ppm(path):
    data = open(path, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        end = pos
        while not data[end:end + 1].isspace():
            end += 1
        fields.append(data[pos:end])
        pos = end
    if fields[0] != b"P6" or fields[3] != b"255":
        raise SystemExit(f"{path}: not an 8-bit P6 PPM")
    w, h = int(fields[1]), int(fields[2])
    pos += 1
    return w, h, data[pos:pos + w * h * 3]


def read_png(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path}: not a PNG")
    pos, idat, w = 8, b"", 0
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            w, h, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or colour != 2 or interlace:
                raise SystemExit(f"{path}: only 8-bit RGB, not interlaced")
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    raw, stride, rows, prev = zlib.decompress(idat), w * 3, [], bytearray(w * 3)
    for y in range(h):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in (range(stride) if f else ()):
            a = line[i - 3] if i >= 3 else 0
            b = prev[i]
            c = prev[i - 3] if i >= 3 else 0
            if f == 1:
                line[i] = (line[i] + a) & 255
            elif f == 2:
                line[i] = (line[i] + b) & 255
            elif f == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(bytes(line))
        prev = line
    return w, h, b"".join(rows)


def write_png(path, w, h, pixels):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    raw = b"".join(b"\x00" + pixels[y * w * 3:(y + 1) * w * 3] for y in range(h))
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main():
    screen_path, baseline_path, out = sys.argv[1:4]
    w, h, screen = read_ppm(screen_path)
    write_png(out + ".png", w, h, screen)
    if not os.path.exists(baseline_path):
        print(f"no baseline {os.path.basename(baseline_path)} yet: the screen is {out}.png ({w}x{h})")
        return 2
    bw, bh, base = read_png(baseline_path)
    if (bw, bh) != (w, h):
        print(f"the screen is {w}x{h}, the baseline {bw}x{bh}")
        return 1
    mask_path = baseline_path[:-len(".png")] + ".mask.json"
    masks = json.load(open(mask_path)) if os.path.exists(mask_path) else []
    ignored = bytearray(w * h)
    for x, y, mw, mh in masks:
        for yy in range(max(0, y), min(h, y + mh)):
            ignored[yy * w + max(0, x):yy * w + min(w, x + mw)] = b"\x01" * (min(w, x + mw) - max(0, x))
    diff = bytearray(base[i] // 3 for i in range(len(base)))
    differing, box = 0, [w, h, -1, -1]
    for p in range(w * h):
        if ignored[p]:
            continue
        i = p * 3
        if max(abs(screen[i] - base[i]), abs(screen[i + 1] - base[i + 1]),
               abs(screen[i + 2] - base[i + 2])) > CHANNEL:
            differing += 1
            diff[i:i + 3] = b"\xff\x00\x00"
            x, y = p % w, p // w
            box = [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
    counted = w * h - sum(ignored)
    if differing <= SHARE * counted:
        print(f"{differing} of {counted} pixels differ")
        return 0
    write_png(out + "-diff.png", w, h, bytes(diff))
    print(f"{differing} of {counted} pixels differ, within x {box[0]}-{box[2]}, y {box[1]}-{box[3]}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
