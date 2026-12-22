#!/usr/bin/env python3
"""Generate a realistic test folder of images for md-wallpaper E2E tests.

Creates:
- landscape 1920x1080 PNG (exact match for eDP-1)
- portrait 800x1200 PNG (tests fill vertical crop & fit pillarbox)
- ultrawide 2560x800 PNG (tests fill horizontal crop & fit letterbox)
- small odd-sized 333x211 PNG (tests center odd half-pixel offset, tile, & blurry warning)
- oversized 2400x1500 PNG (tests center cropping on all edges)
- subtle geometric pattern 160x160 PNG (great for tile preview)
- filename with spaces, single quote, $, backticks, unicode
- unsupported WebP format (previewable by Chromium, unsupported by swaybg gdk-pixbuf!)
- hidden file (.hidden.png) that must be skipped
- subfolder/nested.png (only shown when Subfolders toggle is enabled)
"""

from pathlib import Path
import struct
import sys
import zlib


def write_png(path: Path, width: int, height: int, pixel_fn) -> None:
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter type None
        for x in range(width):
            r, g, b = pixel_fn(x, y, width, height)
            raw.extend((r & 0xFF, g & 0xFF, b & 0xFF))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=6)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
    path.write_bytes(png)


def write_png_fast(path: Path, width: int, height: int, top_rgb, bot_rgb, accent_rgb, grid_step: int = 0) -> None:
    """Fast scanline PNG generator for larger images."""
    rows = []
    tr, tg, tb = top_rgb
    br, bg, bb = bot_rgb
    ar, ag, ab = accent_rgb
    cx, cy = width // 2, height // 2
    rad = max(12, min(width, height) // 5)
    rad2 = rad * rad
    for y in range(height):
        t = y / max(1, height - 1)
        r0 = int(tr + (br - tr) * t)
        g0 = int(tg + (bg - tg) * t)
        b0 = int(tb + (bb - tb) * t)
        row = bytearray(1 + width * 3)
        dy = y - cy
        dy2 = dy * dy
        # Subtle mountain-like horizon wave
        horizon = int(height * (0.64 + 0.08 * ((y * 0 + ((x := 0))))) )
        for x in range(width):
            idx = 1 + x * 3
            r, g, b = r0, g0, b0
            if grid_step and (x % grid_step < 2 or y % grid_step < 2):
                r = min(255, r + 28)
                g = min(255, g + 28)
                b = min(255, b + 36)
            # Crisp sun/disc near center-top
            dx = x - cx
            if dx * dx + (y - height // 3) ** 2 <= rad2:
                r, g, b = ar, ag, ab
            # Frame border so cropping/letterboxing is immediately obvious!
            elif x < 8 or x >= width - 8 or y < 8 or y >= height - 8:
                r, g, b = 245, 245, 250
            row[idx] = r
            row[idx + 1] = g
            row[idx + 2] = b
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(raw, level=4)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b""))


def write_lossless_webp(path: Path, width: int, height: int, rgb=(94, 129, 172)) -> None:
    """Create a real lossless WebP image via PIL if available, else a minimal valid VP8L 1-color WebP."""
    try:
        from PIL import Image
        img = Image.new("RGB", (width, height), rgb)
        img.save(path, "WEBP")
        return
    except Exception:
        pass
    # Fallback: valid lossless VP8L WebP header + single-color image via ffmpeg/cwebp if installed
    import shutil, subprocess, tempfile
    if shutil.which("cwebp"):
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
            tmp_png = Path(tf.name)
        write_png_fast(tmp_png, width, height, (60, 90, 150), (30, 35, 60), (235, 203, 139))
        subprocess.run(["cwebp", "-quiet", str(tmp_png), "-o", str(path)], check=True)
        tmp_png.unlink(missing_ok=True)
        return
    if shutil.which("ffmpeg"):
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
            tmp_png = Path(tf.name)
        write_png_fast(tmp_png, width, height, (60, 90, 150), (30, 35, 60), (235, 203, 139))
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(tmp_png), str(path)], check=True)
        tmp_png.unlink(missing_ok=True)
        return
    # Minimal hand-crafted valid VP8L solid-color WebP (1-pixel-coded? No: store valid VP8X header + VP8L fallback)
    # Better: create a minimal valid VP8L with literal ARGB encoding using Python bitwriter.
    def write_solid_vp8l(w: int, h: int, r: int, g: int, b: int) -> bytes:
        # VP8L bitstream: header (signature 0x2f + 14b w-1 + 14b h-1 + 1b alpha + 3b version=0)
        # followed by: 1b no transforms, 1b no color cache, 1b single meta huffman,
        # 5 simple 1-symbol huffman codes (green=g, r=r, b=b, a=255, dist=0) -> wait, 1x1 literal repeats?
        # Even simpler: use 5 simple 1-symbol trees, no LZ77 needed: emits (r,g,b,a) w*h times with 0 bits per pixel!
        bits = []
        def push(val: int, n: int):
            for i in range(n):
                bits.append((val >> i) & 1)
        push(0, 1)  # transform_present = 0
        push(0, 1)  # use_color_cache = 0
        push(0, 1)  # use_meta_prefix = 0
        for sym in (g, r, b, 255, 0):
            push(1, 1)    # is_simple = 1
            push(0, 1)    # num_symbols - 1 = 0 (1 symbol)
            push(1, 1)    # is_first_8bits = 1
            push(sym, 8)
        # Pack bits LSB-first
        payload = bytearray()
        for i in range(0, len(bits), 8):
            byte = 0
            for j in range(min(8, len(bits) - i)):
                byte |= bits[i + j] << j
            payload.append(byte)
        header = struct.pack("<BI", 0x2F, (w - 1) | ((h - 1) << 14) | (0 << 28) | (0 << 29))
        vp8l_data = header + bytes(payload)
        pad = b"\x00" if len(vp8l_data) & 1 else b""
        riff_body = b"WEBP" + b"VP8L" + struct.pack("<I", len(vp8l_data)) + vp8l_data + pad
        return b"RIFF" + struct.pack("<I", len(riff_body)) + riff_body

    path.write_bytes(write_solid_vp8l(width, height, rgb[0], rgb[1], rgb[2]))


def main() -> int:
    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("testdata")
    out_dir.mkdir(parents=True, exist_ok=True)
    sub_dir = out_dir / "subfolder"
    sub_dir.mkdir(exist_ok=True)

    write_png_fast(out_dir / "landscape-1920x1080.png", 1920, 1080, (28, 36, 72), (96, 62, 118), (242, 193, 102), grid_step=160)
    write_png_fast(out_dir / "portrait-800x1200.png", 800, 1200, (19, 54, 68), (58, 122, 102), (247, 152, 108), grid_step=100)
    write_png_fast(out_dir / "ultrawide-2560x800.png", 2560, 800, (66, 32, 54), (176, 92, 92), (255, 224, 150), grid_step=120)
    write_png_fast(out_dir / "small-odd-333x211.png", 333, 211, (48, 72, 128), (120, 170, 210), (250, 210, 110), grid_step=40)
    write_png_fast(out_dir / "oversized-2400x1500.png", 2400, 1500, (26, 40, 46), (72, 112, 98), (235, 190, 105), grid_step=150)
    write_png(
        out_dir / "pattern-160x160.png",
        160,
        160,
        lambda x, y, w, h: (
            (52, 62, 98) if ((x // 40 + y // 40) % 2 == 0) else (36, 42, 68)
        )
        if not (abs(x - 80) + abs(y - 80) < 28)
        else (122, 162, 247),
    )
    write_png_fast(out_dir / "it's $HOME `café`.png", 640, 480, (44, 52, 90), (140, 92, 168), (245, 215, 140), grid_step=80)
    write_lossless_webp(out_dir / "unsupported-webp.webp", 800, 600, (94, 129, 172))
    write_png_fast(out_dir / ".hidden.png", 320, 240, (255, 0, 0), (255, 0, 0), (255, 255, 255))
    write_png_fast(sub_dir / "nested-1024x768.png", 1024, 768, (30, 80, 90), (90, 170, 140), (250, 210, 120), grid_step=96)

    print(f"Generated test wallpapers in {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
