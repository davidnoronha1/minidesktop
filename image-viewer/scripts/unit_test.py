#!/usr/bin/env python3
"""JS unit tests for md-image-viewer, run in headless Chromium: where each layout puts an image, what is
drawn, the header parser and the small formatting helpers.
"""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Chromium, Site  # noqa: E402

FAILS = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        FAILS.append(what)


def png_header(w, h):
    return list(b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + w.to_bytes(4, "big") + h.to_bytes(4, "big") + b"\x08\x06\x00\x00\x00")


def gif_header(w, h):
    return list(b"GIF89a" + w.to_bytes(2, "little") + h.to_bytes(2, "little") + b"\x00\x00\x00")


def bmp_header(w, h):
    return list(b"BM" + bytes(16) + w.to_bytes(4, "little") + (-h & 0xFFFFFFFF).to_bytes(4, "little") + bytes(4))


def webp_vp8x(w, h):
    body = b"VP8X" + (10).to_bytes(4, "little") + bytes(4) + (w - 1).to_bytes(3, "little") + (h - 1).to_bytes(3, "little")
    return list(b"RIFF" + (4 + len(body)).to_bytes(4, "little") + b"WEBP" + body)


def webp_vp8l(w, h):
    v = (w - 1) | ((h - 1) << 14)
    body = b"VP8L" + (5).to_bytes(4, "little") + b"\x2f" + v.to_bytes(4, "little") + b"\x00"
    return list(b"RIFF" + (4 + len(body)).to_bytes(4, "little") + b"WEBP" + body)


def jpeg_with_exif(w, h):
    app1 = b"\xff\xe1" + (300).to_bytes(2, "big") + bytes(298)  # EXIF block before the frame header
    sof = b"\xff\xc0" + (17).to_bytes(2, "big") + b"\x08" + h.to_bytes(2, "big") + w.to_bytes(2, "big") + bytes(9)
    return list(b"\xff\xd8" + app1 + sof + b"\xff\xd9")


def main() -> int:
    site = Site()
    chrome = Chromium()
    try:
        chrome.navigate(site.url)
        chrome.wait_for("document.readyState === 'complete'", what="page load")
        js = """(async () => {
          const l = await import('/layouts.js');
          const h = await import('/imageinfo.js');
          // A 40x20 image, red with a green left half, drawn for a 100x100 screen at half size.
          const picture = new OffscreenCanvas(40, 20);
          const ctx = picture.getContext('2d');
          ctx.fillStyle = '#ff0000'; ctx.fillRect(0, 0, 40, 20);
          ctx.fillStyle = '#00ff00'; ctx.fillRect(0, 0, 20, 20);
          const image = { bitmap: await createImageBitmap(picture), width: 40, height: 20 };
          const at = (mode, ...points) => {
            const canvas = new OffscreenCanvas(50, 50);
            l.drawLayout(canvas, mode, image, { w: 100, h: 100 }, '#0000ff');
            const out = canvas.getContext('2d');
            return points.map(([x, y]) => 'rgb'[[...out.getImageData(x, y, 1, 1).data].indexOf(255)]).join('');
          };
          return {
            modes: l.MODES.map((m) => m.id),
            place: {
              fill: l.placement('fill', 1920, 1080, 2560, 1080),
              fillSame: l.placement('fill', 1920, 1080, 1920, 1080),
              fit: l.placement('fit', 1920, 1080, 2560, 1080),
              stretch: l.placement('stretch', 333, 211, 1920, 1080),
              center: l.placement('center', 333, 211, 1920, 1080),
              tile: l.placement('tile', 160, 160, 1920, 1080),
            },
            // Points are in canvas pixels, half a screen pixel each.
            drawn: {
              fill: at('fill', [2, 2], [47, 47]),
              fit: at('fit', [2, 2], [2, 25], [47, 25], [47, 47]),
              stretch: at('stretch', [2, 2], [47, 47]),
              center: at('center', [2, 25], [17, 25], [32, 25], [47, 25]),
              tile: at('tile', [5, 5], [15, 5], [25, 5], [35, 5], [45, 48]),
              solid_color: at('solid_color', [2, 2], [25, 25]),
            },
            headers: [
              h.parseHeader(new Uint8Array(PNG)), h.parseHeader(new Uint8Array(GIF)), h.parseHeader(new Uint8Array(BMP)),
              h.parseHeader(new Uint8Array(WEBPX)), h.parseHeader(new Uint8Array(WEBPL)), h.parseHeader(new Uint8Array(JPG)),
              h.parseHeader(new Uint8Array([1, 2, 3])),
            ],
            ext: [h.extensionOf('A.PNG'), h.isImageName('notes.txt'), h.isImageName('x.webp')],
            fmt: [h.formatBytes(512), h.formatBytes(1536), h.formatBytes(5 * 1024 * 1024)],
          };
        })()"""
        # Fixtures are injected as JSON so the page sees the same bytes Python built.
        fixtures = {
            "PNG": png_header(1920, 1080),
            "GIF": gif_header(320, 200),
            "BMP": bmp_header(640, 480),
            "WEBPX": webp_vp8x(800, 600),
            "WEBPL": webp_vp8l(333, 211),
            "JPG": jpeg_with_exif(1200, 800),
        }
        pre = "".join(f"const {k} = {json.dumps(v)};\n" for k, v in fixtures.items())
        r = chrome.evaluate(pre + js)

        check(r["modes"] == ["fill", "fit", "stretch", "center", "tile", "solid_color"], f"modes: {r['modes']}")
        for name, want in {
            "fill": (0, -180, 2560, 1440),
            "fillSame": (0, 0, 1920, 1080),
            "fit": (320, 0, 1920, 1080),
            "stretch": (0, 0, 1920, 1080),
            "center": (793.5, 434.5, 333, 211),
            "tile": (0, 0, 160, 160),
        }.items():
            p = r["place"][name]
            got = tuple(p[k] for k in "xywh")
            check(all(abs(g - w) < 1e-6 for g, w in zip(got, want)), f"{name} is placed at {got}")
        want = {"fill": "gr", "fit": "bgrb", "stretch": "gr", "center": "bgrb", "tile": "grgrg", "solid_color": "bb"}
        for name, colours in r["drawn"].items():
            check(colours == want[name], f"{name} is drawn as {colours}")

        h = r["headers"]
        check(h[0] == {"width": 1920, "height": 1080}, f"PNG header: {h[0]}")
        check(h[1] == {"width": 320, "height": 200}, f"GIF header: {h[1]}")
        check(h[2] == {"width": 640, "height": 480}, f"BMP header (top-down): {h[2]}")
        check(h[3] == {"width": 800, "height": 600}, f"WebP VP8X header: {h[3]}")
        check(h[4] == {"width": 333, "height": 211}, f"WebP VP8L header: {h[4]}")
        check(h[5] == {"width": 1200, "height": 800}, f"JPEG header behind EXIF: {h[5]}")
        check(h[6] is None, "unknown bytes give null")
        check(r["ext"] == ["png", False, True], f"extension helpers: {r['ext']}")
        check(r["fmt"] == ["512 B", "1.5 KB", "5.0 MB"], f"byte formatting: {r['fmt']}")
    finally:
        chrome.close()
        site.close()

    print()
    if FAILS:
        print(f"{len(FAILS)} check(s) failed")
        return 1
    print("all unit checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
