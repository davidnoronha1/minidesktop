"""Runs a tool's windows in an isolated Aerogel daemon and headless Chromium for browser tests.

Nothing reaches the desktop: the daemon, its profile and its socket live in a temporary directory,
and DISPLAY and WAYLAND_DISPLAY are unset. Start the tool with `env`, then call `run`.

Headless Chromium ignores a request to open an `--app=URL` window. The daemon is given a stand-in
browser that opens those as tabs, and that keeps its profile elsewhere so that the daemon doesn't
find Chromium's own socket there and uses the stand-in.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

from cdp import Cdp

DAEMON = Path(os.environ.get("AEROGEL_DAEMON") or Path(__file__).resolve().parent.parent / "aerogel/zig-out/bin/aerogel-prod").resolve()
CHROMIUM = shutil.which("chromium") or "/usr/bin/chromium"

# A short path: the daemon's unix socket must fit in 108 bytes.
tmp = Path(tempfile.mkdtemp(prefix="mdh-", dir="/tmp"))
env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY", "AEROGEL_BROWSER_WRAPPER")}
for name, sub in [("HOME", "home"), ("XDG_RUNTIME_DIR", "run"), ("XDG_DATA_HOME", "data"),
                  ("XDG_CACHE_HOME", "cache"), ("XDG_CONFIG_HOME", "config")]:
    env[name] = str(tmp / sub)
    (tmp / sub).mkdir(mode=0o700)
env["AEROGEL_DAEMON"] = str(DAEMON)
PROFILE = tmp / "data/headless"

FAKE_BROWSER = f"""#!{sys.executable}
import os, sys, urllib.parse, urllib.request
profile = {str(PROFILE)!r}
url = next((a[len("--app="):] for a in sys.argv if a.startswith("--app=")), None)
if url and "--remote-debugging-pipe" not in sys.argv:
    port = open(os.path.join(profile, "DevToolsActivePort")).readline().strip()
    new = f"http://127.0.0.1:{{port}}/json/new?{{urllib.parse.quote(url, safe='')}}"
    urllib.request.urlopen(urllib.request.Request(new, method="PUT"), timeout=5)
else:
    os.execv({CHROMIUM!r}, [{CHROMIUM!r}, "--headless=new", "--remote-debugging-port=0",
                            "--window-size=800,600"] + sys.argv[1:] + ["--user-data-dir=" + profile])
"""

passed, failed = 0, 0


def check(name, ok, detail=""):
    global passed, failed
    passed, failed = passed + bool(ok), failed + (not ok)
    print(f"{'PASS' if ok else 'FAIL'}: {name}" + ("" if ok else f" ({detail})"))


def wait_until(condition, what, timeout=20.0):
    deadline = time.time() + timeout
    while True:
        try:
            value = condition()
            if value:
                return value
        except Exception as err:  # the page may still be loading
            value = err
        if time.time() > deadline:
            raise RuntimeError(f"timed out waiting for {what} (last: {value})")
        time.sleep(0.01)


def targets(marker):
    """The open pages whose address contains `marker`."""
    port = (PROFILE / "DevToolsActivePort").read_text().split()[0]
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=2) as reply:
        return [t for t in json.load(reply) if t["type"] == "page" and marker in t["url"]]


class Page:
    """A tool's page, over DevTools."""

    seen = set()

    def attach(self, marker):
        """Waits for a window that no Page has had yet."""
        target = wait_until(lambda: next((t for t in targets(marker) if t["id"] not in Page.seen), None), "the window")
        Page.seen.add(target["id"])
        self.id, self.url = target["id"], target["url"]
        self.cdp = Cdp(target["webSocketDebuggerUrl"])

    def js(self, expression):
        return self.cdp.evaluate(expression)

    def wait(self, expression, what="condition"):
        return wait_until(lambda: self.js(f"Boolean({expression})"), what)

    def key(self, key, code, modifiers=0):
        for kind in ("keyDown", "keyUp"):
            try:
                self.cdp.call("Input.dispatchKeyEvent", {"type": kind, "key": key, "windowsVirtualKeyCode": code, "modifiers": modifiers,
                                                         **({"text": "\r"} if key == "Enter" and kind == "keyDown" and not modifiers else {})})
            except RuntimeError:
                return  # the window is gone


def run(*groups):
    """Runs each group of tests, prints the summary and exits."""
    browser = tmp / "browser"
    browser.write_text(FAKE_BROWSER)
    browser.chmod(0o755)
    log = (tmp / "daemon.log").open("w")
    daemon = subprocess.Popen([DAEMON, "daemon", "--browser", str(browser)], env=env, stdout=log, stderr=log, cwd=tmp)
    try:
        wait_until(lambda: (tmp / "run/aerogel/daemon.sock").exists(), "the daemon")
        for group in groups:
            try:
                group()
            except Exception as err:
                check(group.__name__, False, repr(err))
    finally:
        daemon.terminate()
        try:
            daemon.wait(timeout=10)
        except subprocess.TimeoutExpired:
            daemon.kill()
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"---\nSummary: {passed} passed, {failed} failed")
    sys.exit(bool(failed))
