"""Shared test harness: a static server for web/ and headless Chromium driven over CDP.

Only the standard library is used. Chromium runs with its own profile in a
temporary directory, so no real browser profile or window is ever touched.
"""

import base64
import http.server
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WEB = ROOT / "web"
CHROMIUM = shutil.which("chromium") or "/usr/bin/chromium"


class Site:
    """Serves web/, `/_aerogel/file/<token>` for `tokens`, and `prefix -> dir` in `static`."""

    def __init__(self, tokens=None, static=None):
        self.tokens = dict(tokens or {})  # token -> absolute file path
        self.static = dict(static or {})  # URL prefix (ending in /) -> directory
        site = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *a, **kw):
                super().__init__(*a, directory=str(WEB), **kw)

            def log_message(self, *a):
                pass

            def do_GET(self):
                m = re.match(r"^/_aerogel/file/([0-9a-f]{32})$", self.path)
                if m and m.group(1) in site.tokens:
                    data = Path(site.tokens[m.group(1)]).read_bytes()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                for prefix, folder in site.static.items():
                    if self.path.startswith(prefix):
                        name = urllib.parse.unquote(self.path[len(prefix):].split("?")[0])
                        target = (Path(folder) / name).resolve()
                        if not str(target).startswith(str(Path(folder).resolve()) + os.sep) or not target.is_file():
                            self.send_error(404)
                            return
                        data = target.read_bytes()
                        self.send_response(200)
                        self.send_header("Content-Length", str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                return super().do_GET()

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}/"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()


def pick_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Chromium:
    def __init__(self, width=1920, height=1080, dpr=1):
        self.profile = tempfile.mkdtemp(prefix="mdw-chrome-")
        self.port = pick_port()
        self.proc = subprocess.Popen(
            [
                CHROMIUM,
                "--headless=new",
                "--no-sandbox",
                "--disable-gpu",
                "--no-first-run",
                "--no-default-browser-check",
                f"--user-data-dir={self.profile}",
                f"--remote-debugging-port={self.port}",
                f"--window-size={width},{height}",
                f"--force-device-scale-factor={dpr}",
                "about:blank",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.page_ws = None
        deadline = time.time() + 20
        while time.time() < deadline:
            try:
                pages = json.load(urllib.request.urlopen(f"http://127.0.0.1:{self.port}/json/list", timeout=2))
                pages = [p for p in pages if p.get("type") == "page"]
                if pages:
                    self.page_ws = pages[0]["webSocketDebuggerUrl"]
                    break
            except Exception:
                time.sleep(0.1)
        if not self.page_ws:
            self.close()
            raise RuntimeError("headless Chromium did not start")
        self.session = CdpSession(self.page_ws)

    def call(self, commands):
        return self.session.call(commands)

    def evaluate(self, expr):
        res = self.call([("Runtime.evaluate", {"expression": expr, "awaitPromise": True, "returnByValue": True})])[0]
        if "exceptionDetails" in res:
            raise RuntimeError(f"JS exception: {res['exceptionDetails']}")
        return res.get("result", {}).get("value")

    def add_init_script(self, source):
        self.call([("Page.enable", {}), ("Page.addScriptToEvaluateOnNewDocument", {"source": source})])

    def navigate(self, url):
        self.call([("Page.enable", {}), ("Page.navigate", {"url": url})])

    def wait_for(self, expr, timeout=20.0, what="condition"):
        deadline = time.time() + timeout
        last = None
        while time.time() < deadline:
            try:
                last = self.evaluate(expr)
                if last:
                    return last
            except Exception as err:  # page may still be loading
                last = err
            time.sleep(0.1)
        raise RuntimeError(f"timed out waiting for {what} (last: {last})")

    def screenshot(self, path: Path):
        res = self.call([("Page.captureScreenshot", {"format": "png"})])[0]
        path.write_bytes(base64.b64decode(res["data"]))

    def close(self):
        try:
            self.session.close()
        except Exception:
            pass
        try:
            self.proc.terminate()
            self.proc.wait(timeout=5)
        except Exception:
            self.proc.kill()
        shutil.rmtree(self.profile, ignore_errors=True)


class CdpSession:
    """One persistent DevTools WebSocket. Registered init scripts live as long as this session."""

    def __init__(self, ws_url: str):
        m = re.match(r"ws://([^:/]+):(\d+)(/.*)", ws_url)
        host, port, path = m.group(1), int(m.group(2)), m.group(3)
        self.sock = socket.create_connection((host, port), timeout=60)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(
            (
                f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\n"
                f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
            ).encode()
        )
        buf = b""
        while b"\r\n\r\n" not in buf:
            buf += self.sock.recv(4096)
        self.rest = buf.split(b"\r\n\r\n", 1)[1]
        self.next_id = 0

    def _recv_exact(self, n: int) -> bytes:
        while len(self.rest) < n:
            chunk = self.sock.recv(1 << 16)
            if not chunk:
                raise RuntimeError("WebSocket closed")
            self.rest += chunk
        out, self.rest = self.rest[:n], self.rest[n:]
        return out

    def _send(self, obj) -> None:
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
        self.sock.sendall(bytes(header) + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _recv(self):
        while True:
            b0, b1 = self._recv_exact(2)
            opcode, length = b0 & 0x0F, b1 & 0x7F
            if length == 126:
                length = struct.unpack("!H", self._recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack("!Q", self._recv_exact(8))[0]
            payload = self._recv_exact(length)
            if opcode == 0x8:
                raise RuntimeError("WebSocket close frame")
            if opcode == 0x1:
                return json.loads(payload.decode("utf-8"))

    def call(self, commands):
        results = []
        for method, params in commands:
            self.next_id += 1
            self._send({"id": self.next_id, "method": method, "params": params})
            while True:
                msg = self._recv()
                if msg.get("id") == self.next_id:
                    if "error" in msg:
                        raise RuntimeError(f"CDP error on {method}: {msg['error']}")
                    results.append(msg.get("result", {}))
                    break
        return results

    def close(self):
        self.sock.close()
