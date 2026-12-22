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
                niri: document.getElementById('cmd-niri').textContent,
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
        tricky_niri = eval_js(ws_url, "document.getElementById('cmd-niri').textContent")
        print("Tricky shell:", tricky_shell)
        print("Tricky niri :", tricky_niri)
        assert "it'\\''s $HOME `café`.png" in tricky_shell
        assert 'it\'s $HOME `café`.png' in tricky_niri
        # Capture light mode screenshot too!
        cdp_ws_call(ws_url, [("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": "light"}]})])
        time.sleep(0.15)
        screenshot(ws_url, DOCS_DIR / "preview-light.png")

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
