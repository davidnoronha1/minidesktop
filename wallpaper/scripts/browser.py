"""Shared test harness: a static server for dist/ and headless Chromium driven over CDP.

Only the standard library is used. Chromium runs with its own profile in a
temporary directory, so no real browser profile or window is ever touched.
"""

import base64
import http.server
import json
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT.parent / "ui" / "pwa"))
from cdp import Cdp, free_port  # noqa: E402

DIST = ROOT / "dist"  # the built app (make dist): the same files the installed app serves
CHROMIUM = shutil.which("chromium") or "/usr/bin/chromium"


class Site:
    """Serves dist/ and `prefix -> dir` in `static` (test images the page may read)."""

    def __init__(self, static=None):
        self.static = dict(static or {})  # URL prefix (ending in /) -> directory
        site = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def translate_path(self, path):
                self.directory = str(DIST)
                for prefix, folder in site.static.items():
                    if path.startswith(prefix):
                        self.directory, path = str(folder), path[len(prefix) - 1:]
                return super().translate_path(path)

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}/"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class Chromium:
    def __init__(self, width=1920, height=1080):
        self.profile = tempfile.mkdtemp(prefix="mdw-chrome-")
        self.port = free_port()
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
                "--force-device-scale-factor=1",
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
        self.session = Cdp(self.page_ws)

    def call(self, method, params=None):
        return self.session.call(method, params)

    def evaluate(self, expr):
        return self.session.evaluate(expr)

    def add_init_script(self, source):
        self.call("Page.enable")
        self.call("Page.addScriptToEvaluateOnNewDocument", {"source": source})

    def navigate(self, url):
        self.call("Page.enable")
        self.call("Page.navigate", {"url": url})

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
        res = self.call("Page.captureScreenshot", {"format": "png"})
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
