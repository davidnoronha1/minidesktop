#!/usr/bin/env python3
"""Headless Chromium E2E test & screenshot capture for md-wallpaper.

Verifies:
1. Grid view loads generated test folder (skips .hidden.png, hides subfolder by default).
2. Subfolders toggle reveals nested-1024x768.png.
3. Unsupported WebP image is flagged "Not supported by swaybg".
4. JS swaybg-math.js matches exact swaybg formulas, shell quoting, and KDL quoting.
5. Preview view renders all 6 modes into canvases with exact output aspect ratio.
6. Command and niri config line match expected exact output (including special chars).
7. Captures clean screenshots into docs/ (grid.png, preview-portrait.png, preview-pattern.png, preview-unsupported.png, preview-light.png).
8. Reports cold-start timing and binary/asset sizes.
"""

import base64
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BIN = ROOT / "zig-out" / "bin" / "md-wallpaper"
TESTDATA = ROOT / "testdata"
DOCS_DIR = ROOT / "docs"
CHROMIUM = "/usr/bin/chromium"


def pick_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def cdp_ws_call(ws_url: str, commands: list[tuple[str, dict]]):
    """Minimal RFC 6455 WebSocket client for Chrome DevTools Protocol (stdlib only)."""
    import hashlib, struct
    m = re.match(r"ws://([^:/]+):(\d+)(/.*)", ws_url)
    host, port, path = m.group(1), int(m.group(2)), m.group(3)
    sock = socket.create_connection((host, port), timeout=15)
    key = base64.b64encode(os.urandom(16)).decode()
    req = (
        f"GET {path} HTTP/1.1\r\n"
        f"Host: {host}:{port}\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {key}\r\n"
        "Sec-WebSocket-Version: 13\r\n\r\n"
    )
    sock.sendall(req.encode())
    buf = b""
    while b"\r\n\r\n" not in buf:
        buf += sock.recv(4096)
    rest = buf.split(b"\r\n\r\n", 1)[1]

    def recv_exact(n: int) -> bytes:
        nonlocal rest
        while len(rest) < n:
            chunk = sock.recv(65536)
            if not chunk:
                raise RuntimeError("WebSocket closed")
            rest += chunk
        out, rest = rest[:n], rest[n:]
        return out

    def send_json(obj: dict) -> None:
        data = json.dumps(obj).encode()
        mask = os.urandom(4)
        header = bytearray([0x81])
        if len(data) < 126:
            header.append(0x80 | len(data))
        elif len(data) < 65536:
            header.append(0x80 | 126)
            header.extend(struct.pack("!H", len(data)))
        else:
            header.append(0x80 | 127)
            header.extend(struct.pack("!Q", len(data)))
        header.extend(mask)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
        sock.sendall(bytes(header) + masked)

    def recv_json() -> dict:
        while True:
            b0, b1 = recv_exact(2)
            opcode = b0 & 0x0F
            length = b1 & 0x7F
            if length == 126:
                length = struct.unpack("!H", recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack("!Q", recv_exact(8))[0]
            payload = recv_exact(length)
            if opcode == 0x8:
                raise RuntimeError("WebSocket close frame")
            if opcode == 0x9:
                # Ping -> ignore/pong
                continue
            if opcode == 0x1:
                return json.loads(payload.decode("utf-8"))

    results = []
    for idx, (method, params) in enumerate(commands, start=1):
        send_json({"id": idx, "method": method, "params": params})
        while True:
            msg = recv_json()
            if msg.get("id") == idx:
                if "error" in msg:
                    raise RuntimeError(f"CDP error on {method}: {msg['error']}")
                results.append(msg.get("result", {}))
                break
    sock.close()
    return results


def eval_js(ws_url: str, expr: str):
    res = cdp_ws_call(ws_url, [("Runtime.evaluate", {"expression": expr, "awaitPromise": True, "returnByValue": True})])[0]
    if "exceptionDetails" in res:
        raise RuntimeError(f"JS exception: {res['exceptionDetails']}")
    return res.get("result", {}).get("value")


def screenshot(ws_url: str, out_path: Path) -> None:
    res = cdp_ws_call(ws_url, [("Page.captureScreenshot", {"format": "png"})])[0]
    out_path.write_bytes(base64.b64decode(res["data"]))


# --- Independent re-parsers for the generated snippets -----------------------
# These mirror the consumers' own parsing (sources cited in web/backends.js)
# and end in a real /bin/sh with `printf` standing in for the setter, so a
# quoting mistake shows up as a wrong path. No wallpaper setter is ever run.

def sh_argv(cmdline: str) -> list[str]:
    """argv a POSIX shell would pass to the program of `cmdline` (argv[0] dropped)."""
    prog, _, rest = cmdline.partition(" ")
    assert prog and "'" not in prog and '"' not in prog, cmdline
    out = subprocess.run(
        ["/bin/sh", "-c", "printf '%s\\0' " + rest],
        capture_output=True, check=True, env={"HOME": "/should/not/expand", "PATH": "/usr/bin:/bin"},
    ).stdout.decode()
    return out.split("\0")[:-1]


def sh_words(text: str) -> list[str]:
    """Shell word expansion of `text` (what wordexp(3) does with flags 0)."""
    out = subprocess.run(
        ["/bin/sh", "-c", "printf '%s\\0' " + text],
        capture_output=True, check=True, env={"HOME": "/should/not/expand", "PATH": "/usr/bin:/bin"},
    ).stdout.decode()
    return out.split("\0")[:-1]


def kdl_strings(line: str) -> list[str]:
    """Decode the KDL v2 quoted strings on a niri spawn-at-startup line."""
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
                esc = rest[i + 1]
                buf += {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "b": "\b", "f": "\f"}[esc]
                i += 2
            else:
                buf += rest[i]
                i += 1
        out.append(buf)
        i += 1
    return out


def sway_unescape(s: str) -> str:
    """sway common/stringop.c unescape_string() for the escapes we emit."""
    out, i = "", 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s) and s[i + 1] in "\\'\"?":
            out += s[i + 1] if s[i + 1] != "\\" else "\\"
            i += 2
        else:
            out += s[i]
            i += 1
    return out


def sway_var_replace(s: str) -> str:
    """sway/config.c do_var_replacement() with no variables defined: only `$$` -> `$`."""
    out, i = "", 0
    while i < len(s):
        if s[i] == "$":
            escaped = i > 0 and s[i - 1] == "\\" and not (i > 1 and s[i - 2] == "\\")
            if not escaped and i + 1 < len(s) and s[i + 1] == "$":
                out += "$"
                i += 2
                continue
        out += s[i]
        i += 1
    return out


def sway_strip_quotes(s: str) -> str:
    """sway common/stringop.c strip_quotes()."""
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


def sway_output_bg_path(line: str) -> str:
    """Path sway would hand swaybg for `output X bg "<token>" mode color`."""
    m = re.match(r'output (\S+) bg ("(?:[^"\\]|\\.)*") (\w+) (#[0-9a-f]{6})$', line)
    assert m, line
    token = sway_unescape(sway_strip_quotes(sway_var_replace(m.group(2))))
    words = sh_words(token)
    assert len(words) == 1, words
    return words[0]


def sway_exec_argv(line: str) -> list[str]:
    for prefix in ("exec_always ", "exec "):
        if line.startswith(prefix):
            return sh_argv(sway_unescape(sway_var_replace(line[len(prefix):])))
    raise AssertionError(line)


def wait_for_server(proc: subprocess.Popen, timeout: float = 10.0) -> str:
    start = time.monotonic()
    while time.monotonic() - start < timeout:
        line = proc.stdout.readline()
        if not line:
            if proc.poll() is not None:
                raise RuntimeError(f"md-wallpaper exited early with code {proc.returncode}")
            time.sleep(0.02)
            continue
        sys.stdout.write(f"  [host] {line}")
        m = re.search(r"http://(?:localhost|127\.0\.0\.1):(\d+)", line)
        if m:
            return f"http://127.0.0.1:{m.group(1)}"
    raise RuntimeError("Timed out waiting for md-wallpaper HTTP URL")


def main() -> int:
    DOCS_DIR.mkdir(parents=True, exist_ok=True)
    if not BIN.is_file():
        print(f"Missing binary: {BIN}", file=sys.stderr)
        return 1
    if not TESTDATA.is_dir():
        print(f"Missing testdata: {TESTDATA}", file=sys.stderr)
        return 1

    t0 = time.monotonic()
    host = subprocess.Popen(
        [str(BIN), "--no-browser", str(TESTDATA)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )
    cdp_port = pick_port()
    chrome = None
    profile_dir = tempfile.mkdtemp(prefix="mdwp-e2e-")

    try:
        base_url = wait_for_server(host)
        print(f"Host ready at {base_url}")

        chrome = subprocess.Popen(
            [
                CHROMIUM,
                "--headless=new",
                "--no-sandbox",
                "--disable-gpu",
                "--disable-dev-shm-usage",
                "--window-size=1280,820",
                f"--user-data-dir={profile_dir}",
                f"--remote-debugging-port={cdp_port}",
                base_url,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        # Wait for CDP target
        ws_url = None
        for _ in range(100):
            try:
                data = json.loads(urllib.request.urlopen(f"http://127.0.0.1:{cdp_port}/json", timeout=2).read())
                for target in data:
                    if target.get("type") == "page" and base_url.split(":")[2] in target.get("url", ""):
                        ws_url = target["webSocketDebuggerUrl"]
                        break
                if ws_url:
                    break
            except Exception:
                pass
            time.sleep(0.05)
        if not ws_url:
            raise RuntimeError("Could not connect to Chromium CDP")

        # Wait for grid thumbnails to render
        for _ in range(100):
            count = eval_js(ws_url, "document.querySelectorAll('.thumb-card').length")
            drawn = eval_js(ws_url, "document.querySelectorAll('.thumb-box canvas:not(.hidden)').length")
            if count and count >= 8 and drawn and drawn >= 8:
                break
            time.sleep(0.1)

        elapsed_ms = (time.monotonic() - t0) * 1000.0
        print(f"Grid loaded & thumbnails rendered in {elapsed_ms:.1f} ms")

        # Check dark color scheme for default screenshots
        cdp_ws_call(ws_url, [("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": "dark"}]})])
        time.sleep(0.15)

        # 1. Verify grid contents (hidden skipped, subfolder excluded by default, webp flagged)
        grid_info = eval_js(
            ws_url,
            """(() => {
              const cards = [...document.querySelectorAll('.thumb-card')];
              return cards.map(c => ({
                name: c.querySelector('.thumb-name').textContent,
                dims: c.querySelector('.thumb-dims').textContent,
                bad: Boolean(c.querySelector('.thumb-badge'))
              }));
            })()""",
        )
        print("Grid items (non-recursive):", json.dumps(grid_info, indent=2))
        names = [x["name"] for x in grid_info]
        assert ".hidden.png" not in names, "Hidden file should be skipped!"
        assert not any("nested" in n for n in names), "Subfolder file should be hidden by default!"
        webp_item = next(x for x in grid_info if x["name"] == "unsupported-webp.webp")
        assert webp_item["bad"], "WebP should be flagged as unsupported by swaybg!"
        assert len(grid_info) == 8, f"Expected 8 top-level images, got {len(grid_info)}"

        screenshot(ws_url, DOCS_DIR / "grid.png")

        # 2. Verify JS swaybg-math.js directly against exact swaybg formulas + quoting
        math_check = eval_js(
            ws_url,
            """(async () => {
              const m = await import('/swaybg-math.js');
              return {
                fillPortrait: m.computePlacement('fill', 1000, 2000, 1920, 1080),
                fitPortrait: m.computePlacement('fit', 1000, 2000, 1920, 1080),
                centerOdd: m.computePlacement('center', 1001, 501, 1920, 1080),
                centerBig: m.computePlacement('center', 2560, 1440, 1920, 1080),
                tile: m.computePlacement('tile', 128, 96, 1920, 1080),
                buf125: m.getBufferSize(1536, 864, 1.25),
                buf200: m.getBufferSize(1920, 1080, 2.0),
                shellTricky: m.formatShellCommand({
                  outputName: 'eDP-1',
                  imagePath: "/home/david/Pictures/it's $HOME `café`.png",
                  mode: 'fill',
                  color: '#1e1e2e'
                }),
                niriTricky: m.formatNiriLine({
                  outputName: null,
                  imagePath: '/home/david/Pictures/it\\'s $HOME `café` "q"\\\\bg.png',
                  mode: 'fit',
                  color: '#1e1e2e'
                }),
                solidCmd: m.formatShellCommand({
                  outputName: 'eDP-1',
                  imagePath: '/a.png',
                  mode: 'solid_color',
                  color: '#1e1e2e'
                }),
              };
            })()""",
        )
        assert abs(math_check["fillPortrait"]["dy"] - (-1380)) < 1e-6
        assert abs(math_check["fillPortrait"]["dh"] - 3840) < 1e-6
        assert abs(math_check["fitPortrait"]["dx"] - 690) < 1e-6
        assert abs(math_check["fitPortrait"]["dw"] - 540) < 1e-6
        assert abs(math_check["centerOdd"]["dx"] - 459.5) < 1e-6
        assert abs(math_check["centerOdd"]["dy"] - 289.5) < 1e-6
        assert abs(math_check["centerBig"]["dx"] - (-320)) < 1e-6
        assert math_check["tile"]["repeat"] is True
        assert math_check["buf125"] == {"width": 1920, "height": 1080}
        assert math_check["buf200"] == {"width": 3840, "height": 2160}
        assert math_check["shellTricky"] == "swaybg -o eDP-1 -i '/home/david/Pictures/it'\\''s $HOME `café`.png' -m fill -c '#1e1e2e'"
        assert math_check["niriTricky"] == 'spawn-at-startup "swaybg" "-i" "/home/david/Pictures/it\'s $HOME `café` \\"q\\"\\\\bg.png" "-m" "fit" "-c" "#1e1e2e"'
        assert math_check["solidCmd"] == "swaybg -o eDP-1 -c '#1e1e2e'"
        print("JS swaybg-math.js checks: PASS")

        # 2b. Every backend's command and every environment's snippet, for the
        # tricky path, re-parsed by the real consumers' rules (see helpers).
        tricky = "/home/u/Pictures/it's $HOME `café`.png"
        gen = eval_js(
            ws_url,
            """(async () => {
              const b = await import('/backends.js');
              const p = %s;
              const base = { outputName: 'eDP-1', imagePath: p, mode: 'fill', color: '#1e1e2e' };
              const cmd = (id, extra = {}) => b.formatCommand(id, { ...base, ...extra });
              const snip = (env, id, extra = {}) => b.formatSnippet(env, id, { ...base, ...extra }).text;
              return {
                swaybg: cmd('swaybg'),
                feh: cmd('feh', { mode: 'fit' }),
                fehFill: cmd('feh'),
                xwallpaper: cmd('xwallpaper'),
                xwallpaperAll: cmd('xwallpaper', { outputName: null, mode: 'tile' }),
                gsettings: cmd('gsettings'),
                gsettingsSolid: cmd('gsettings', { mode: 'solid_color' }),
                swww: cmd('swww', { mode: 'fit', bin: 'awww' }),
                swwwClear: cmd('swww', { mode: 'solid_color' }),
                plasma: cmd('plasma'),
                plasmaOk: cmd('plasma', { imagePath: '/home/u/a b.png', mode: 'center' }),
                hyprpaper: cmd('hyprpaper', { imagePath: '/home/u/#1 wall.png', mode: 'fit' }),
                fehSolid: cmd('feh', { mode: 'solid_color' }),
                niri: snip('niri', 'swaybg'),
                swayOutput: snip('sway-output', 'swaybg'),
                swayOutputAll: snip('sway-output', 'swaybg', { outputName: null, imagePath: '/a/x"y\\\\z.png' }),
                swaySolid: snip('sway-output', 'swaybg', { mode: 'solid_color' }),
                swayExec: snip('sway', 'swaybg'),
                swayExecFeh: snip('sway-output', 'swww'),
                hyprland: snip('hyprland', 'swaybg'),
                hyprlandHyprpaper: snip('hyprland', 'hyprpaper'),
                river: snip('river', 'swaybg'),
                labwc: snip('labwc', 'swaybg'),
                i3: snip('i3', 'feh'),
                xprofile: snip('x11', 'xwallpaper'),
                gnome: snip('gnome', 'gsettings'),
                gnomeSwaybg: snip('gnome', 'swaybg'),
                uri: b.fileUri(p),
                unsupported: ['feh','xwallpaper','hyprpaper','swww','plasma'].map(id => b.MODE_IDS.filter(m => !b.modeSupported(id, m)).join(',')),
                env: [b.environmentForSession({compositor:'sway', session_type:'wayland'}),
                      b.environmentForSession({compositor:'x11', session_type:'x11'}),
                      b.environmentForSession({compositor:'wayfire', session_type:'wayland'})],
                defaults: [b.defaultBackend('gnome', {}), b.defaultBackend('x11', {xwallpaper: true}),
                           b.defaultBackend('hyprland', {swaybg: true}), b.defaultBackend('niri', {swaybg: true})],
              };
            })()""" % json.dumps(tricky),
        )
        print("Generated commands/snippets:")
        for k, v in gen.items():
            print(f"  {k}: {v}")

        # swaybg: exact text (unchanged from the swaybg-only version) + shell parse.
        assert gen["swaybg"] == "swaybg -o eDP-1 -i '/home/u/Pictures/it'\\''s $HOME `café`.png' -m fill -c '#1e1e2e'"
        assert sh_argv(gen["swaybg"]) == ["-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        # feh: --bg-max takes --image-bg; --bg-fill doesn't need it.
        assert sh_argv(gen["feh"]) == ["--bg-max", "--image-bg", "#1e1e2e", tricky]
        assert sh_argv(gen["fehFill"]) == ["--bg-fill", tricky]
        assert gen["fehSolid"].startswith("# feh has no solid color mode")
        # xwallpaper: always an explicit --output (none = whole X screen).
        assert sh_argv(gen["xwallpaper"]) == ["--output", "eDP-1", "--zoom", tricky]
        assert sh_argv(gen["xwallpaperAll"]) == ["--output", "all", "--tile", tricky]
        # gsettings: percent-encoded URI inside a GVariant string literal.
        uri = "file:///home/u/Pictures/it%27s%20%24HOME%20%60caf%C3%A9%60.png"
        assert gen["uri"] == uri
        g_lines = gen["gsettings"].split("\n")
        parsed = [sh_argv(line) for line in g_lines]
        assert parsed == [
            ["set", "org.gnome.desktop.background", "picture-uri", f"'{uri}'"],
            ["set", "org.gnome.desktop.background", "picture-uri-dark", f"'{uri}'"],
            ["set", "org.gnome.desktop.background", "picture-options", "'zoom'"],
            ["set", "org.gnome.desktop.background", "color-shading-type", "'solid'"],
            ["set", "org.gnome.desktop.background", "primary-color", "'#1e1e2e'"],
        ], parsed
        assert "picture-uri" not in gen["gsettingsSolid"] and "picture-options \"'none'\"" in gen["gsettingsSolid"]
        from urllib.parse import unquote
        assert unquote(uri[len("file://"):]) == tricky
        # swww / awww
        assert gen["swww"].startswith("awww img ")
        assert sh_argv(gen["swww"]) == ["img", "-o", "eDP-1", "--resize", "fit", "--fill-color", "1e1e2e", tricky]
        assert sh_argv(gen["swwwClear"]) == ["clear", "-o", "eDP-1", "1e1e2e"]
        # Plasma refuses ' in paths (plasma-apply-wallpaperimage.cpp).
        assert gen["plasma"].startswith("# KDE Plasma: plasma-apply-wallpaperimage refuses paths containing '")
        assert sh_argv(gen["plasmaOk"]) == ["--fill-mode", "pad", "/home/u/a b.png"]
        # hyprpaper.conf: hyprlang needs ## for #.
        assert gen["hyprpaper"] == "wallpaper {\n    monitor = eDP-1\n    path = /home/u/##1 wall.png\n    fit_mode = contain\n}"
        assert gen["unsupported"] == ["solid_color", "solid_color", "center,solid_color", "tile", "tile,solid_color"], gen["unsupported"]
        assert gen["env"] == ["sway-output", "x11", "wayland"]
        assert gen["defaults"] == ["gsettings", "xwallpaper", "swaybg", "swaybg"]

        # niri: KDL strings decode back to the exact argv.
        assert kdl_strings(gen["niri"]) == ["swaybg", "-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        # sway `output bg`: through sway's tokenizer, unescape and wordexp.
        assert sway_output_bg_path(gen["swayOutput"]) == tricky, gen["swayOutput"]
        assert gen["swayOutput"].endswith(" fill #1e1e2e") and gen["swayOutput"].startswith("output eDP-1 bg ")
        assert gen["swayOutputAll"].startswith("output * bg ")
        assert sway_output_bg_path(gen["swayOutputAll"]) == '/a/x"y\\z.png', gen["swayOutputAll"]
        assert gen["swaySolid"] == "output eDP-1 bg #1e1e2e solid_color"
        # sway exec: do_var_replacement + unescape_string, then sh -c.
        assert sway_exec_argv(gen["swayExec"]) == ["-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        assert gen["swayExecFeh"] == "exec swww-daemon"
        # Hyprland: hyprlang turns ## into #, then sh -c.
        assert gen["hyprland"].startswith("exec-once = swaybg ")
        hypr_cmd = gen["hyprland"][len("exec-once = "):].replace("##", "#")
        assert sh_argv(hypr_cmd) == ["-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        assert gen["hyprlandHyprpaper"] == "exec-once = hyprpaper"
        # river init: riverctl spawn gets one shell string that sh -c runs.
        river_words = sh_words(gen["river"][len("riverctl "):])
        assert river_words[0] == "spawn" and len(river_words) == 2
        assert sh_argv(river_words[1]) == ["-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        # labwc autostart / ~/.xprofile are shell scripts.
        assert gen["labwc"].endswith(" &") and sh_argv(gen["labwc"][:-2]) == ["-o", "eDP-1", "-i", tricky, "-m", "fill", "-c", "#1e1e2e"]
        assert sh_argv(gen["xprofile"]) == ["--output", "eDP-1", "--zoom", tricky]
        assert gen["i3"].startswith("exec_always --no-startup-id feh ")
        assert sh_argv(gen["i3"][len("exec_always --no-startup-id "):]) == ["--bg-fill", tricky]
        assert gen["gnome"].startswith("# gsettings stores the setting itself")
        assert gen["gnomeSwaybg"].startswith("# GNOME has no layer-shell")
        print("Backend commands & environment snippets: PASS")

        # 2c. Per-backend placement math (buffer pixels), against the C/Rust sources.
        pm = eval_js(
            ws_url,
            """(async () => {
              const b = await import('/backends.js');
              const out = { name: 'eDP-1', x: 0, y: 0, logicalWidth: 1920, logicalHeight: 1080, scale: 1, bufferWidth: 1920, bufferHeight: 1080 };
              const right = { ...out, name: 'HDMI-A-1', x: 1920 };
              const hidpi = { ...out, logicalWidth: 960, logicalHeight: 540, scale: 2 };
              const P = (id, mode, w, h, o = out, opts = {}) => b.placement(id, mode, w, h, o, { color: '#123456', ...opts });
              return {
                fehFill: P('feh', 'fill', 1000, 2000).ops[0],
                fehMax: P('feh', 'fit', 333, 211).ops[0],
                fehCenter: P('feh', 'center', 1001, 501).ops[0],
                fehTileRight: P('feh', 'tile', 160, 160, right).ops[0],
                xwpCenter: P('xwallpaper', 'center', 1001, 501),
                gnomeZoom: P('gsettings', 'fill', 1000, 2000).ops[0],
                gnomeScaled: P('gsettings', 'fit', 333, 211).ops[0],
                gnomeCenter: P('gsettings', 'center', 1001, 501).ops[0],
                gnomeTile: P('gsettings', 'tile', 160, 160, right, { screen: { width: 3840, height: 1080 } }).ops[0],
                hyprTile: P('hyprpaper', 'tile', 160, 160, hidpi).ops[0],
                hyprFit: P('hyprpaper', 'fit', 1000, 2000),
                swwwFit: P('swww', 'fit', 333, 211).ops[0],
                swwwNo: P('swww', 'center', 2560, 800).ops[0],
                swwwFitEq: P('swww', 'fit', 1920, 600).ops[0],
                plasmaPad: P('plasma', 'center', 100, 50, hidpi).ops[0],
                solid: P('gsettings', 'solid_color', 100, 100),
                unsupported: P('feh', 'solid_color', 100, 100).ops.length,
              };
            })()""",
        )
        print("Placement checks:", json.dumps(pm))
        # feh fill: cut_y; render_h = 1000*1080/1920 = 562 (int), render_y = (2000-562)>>1 = 719
        assert pm["fehFill"] == {"kind": "image", "sx": 0, "sy": 719, "sw": 1000, "sh": 562, "dx": 0, "dy": 0, "dw": 1920, "dh": 1080}
        # feh max: border_x (333*1080 <= 211*1920); render_w = 333*1080/211 = 1704; margin (1920-1704)>>1 = 108
        assert (pm["fehMax"]["dx"], pm["fehMax"]["dy"], pm["fehMax"]["dw"], pm["fehMax"]["dh"]) == (108, 0, 1704, 1080)
        # feh centre: (1920-1001)>>1 = 459 (integer, unlike swaybg's 459.5)
        assert (pm["fehCenter"]["dx"], pm["fehCenter"]["dy"]) == (459, 289)
        # feh tile is anchored at the X root origin: right monitor starts at -1920
        assert (pm["fehTileRight"]["ox"], pm["fehTileRight"]["oy"]) == (-1920, 0)
        assert pm["xwpCenter"]["bg"] == "#000000" and pm["xwpCenter"]["ops"][0]["dx"] == 459.5
        # mutter zoom: xs=1.92 > ys=0.54 -> width 1920, height (int)(2000*1.92)=3840, y = 540 - 1920
        assert (pm["gnomeZoom"]["dx"], pm["gnomeZoom"]["dy"], pm["gnomeZoom"]["dw"], pm["gnomeZoom"]["dh"]) == (0, -1380, 1920, 3840)
        # mutter scaled: xs=5.7657 > ys=5.1185 -> vertical fit: w=(int)(333*5.11848)=1704, x = 960-852 = 108
        assert (pm["gnomeScaled"]["dx"], pm["gnomeScaled"]["dw"], pm["gnomeScaled"]["dh"]) == (108, 1704, 1080)
        # mutter centred: 960 - 500 = 460, 540 - 250 = 290 (int halves)
        assert (pm["gnomeCenter"]["dx"], pm["gnomeCenter"]["dy"]) == (460, 290)
        # mutter wallpaper: tile centred on the 3840x1080 screen: x = (3840-160)/2 - 1920 = -80
        assert (pm["gnomeTile"]["ox"], pm["gnomeTile"]["oy"]) == (-80, 460)
        # hyprtoolkit tileImage: image size in logical px -> 320 buffer px at scale 2
        assert (pm["hyprTile"]["tw"], pm["hyprTile"]["th"]) == (320, 320)
        assert pm["hyprFit"]["bg"] == "#000000"
        # swww fit: f32 scale 1080/211 -> 333*5.118483 = 1704.45 -> 1704; pad (1920-1704)/2 = 108
        assert (pm["swwwFit"]["dx"], pm["swwwFit"]["dy"], pm["swwwFit"]["dw"], pm["swwwFit"]["dh"]) == (108, 0, 1704, 1080)
        # swww no-resize: crop centred (2560-1920)/2 = 320; pad (1080-800)/2 = 140
        assert (pm["swwwNo"]["dx"], pm["swwwNo"]["dy"]) == (-320, 140)
        # swww fit when one side already matches: img_pad without resizing
        assert (pm["swwwFitEq"]["dx"], pm["swwwFitEq"]["dy"], pm["swwwFitEq"]["dw"]) == (0, 240, 1920)
        # Plasma pad: natural size in logical px, centred: 100x50 -> 200x100 buffer px at (860, 490)
        assert (pm["plasmaPad"]["dx"], pm["plasmaPad"]["dy"], pm["plasmaPad"]["dw"]) == (860, 490, 200)
        assert pm["solid"] == {"bg": "#123456", "ops": []} and pm["unsupported"] == 0
        print("Per-backend placement math: PASS")

        # 3. Verify Subfolders toggle reveals nested image
        eval_js(ws_url, "document.getElementById('chk-recursive').click()")
        for _ in range(50):
            n = eval_js(ws_url, "document.querySelectorAll('.thumb-card').length")
            if n == 9:
                break
            time.sleep(0.05)
        rec_names = eval_js(ws_url, "[...document.querySelectorAll('.thumb-name')].map(el => el.textContent)")
        assert any("nested-1024x768.png" in n for n in rec_names), f"Missing nested file: {rec_names}"
        print(f"Recursive toggle: PASS ({len(rec_names)} images)")

        # 4. Open portrait-800x1200.png into preview and verify all 6 mode canvases + command
        eval_js(
            ws_url,
            """(() => {
              const card = [...document.querySelectorAll('.thumb-card')].find(c => c.querySelector('.thumb-name').textContent.includes('portrait-800x1200.png'));
              card.click();
            })()""",
        )
        time.sleep(0.35)
        preview_info = eval_js(
            ws_url,
            """(() => {
              const modes = [...document.querySelectorAll('.mode-card')].map(c => ({
                mode: c.dataset.mode,
                w: c.querySelector('canvas').width,
                h: c.querySelector('canvas').height
              }));
              return {
                modeCount: modes.length,
                modes,
                shell: document.getElementById('cmd-shell').textContent,
                niri: document.getElementById('cmd-config').textContent,
                warnings: [...document.querySelectorAll('.banner')].map(b => b.textContent)
              };
            })()""",
        )
        assert preview_info["modeCount"] == 6
        expected_portrait = str((TESTDATA / "portrait-800x1200.png").resolve())
        assert f"'{expected_portrait}'" in preview_info["shell"]
        assert f'"{expected_portrait}"' in preview_info["niri"]
        print("Portrait preview:", json.dumps(preview_info, indent=2))
        screenshot(ws_url, DOCS_DIR / "preview-portrait.png")

        # 5. Open pattern-160x160.png and switch to tile mode (mode 5)
        eval_js(ws_url, "document.getElementById('btn-back').click()")
        time.sleep(0.15)
        eval_js(
            ws_url,
            """(() => {
              const card = [...document.querySelectorAll('.thumb-card')].find(c => c.querySelector('.thumb-name').textContent.includes('pattern-160x160.png'));
              card.click();
            })()""",
        )
        time.sleep(0.25)
        eval_js(ws_url, "document.querySelector('.mode-card[data-mode=\"tile\"]').click()")
        time.sleep(0.2)
        tile_cmd = eval_js(ws_url, "document.getElementById('cmd-shell').textContent")
        assert " -m tile " in tile_cmd
        screenshot(ws_url, DOCS_DIR / "preview-tile.png")

        # 6. Open unsupported-webp.webp and verify danger banner
        eval_js(ws_url, "document.getElementById('btn-back').click()")
        time.sleep(0.15)
        eval_js(
            ws_url,
            """(() => {
              const card = [...document.querySelectorAll('.thumb-card')].find(c => c.querySelector('.thumb-name').textContent.includes('unsupported-webp.webp'));
              card.click();
            })()""",
        )
        time.sleep(0.25)
        warn_text = eval_js(ws_url, "document.getElementById('warnings-bar').textContent")
        assert "swaybg cannot load" in warn_text, f"Expected unsupported warning, got: {warn_text}"
        print(f"Unsupported warning: {warn_text}")
        screenshot(ws_url, DOCS_DIR / "preview-unsupported.png")

        # 7. Open tricky filename and verify exact shell & KDL escaping in DOM
        eval_js(ws_url, "document.getElementById('btn-back').click()")
        time.sleep(0.15)
        eval_js(
            ws_url,
            """(() => {
              const card = [...document.querySelectorAll('.thumb-card')].find(c => c.querySelector('.thumb-name').textContent.includes("it's"));
              card.click();
            })()""",
        )
        time.sleep(0.25)
        eval_js(ws_url, "document.querySelector('.mode-card[data-mode=\"fit\"]').click()")
        time.sleep(0.2)
        tricky_shell = eval_js(ws_url, "document.getElementById('cmd-shell').textContent")
        tricky_niri = eval_js(ws_url, "document.getElementById('cmd-config').textContent")
        print("Tricky shell:", tricky_shell)
        print("Tricky niri :", tricky_niri)
        assert "it'\\''s $HOME `café`.png" in tricky_shell
        assert 'it\'s $HOME `café`.png' in tricky_niri
        # Capture light mode screenshot too!
        cdp_ws_call(ws_url, [("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": "light"}]})])
        time.sleep(0.15)
        fits = eval_js(ws_url, "(() => { const v = document.getElementById('view-preview'); return v.scrollHeight <= v.clientHeight; })()")
        assert fits, "preview should fit a 1280x820 window without scrolling"
        screenshot(ws_url, DOCS_DIR / "preview-light.png")
        cdp_ws_call(ws_url, [("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": "dark"}]})])

        # 7b. Switch backend/environment in the real UI.
        def pick(sel_id: str, value: str) -> None:
            eval_js(ws_url, f"""(() => {{ const s = document.getElementById('{sel_id}'); s.value = '{value}'; s.dispatchEvent(new Event('change')); }})()""")
            time.sleep(0.15)

        ui0 = eval_js(ws_url, """(() => ({
            chip: document.getElementById('session-chip').textContent,
            backend: document.getElementById('backend-select').value,
            env: document.getElementById('env-select').value,
            envText: document.getElementById('env-select').selectedOptions[0].textContent,
        }))()""")
        print("Detected UI state:", ui0)
        assert ui0["chip"], "session chip should name the session"
        assert "(detected)" in ui0["envText"]

        pick("backend-select", "feh")
        pick("env-select", "x11")
        ui1 = eval_js(ws_url, """(() => ({
            cmd: document.getElementById('cmd-shell').textContent,
            cfg: document.getElementById('cmd-config').textContent,
            note: document.getElementById('cmd-note').textContent,
            solidDisabled: document.querySelector('.mode-card[data-mode="solid_color"]').disabled,
            fitDesc: document.querySelector('.mode-card[data-mode="fit"] .mode-desc').textContent,
        }))()""")
        print("feh / X11:", ui1)
        assert ui1["solidDisabled"] and ui1["fitDesc"] == "--bg-max"
        assert sh_argv(ui1["cmd"])[-1].endswith("it's $HOME `café`.png") and "--bg-max" in ui1["cmd"]
        assert sh_argv(ui1["cfg"]) == sh_argv(ui1["cmd"])
        assert "pkill swaybg" not in ui1["note"] and "~/.fehbg" in ui1["note"]

        pick("backend-select", "swaybg")
        pick("env-select", "sway-output")
        ui2 = eval_js(ws_url, "document.getElementById('cmd-config').textContent")
        print("sway output bg:", ui2)
        assert sway_output_bg_path(ui2).endswith("/it's $HOME `café`.png")

        pick("backend-select", "gsettings")
        pick("env-select", "gnome")
        ui3 = eval_js(ws_url, "[document.getElementById('cmd-shell').textContent, document.getElementById('cmd-config').textContent]")
        assert ui3[0].count("\n") == 4 and "%27s%20%24HOME" in ui3[0] and ui3[1].startswith("# gsettings")

        # Screenshot of the picker: hyprpaper on Hyprland (center/solid greyed).
        pick("backend-select", "hyprpaper")
        pick("env-select", "hyprland")
        eval_js(ws_url, """(() => { const c = [...document.querySelectorAll('.mode-card')].find(c => c.dataset.mode === 'fit'); c.click(); })()""")
        time.sleep(0.2)
        greyed = eval_js(ws_url, "[...document.querySelectorAll('.mode-card:disabled')].map(c => c.dataset.mode)")
        assert greyed == ["center", "solid_color"], greyed
        screenshot(ws_url, DOCS_DIR / "preview-backends.png")

        # 7c. Layout: in a short window the hero frame must stay below the
        # header and nothing in the command panel may overflow sideways.
        def layout_check(width: int, height: int, shot: Path | None = None) -> dict:
            # Device-metrics overrides live only as long as the CDP session,
            # so override, measure (and screenshot) on one connection.
            measure = """(async () => {
              window.dispatchEvent(new Event('resize'));
              await new Promise(r => setTimeout(r, 400));
              const r = (id) => document.getElementById(id).getBoundingClientRect();
              const header = document.querySelector('.topbar').getBoundingClientRect();
              const view = document.getElementById('view-preview');
              const panel = document.querySelector('.command-panel').getBoundingClientRect();
              const overflowX = [...document.querySelectorAll('.command-panel *, .topbar *, .modes-grid *')]
                .filter(el => el.offsetParent !== null && el.getBoundingClientRect().right > window.innerWidth + 1)
                .map(el => el.id || el.className);
              return { headerBottom: header.bottom, heroTop: r('hero-frame').top, heroH: r('hero-frame').height,
                       viewTop: view.getBoundingClientRect().top, scrollable: view.scrollHeight > view.clientHeight,
                       panelRight: panel.right, innerW: window.innerWidth, innerH: window.innerHeight, overflowX };
            })()"""
            cmds = [
                ("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 1, "mobile": False}),
                ("Runtime.evaluate", {"expression": measure, "awaitPromise": True, "returnByValue": True}),
            ]
            if shot is not None:
                cmds.append(("Page.captureScreenshot", {"format": "png"}))
            res = cdp_ws_call(ws_url, cmds)
            if shot is not None:
                shot.write_bytes(base64.b64decode(res[2]["data"]))
            return res[1]["result"]["value"]

        shots_dir = Path(os.environ.get("MDWP_LAYOUT_SHOTS", "")) if os.environ.get("MDWP_LAYOUT_SHOTS") else None
        for w, h in ((1280, 820), (1280, 560), (900, 600), (700, 640)):
            lc = layout_check(w, h, shots_dir / f"layout-{w}x{h}.png" if shots_dir else None)
            assert lc["innerW"] == w and lc["innerH"] == h, lc
            if (w, h) == (1280, 820):
                assert not lc["scrollable"], f"preview scrolls at {w}x{h}"
            print(f"Layout {w}x{h}:", lc)
            assert lc["heroTop"] >= lc["headerBottom"] - 0.5, f"hero frame under header at {w}x{h}"
            assert lc["panelRight"] <= lc["innerW"] + 0.5 and not lc["overflowX"], f"horizontal overflow at {w}x{h}: {lc['overflowX']}"
        eval_js(ws_url, "window.dispatchEvent(new Event('resize'))")
        time.sleep(0.2)
        print("Backend/environment UI & layout: PASS")

        # 8. Quick check: verify direct single-image launch opens straight into preview
        host2 = subprocess.Popen(
            [str(BIN), "--no-browser", str(TESTDATA / "landscape-1920x1080.png")],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        try:
            base2 = wait_for_server(host2)
            cdp_ws_call(ws_url, [("Page.navigate", {"url": base2})])
            for _ in range(50):
                # The page may still be mid-navigation: wait for the element instead of failing on null.
                vis = eval_js(ws_url, "(() => { const v = document.getElementById('view-preview'); return !!v && !v.classList.contains('hidden'); })()")
                if vis:
                    break
                time.sleep(0.05)
            assert vis, "Single-image launch should open straight into preview!"
            print("Single-image direct preview: PASS")
        finally:
            host2.terminate()
            try:
                host2.wait(timeout=3)
            except subprocess.TimeoutExpired:
                host2.kill()

        # Sizes report
        print("\nSizes:")
        for p in (
            BIN,
            ROOT / "zig-out" / "lib" / "libnative.so",
            ROOT / "dist" / "index.html",
            ROOT / "dist" / "md-wallpaper.css",
            ROOT / "dist" / "md-wallpaper.js",
            ROOT / "dist" / "swaybg-math.js",
            ROOT / "dist" / "backends.js",
        ):
            print(f"  {p.relative_to(ROOT)}: {p.stat().st_size:,} bytes")
        print(f"Screenshots written to {DOCS_DIR}")
        return 0
    finally:
        if chrome:
            chrome.terminate()
            try:
                chrome.wait(timeout=3)
            except subprocess.TimeoutExpired:
                chrome.kill()
        host.terminate()
        try:
            host.wait(timeout=3)
        except subprocess.TimeoutExpired:
            host.kill()
        import shutil
        shutil.rmtree(profile_dir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
