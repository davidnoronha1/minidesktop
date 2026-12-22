#!/usr/bin/env python3
"""JS unit tests for md-wallpaper, run in headless Chromium.

Checks the placement math, the header parser, and that every copied command and
config snippet means what it says: they are re-parsed by /bin/sh (with a fake
setter that prints its argv), a KDL reader (niri) and sway's own parsing rules.
No setter is run and no real config is touched.
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Chromium, Site  # noqa: E402

FAILS = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        FAILS.append(what)


def sh(cmd: str, home: str, stub_names=("swaybg", "gsettings", "hyprpaper", "swww", "feh", "xwallpaper")) -> list[str]:
    """Runs `cmd` with /bin/sh and a stub for each setter that prints its argv one per line."""
    stubs = "".join(f'{n}() {{ printf "%s\\n" "$@"; }}\n' for n in stub_names)
    out = subprocess.run(
        ["/bin/sh", "-c", stubs + cmd],
        capture_output=True,
        text=True,
        check=True,
        env={"HOME": home, "PATH": "/usr/bin:/bin"},
    )
    return out.stdout.split("\n")[:-1]


def kdl_strings(line: str) -> list[str]:
    assert line.startswith("spawn-at-startup "), line
    out, i, rest = [], 0, line[len("spawn-at-startup "):]
    while i < len(rest):
        if rest[i] == " ":
            i += 1
            continue
        assert rest[i] == '"', rest[i:]
        i += 1
        buf = ""
        while rest[i] != '"':
            if rest[i] == "\\":
                buf += {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "b": "\b", "f": "\f"}[rest[i + 1]]
                i += 2
            else:
                buf += rest[i]
                i += 1
        out.append(buf)
        i += 1
    return out


def sway_unescape(s: str) -> str:
    out, i = "", 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s) and s[i + 1] in "\\'\"?":
            out += s[i + 1]
            i += 2
        else:
            out += s[i]
            i += 1
    return out


def sway_var_replace(s: str) -> str:
    """sway do_var_replacement() with no variables defined: only `$$` -> `$`."""
    out, i = "", 0
    while i < len(s):
        if s[i] == "$" and i + 1 < len(s) and s[i + 1] == "$" and not (i > 0 and s[i - 1] == "\\"):
            out += "$"
            i += 2
            continue
        out += s[i]
        i += 1
    return out


def sway_strip_quotes(s: str) -> str:
    out, in_str, in_chr, escaped = "", False, False, False
    for ch in s:
        if ch == "'" and not in_str and not escaped:
            in_chr = not in_chr
            continue
        if ch == '"' and not in_chr and not escaped:
            in_str = not in_str
            continue
        if ch == "\\":
            escaped = not escaped
            out += ch
            continue
        escaped = False
        out += ch
    return out


def sway_output_bg_argv_path(line: str, home: str) -> str:
    m = re.match(r'output (\S+) bg ("(?:[^"\\]|\\.)*") (\w+) (#[0-9a-f]{6})$', line)
    assert m, line
    token = sway_unescape(sway_strip_quotes(sway_var_replace(m.group(2))))
    words = sh(f"printf '%s\\n' {token}", home)
    assert len(words) == 1, words
    return words[0]


def sway_exec_argv(line: str, home: str) -> list[str]:
    for prefix in ("exec_always ", "exec "):
        if line.startswith(prefix):
            return sh(sway_unescape(sway_var_replace(line[len(prefix):])), home)
    raise AssertionError(line)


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
    body = b"VP8L" + (5).to_bytes(4, "little") + b"\x2f" + v.to_bytes(4, "little")[:4] + b"\x00"
    return list(b"RIFF" + (4 + len(body)).to_bytes(4, "little") + b"WEBP" + body)


def jpeg_with_exif(w, h):
    app1 = b"\xff\xe1" + (300).to_bytes(2, "big") + bytes(298)  # EXIF block before the frame header
    sof = b"\xff\xc0" + (17).to_bytes(2, "big") + b"\x08" + h.to_bytes(2, "big") + w.to_bytes(2, "big") + bytes(9)
    return list(b"\xff\xd8" + app1 + sof + b"\xff\xd9")


def main() -> int:
    site = Site()
    chrome = Chromium()
    fake_home = tempfile.mkdtemp(prefix="mdw-home-")
    try:
        chrome.navigate(site.url)
        chrome.wait_for("document.readyState === 'complete'", what="page load")
        js = """(async () => {
          const b = await import('/backends.js');
          const m = await import('/swaybg-math.js');
          const h = await import('/imageinfo.js');
          const cmd = (backend, over) => b.formatCommand(backend, {
            outputName: null, imagePath: '$HOME/Pictures/it\\'s $HOME `café`.png', mode: 'fill', color: '#1e1e2e', ...over });
          const snip = (env, backend, over) => b.formatSnippet(env, backend, {
            outputName: null, imagePath: '$HOME/Pictures/Wallpapers/a b.png', mode: 'fill', color: '#1e1e2e', ...over });
          const abs = { imagePath: "/srv/it's $HOME `café`.png", mode: 'fill', color: '#1e1e2e', outputName: null };
          return {
            assumed: [
              b.assumedImagePath('Wallpapers', 'a/b.png'),
              b.assumedImagePath('Pictures', 'x.png'),
              b.assumedImagePath('', 'x.png'),
            ],
            swaybgCmd: cmd('swaybg', {}),
            swaybgAbsCmd: b.formatCommand('swaybg', abs),
            gsettingsCmd: b.formatCommand('gsettings', { outputName: null, imagePath: '$HOME/Pictures/it\\'s $HOME %x.png', mode: 'fill', color: '#1e1e2e' }),
            gsettingsAbsCmd: b.formatCommand('gsettings', { outputName: null, imagePath: "/srv/it's #1 %.png", mode: 'fill', color: '#1e1e2e' }),
            plasmaCmd: b.formatCommand('plasma', { outputName: null, imagePath: '$HOME/Pictures/a b.png', mode: 'fill', color: '#1e1e2e' }),
            niriSnip: snip('niri', 'swaybg', {}).text,
            niriAbsSnip: b.formatSnippet('niri', 'swaybg', { outputName: 'eDP-1', imagePath: "/srv/a b.png", mode: 'fill', color: '#1e1e2e' }).text,
            hyprSnip: snip('hyprland', 'swaybg', {}).text,
            labwcSnip: snip('labwc', 'swaybg', {}).text,
            swayOutputSnip: b.formatSnippet('sway-output', 'swaybg', { outputName: null, imagePath: '$HOME/Pictures/a b.png', mode: 'fit', color: '#1e1e2e' }).text,
            swayExecSnip: snip('sway', 'swaybg', {}).text,
            swaybgStretchTile: b.formatCommand('swaybg', { outputName: null, imagePath: '/p/x.png', mode: 'tile', color: '#000000' }),
            fehCmd: b.formatCommand('feh', { outputName: null, imagePath: '/p/x.png', mode: 'center', color: '#101010' }),
            xwallCmd: b.formatCommand('xwallpaper', { outputName: null, imagePath: '/p/x.png', mode: 'fill', color: '#101010' }),
            dims: [
              b.placement('swaybg', 'fill', 1920, 1080, { bufferWidth: 1920, bufferHeight: 1080 }, {}).ops[0],
              b.placement('swaybg', 'fit', 1920, 1080, { bufferWidth: 2560, bufferHeight: 1080 }, {}).ops[0],
              b.placement('swaybg', 'center', 333, 211, { bufferWidth: 1920, bufferHeight: 1080 }, {}).ops[0],
            ],
            headers: [
              h.parseHeader(new Uint8Array(PNG)), h.parseHeader(new Uint8Array(GIF)), h.parseHeader(new Uint8Array(BMP)),
              h.parseHeader(new Uint8Array(WEBPX)), h.parseHeader(new Uint8Array(WEBPL)), h.parseHeader(new Uint8Array(JPG)),
              h.parseHeader(new Uint8Array([1, 2, 3])),
            ],
            ext: [h.extensionOf('A.PNG'), h.isImageName('notes.txt'), h.isImageName('x.webp')],
            fmt: [h.formatBytes(512), h.formatBytes(1536), h.formatBytes(5 * 1024 * 1024)],
            norm: [m.normalizeHexColor('ABCDEF'), m.normalizeHexColor('nope')],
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

        check(r["assumed"] == ["$HOME/Pictures/Wallpapers/a/b.png", "$HOME/Pictures/x.png", "$HOME/Pictures/x.png"],
              f"assumed path rules: {r['assumed']}")

        # Every command is run through /bin/sh with a stub setter; $HOME must expand.
        argv = sh(r["swaybgCmd"], fake_home)
        check(argv == ["-i", f"{fake_home}/Pictures/it's $HOME `café`.png", "-m", "fill", "-c", "#1e1e2e"],
              f"swaybg command expands $HOME and keeps the name literal: {argv}")
        argv = sh(r["swaybgAbsCmd"], fake_home)
        check(argv == ["-i", "/srv/it's $HOME `café`.png", "-m", "fill", "-c", "#1e1e2e"], f"absolute path quoting: {argv}")
        # The plasma tool name has hyphens, which no sh accepts as a function, so stub it by name.
        argv = sh(r["plasmaCmd"].replace("plasma-apply-wallpaperimage ", "printf '%s\\n' "), fake_home)
        check(argv == ["--fill-mode", "preserveAspectCrop", f"{fake_home}/Pictures/a b.png"],
              f"plasma command expands $HOME with spaces: {argv}")
        argv = sh(r["gsettingsCmd"], fake_home)
        uri = f"'file://{fake_home}/Pictures/it%27s%20%24HOME%20%25x.png'"
        check(argv[:3] == ["set", "org.gnome.desktop.background", "picture-uri"] and argv[3] == uri,
              f"gsettings picture-uri expands $HOME and encodes the name: {argv[:4]}")
        check(not any("$HOME" in a for a in argv), "gsettings output has no literal $HOME left")

        # niri has no shell: the $HOME path must go through sh -c.
        words = kdl_strings(r["niriSnip"])
        check(words[:2] == ["sh", "-c"], f"niri snippet wraps $HOME paths in sh -c: {words[:2]}")
        inner = sh(words[2], fake_home)
        check(inner == ["-i", f"{fake_home}/Pictures/Wallpapers/a b.png", "-m", "fill", "-c", "#1e1e2e"], f"niri sh -c argv: {inner}")
        words = kdl_strings(r["niriAbsSnip"])
        check(words[0] == "swaybg" and "/srv/a b.png" in words, f"niri absolute path stays a plain argv: {words}")

        # Shell-run snippets: strip the trailing " &" and run them.
        # hyprlang doubles '#' (its comment marker), so undo that before running.
        hypr = r["hyprSnip"].replace("exec-once = ", "").replace("##", "#").rstrip(" &")
        for key, text in (("hyprSnip", hypr), ("labwcSnip", r["labwcSnip"].rstrip(" &"))):
            argv = sh(text, fake_home)
            check(argv[1] == f"{fake_home}/Pictures/Wallpapers/a b.png", f"{key} expands $HOME: {argv}")
        argv = sway_exec_argv(r["swayExecSnip"], fake_home)
        check(argv[1] == f"{fake_home}/Pictures/Wallpapers/a b.png", f"sway exec snippet expands $HOME: {argv}")
        path = sway_output_bg_argv_path(r["swayOutputSnip"], fake_home)
        check(path == f"{fake_home}/Pictures/a b.png", f"sway output bg expands $HOME: {path}")

        check(r["swaybgStretchTile"] == "swaybg -i '/p/x.png' -m tile -c '#000000'", f"swaybg tile command: {r['swaybgStretchTile']}")
        check(r["fehCmd"].startswith("feh --bg-center") or "--bg-center" in r["fehCmd"], f"feh centre command: {r['fehCmd']}")
        check("--output all" in r["xwallCmd"], f"xwallpaper defaults to all outputs: {r['xwallCmd']}")

        d = r["dims"]
        check(d[0] == {"sx": 0, "sy": 0, "sw": 1920, "sh": 1080, "dx": 0, "dy": 0, "dw": 1920, "dh": 1080}
              or (d[0]["dx"] == 0 and d[0]["dy"] == 0 and d[0]["dw"] == 1920 and d[0]["dh"] == 1080),
              f"fill of 1080p into 1080p is an exact fit: {d[0]}")
        check(d[1]["dw"] == 1920 and d[1]["dh"] == 1080 and round(d[1]["dx"]) == 320, f"fit letterboxes 16:9 into 2560x1080: {d[1]}")
        check(d[2]["dw"] == 333 and d[2]["dh"] == 211, f"center keeps image size: {d[2]}")

        h = r["headers"]
        check(h[0] == {"format": "png", "width": 1920, "height": 1080}, f"PNG header: {h[0]}")
        check(h[1] == {"format": "gif", "width": 320, "height": 200}, f"GIF header: {h[1]}")
        check(h[2] == {"format": "bmp", "width": 640, "height": 480}, f"BMP header (top-down): {h[2]}")
        check(h[3] == {"format": "webp", "width": 800, "height": 600}, f"WebP VP8X header: {h[3]}")
        check(h[4] == {"format": "webp", "width": 333, "height": 211}, f"WebP VP8L header: {h[4]}")
        check(h[5] == {"format": "jpeg", "width": 1200, "height": 800}, f"JPEG header behind EXIF: {h[5]}")
        check(h[6] is None, "unknown bytes give null")
        check(r["ext"] == ["png", False, True], f"extension helpers: {r['ext']}")
        check(r["fmt"] == ["512 B", "1.5 KB", "5.0 MB"], f"byte formatting: {r['fmt']}")
        check(r["norm"] == ["#abcdef", "#1e1e2e"], f"hex normalisation: {r['norm']}")
    finally:
        chrome.close()
        site.close()
        shutil.rmtree(fake_home, ignore_errors=True)

    print()
    if FAILS:
        print(f"{len(FAILS)} check(s) failed")
        return 1
    print("all unit checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
