"""Shared nested-niri + Chromium CDP test harness (no --no-sandbox)."""

import fcntl
import http.server
import json
import os
import select
import shutil
import subprocess
import tempfile
import threading
import time

OUT_DIR = os.path.dirname(os.path.abspath(__file__))
HOST_WAYLAND_DEFAULT = os.environ.get("MD_HOST_WAYLAND", "/run/user/1000/wayland-1")


class TestHTTP:
    def __init__(self, html_bytes):
        manifest = json.dumps({
            "name": "LayerProbe",
            "id": "/",
            "start_url": "/",
            "display": "standalone",
            "icons": [{"src": "/i.svg", "sizes": "any", "type": "image/svg+xml"}],
        }).encode()
        icon = b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><rect width="9" height="9"/></svg>'

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if "manifest" in self.path:
                    ct, body = "application/manifest+json", manifest
                elif "svg" in self.path:
                    ct, body = "image/svg+xml", icon
                else:
                    ct, body = "text/html; charset=utf-8", html_bytes
                self.send_response(200)
                self.send_header("content-type", ct)
                self.send_header("content-length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.srv.server_port}/"
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def close(self):
        self.srv.shutdown()


class Session:
    def __init__(self, proxy, tag, widget_conf, html_bytes, host_wayland=None):
        self.proxy = proxy
        self.tag = tag
        self.tmp = tempfile.mkdtemp(prefix=f"mdlp-{tag}-")
        self.rt = os.path.join(self.tmp, "rt")
        os.mkdir(self.rt, 0o700)
        self.http = TestHTTP(html_bytes)
        self.url = self.http.url
        self.host_wayland = host_wayland or HOST_WAYLAND_DEFAULT
        self.niri = None
        self.proc = None
        self.wl = None
        self.niri_sock = None
        self.r4 = None
        self.w3 = None
        self.buf = b""
        self.seq = 0
        self.proxy_log_path = os.path.join(self.tmp, "proxy.log")
        self.widget_conf = widget_conf

        # If WAYLAND_DISPLAY is a relative name, resolve against current XDG_RUNTIME_DIR.
        if not self.host_wayland.startswith("/") and os.environ.get("XDG_RUNTIME_DIR"):
            self.host_wayland = os.path.join(os.environ["XDG_RUNTIME_DIR"], self.host_wayland)

        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": self.tmp,
            "XDG_RUNTIME_DIR": self.rt,
            "WAYLAND_DISPLAY": self.host_wayland,
            "RUST_LOG": "warn",
            "DBUS_SESSION_BUS_ADDRESS": "disabled:",
            # Any value stops the "Google API keys are missing" bar, which would shrink the page.
            "GOOGLE_API_KEY": "no",
            "GOOGLE_DEFAULT_CLIENT_ID": "no",
            "GOOGLE_DEFAULT_CLIENT_SECRET": "no",
        }

    def start(self, launch_wait=3.0):
        niri_cfg = os.path.join(self.tmp, "n.kdl")
        with open(niri_cfg, "w") as f:
            f.write('prefer-no-csd\nhotkey-overlay { skip-at-startup; }\nlayout { gaps 4; background-color "#204020"; }\n')
        self.niri = subprocess.Popen(
            ["niri", "-c", niri_cfg],
            env=self.env,
            stdout=subprocess.DEVNULL,
            stderr=open(os.path.join(self.tmp, "niri.log"), "wb"),
        )
        for _ in range(80):
            if self.niri.poll() is not None:
                raise RuntimeError("nested niri exited early")
            for e in os.listdir(self.rt):
                if e.startswith("wayland-") and not e.endswith(".lock"):
                    self.wl = e
                if e.startswith("niri.") and e.endswith(".sock"):
                    self.niri_sock = os.path.join(self.rt, e)
            if self.wl and self.niri_sock:
                break
            time.sleep(0.1)
        if not (self.wl and self.niri_sock):
            raise RuntimeError("nested niri sockets did not appear")

        conf_path = os.path.join(self.tmp, "w.conf")
        with open(conf_path, "w") as f:
            f.write(self.widget_conf)

        r3, w3 = os.pipe()
        r4, w4 = os.pipe()

        def preexec():
            a = fcntl.fcntl(r3, fcntl.F_DUPFD, 20)
            b = fcntl.fcntl(w4, fcntl.F_DUPFD, 20)
            os.dup2(a, 3)
            os.dup2(b, 4)
            os.close(a)
            os.close(b)
            os.set_inheritable(3, True)
            os.set_inheritable(4, True)

        self.proc = subprocess.Popen(
            [
                self.proxy,
                "--config", conf_path,
                "--log",
                "--",
                "chromium",
                f"--user-data-dir={self.tmp}/p",
                "--ozone-platform=wayland",
                "--no-first-run",
                "--no-default-browser-check",
                "--no-startup-window",
                "--remote-debugging-pipe",
            ],
            env=dict(self.env, WAYLAND_DISPLAY=self.wl),
            close_fds=False,
            preexec_fn=preexec,
            stdout=subprocess.DEVNULL,
            stderr=open(self.proxy_log_path, "wb"),
        )
        os.close(r3)
        os.close(w4)
        self.w3 = w3
        self.r4 = r4

        # An --app window, not an installed PWA: Chromium always draws its own frame on PWAs.
        # This second process hands the URL to the running browser and exits.
        self.call("Browser.getVersion")
        res = subprocess.run(
            ["chromium", f"--user-data-dir={self.tmp}/p", "--ozone-platform=wayland", f"--app={self.url}"],
            env=dict(self.env, WAYLAND_DISPLAY=self.wl),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
        )
        time.sleep(launch_wait)
        return res.returncode

    def call(self, method, sid=None, timeout=12.0, **params):
        self.seq += 1
        cid = self.seq
        msg = {"id": cid, "method": method, "params": params}
        if sid:
            msg["sessionId"] = sid
        os.write(self.w3, json.dumps(msg).encode() + b"\x00")
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            rem = max(0.05, min(0.5, deadline - time.monotonic()))
            if select.select([self.r4], [], [], rem)[0]:
                chunk = os.read(self.r4, 65536)
                if not chunk:
                    return {"_eof": True}
                self.buf += chunk
            while b"\x00" in self.buf:
                line, self.buf = self.buf.split(b"\x00", 1)
                if not line:
                    continue
                j = json.loads(line)
                if j.get("id") == cid:
                    return j.get("result", j.get("error"))
        return {"_timeout": True}

    def attach_widget(self):
        targets = self.call("Target.getTargets").get("targetInfos", [])
        pages = [t for t in targets if t["type"] == "page" and t["url"] == self.url]
        if not pages:
            raise RuntimeError(f"widget page not found among targets: {targets}")
        res = self.call("Target.attachToTarget", targetId=pages[0]["targetId"], flatten=True)
        return res["sessionId"]

    def eval_js(self, sid, expr):
        res = self.call("Runtime.evaluate", sid, expression=expr, returnByValue=True)
        return res.get("result", {}).get("value")

    def niri_msg(self, *args):
        return subprocess.run(
            ["niri", "msg", *args],
            env=dict(self.env, NIRI_SOCKET=self.niri_sock),
            capture_output=True,
            text=True,
            timeout=5,
        ).stdout

    def screenshot(self, filename):
        path = os.path.join(OUT_DIR, filename)
        self.niri_msg("action", "screenshot-screen", "--path", path, "--show-pointer", "false")
        return path

    def proxy_log_lines(self):
        try:
            with open(self.proxy_log_path, errors="replace") as f:
                return [l.rstrip("\n") for l in f if "md-layer-proxy:" in l]
        except OSError:
            return []

    def close_browser(self):
        self.call("Browser.close", timeout=5.0)
        rc = None
        try:
            rc = self.proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            try:
                rc = self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                rc = self.proc.wait()
        # Wait briefly for proxy socket cleanup.
        sock_path = os.path.join(self.rt, "wayland-md-0")
        for _ in range(30):
            if not os.path.exists(sock_path):
                break
            time.sleep(0.1)
        return rc, not os.path.exists(sock_path)

    def cleanup(self):
        if self.w3 is not None:
            try:
                os.close(self.w3)
            except OSError:
                pass
            self.w3 = None
        if self.r4 is not None:
            try:
                os.close(self.r4)
            except OSError:
                pass
            self.r4 = None
        if self.proc is not None and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        if self.niri is not None and self.niri.poll() is None:
            self.niri.terminate()
            try:
                self.niri.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.niri.kill()
                self.niri.wait()
        self.http.close()
        shutil.rmtree(self.tmp, ignore_errors=True)
