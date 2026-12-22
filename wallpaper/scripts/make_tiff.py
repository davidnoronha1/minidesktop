"""Writes TIFF test images without any imaging library: 8 or 16 bit RGB, strips or tiles,
optionally deflate-compressed, with a reduced-resolution pyramid, or as BigTIFF-free classic TIFF.

The picture is a red gradient left to right, a green gradient top to bottom, and blue lines one
pixel wide every 8 pixels, which only a full-resolution decode shows sharply.
"""

import struct
import zlib


def row_bytes(width, height, y, x0, x1, step, bits):
    green = min(255, (y * step) * 255 // (height * step))
    out = bytearray()
    for x in range(x0, x1):
        px = (x * 255 // width, green, 255 if step == 1 and x % 8 == 0 else 40)
        for v in px:
            out += struct.pack("<H", v * 257) if bits == 16 else bytes((v,))
    return bytes(out)


def write_tiff(path, width, height, *, tile=0, deflate=False, levels=1, bits=8, rows_per_strip=64):
    with open(path, "wb") as f:
        f.write(b"II*\0\0\0\0\0")
        next_pointer = 4
        for level in range(levels):
            step = 1 << level
            w, h = width // step, height // step
            bw, bh = (tile, tile) if tile else (w, rows_per_strip)
            offsets, counts = [], []
            cache = {}
            for by in range(0, h, bh):
                for bx in range(0, w, bw):
                    data = bytearray()
                    for y in range(by, by + (bh if tile else min(bh, h - by))):
                        key = (bx, min(255, (y * step) * 255 // (height * step)))
                        if key not in cache:
                            line = row_bytes(w, h, y, bx, min(bx + bw, w), step, bits)
                            cache[key] = line + bytes((bw - min(bw, w - bx)) * 3 * bits // 8)
                        data += cache[key]
                    payload = zlib.compress(bytes(data), 1) if deflate else bytes(data)
                    offsets.append(f.tell())
                    counts.append(len(payload))
                    f.write(payload)
            entries = [(254, 4, [1 if level else 0]), (256, 4, [w]), (257, 4, [h]), (258, 3, [bits] * 3),
                       (259, 3, [8 if deflate else 1]), (262, 3, [2]), (277, 3, [3]), (284, 3, [1])]
            if tile:
                entries += [(322, 4, [tile]), (323, 4, [tile]), (324, 4, offsets), (325, 4, counts)]
            else:
                entries += [(273, 4, offsets), (278, 4, [rows_per_strip]), (279, 4, counts)]
            packed = []
            for tag, kind, values in sorted(entries):
                raw = struct.pack("<%d%s" % (len(values), "H" if kind == 3 else "I"), *values)
                if len(raw) > 4:
                    if f.tell() % 2:
                        f.write(b"\0")
                    at = f.tell()
                    f.write(raw)
                    raw = struct.pack("<I", at)
                packed.append(struct.pack("<HHI", tag, kind, len(values)) + raw.ljust(4, b"\0"))
            if f.tell() % 2:
                f.write(b"\0")
            directory = f.tell()
            f.write(struct.pack("<H", len(packed)) + b"".join(packed) + struct.pack("<I", 0))
            end = f.tell()
            f.seek(next_pointer)
            f.write(struct.pack("<I", directory))
            f.seek(end)
            next_pointer = end - 4
