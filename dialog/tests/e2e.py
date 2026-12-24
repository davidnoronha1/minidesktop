#!/usr/bin/env python3
"""Drives every md-dialog mode end to end through an aerogel daemon and headless Chromium.

Nothing reaches the desktop: the daemon, its profile and its socket live in a temporary directory,
DISPLAY and WAYLAND_DISPLAY are unset and Chromium is headless. Usage: e2e.py [md-dialog binary].
MD_DIALOG_SHOTS=DIR saves a screenshot of each dialog.

Headless Chromium has no process singleton, so the daemon's `chromium --app=URL` call would not
reach the running browser. The daemon is given a stand-in browser that does that one hand-off.
"""

import base64
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT.parent / "pwa"))
from cdp import Cdp  # noqa: E402

BIN = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "zig-out/bin/md-dialog").resolve()
DAEMON = Path(os.environ.get("AEROGEL_DAEMON") or ROOT.parent / "aerogel/zig-out/bin/aerogel-prod").resolve()
CHROMIUM = shutil.which("chromium") or "/usr/bin/chromium"
SHOTS = os.environ.get("MD_DIALOG_SHOTS")

FAKE_BROWSER = f"""#!{sys.executable}
import os, sys, urllib.parse, urllib.request
profile = next(a.split("=", 1)[1] for a in sys.argv if a.startswith("--user-data-dir="))
url = next((a[len("--app="):] for a in sys.argv if a.startswith("--app=")), None)
if url and "--remote-debugging-pipe" not in sys.argv:
    port = open(os.path.join(profile, "DevToolsActivePort")).readline().strip()
    new = f"http://127.0.0.1:{{port}}/json/new?{{urllib.parse.quote(url, safe='')}}"
    urllib.request.urlopen(urllib.request.Request(new, method="PUT"), timeout=5)
else:
    os.execv({CHROMIUM!r}, [{CHROMIUM!r}, "--headless=new", "--remote-debugging-port=0",
                            "--window-size=800,600"] + sys.argv[1:])
"""

# A short path: the daemon's unix socket must fit in 108 bytes.
tmp = Path(tempfile.mkdtemp(prefix="mdd-", dir="/tmp"))
env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY", "AEROGEL_BROWSER_WRAPPER")}
for name, sub in [("HOME", "home"), ("XDG_RUNTIME_DIR", "run"), ("XDG_DATA_HOME", "data"),
                  ("XDG_CACHE_HOME", "cache"), ("XDG_CONFIG_HOME", "config")]:
    env[name] = str(tmp / sub)
    (tmp / sub).mkdir(mode=0o700)
env["AEROGEL_DAEMON"] = str(DAEMON)
PROFILE = tmp / "data/aerogel/daemon-browser"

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


def targets():
    port = (PROFILE / "DevToolsActivePort").read_text().split()[0]
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=2) as reply:
        return [t for t in json.load(reply) if t["type"] == "page" and "/md-dialog-" in t["url"]]


class Dialog:
    """One running md-dialog and, once `page()` has been called, its page."""

    seen = set()

    def __init__(self, *args, stdin=subprocess.DEVNULL, extra_env=None):
        self.started = time.time()
        self.proc = subprocess.Popen([BIN, *args], stdin=stdin, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, env={**env, **(extra_env or {})}, cwd=tmp)
        self.cdp = None

    def page(self, ready="document.querySelector('[data-testid=buttons]')"):
        target = wait_until(lambda: next((t for t in targets() if t["id"] not in Dialog.seen), None), "the window")
        Dialog.seen.add(target["id"])
        self.id, self.url = target["id"], target["url"]
        self.cdp = Cdp(target["webSocketDebuggerUrl"])
        self.wait(ready, "the dialog")
        self.startup = time.time() - self.started
        return self

    def js(self, expression):
        return self.cdp.evaluate(expression)

    def wait(self, expression, what="condition"):
        return wait_until(lambda: self.js(f"Boolean({expression})"), what)

    def click(self, label):
        self.wait(f"[...document.querySelectorAll('button')].some(b => b.textContent.trim() === {label!r})", label)
        self.js(f"void setTimeout(() => [...document.querySelectorAll('button')]"
                f".find(b => b.textContent.trim() === {label!r}).click())")

    def type(self, selector, text):
        self.js(f"(() => {{ const el = document.querySelector({selector!r}); el.focus(); el.value = ''; }})()")
        self.cdp.call("Input.insertText", {"text": text})

    def key(self, key, code):
        for kind in ("keyDown", "keyUp"):
            try:
                self.cdp.call("Input.dispatchKeyEvent", {"type": kind, "key": key, "windowsVirtualKeyCode": code,
                                                         **({"text": "\r"} if key == "Enter" and kind == "keyDown" else {})})
            except RuntimeError:
                return  # the window is gone

    def shot(self, name):
        if SHOTS:
            Path(SHOTS).mkdir(parents=True, exist_ok=True)
            # The default window sizes, which md-dialog asks for with window.resizeTo().
            mode = self.js("document.querySelector('[data-testid=files]') ? 'file' : document.querySelector('[data-testid=form]') ? 'forms' : ''")
            width, height = {"file": (680, 520), "forms": (440, 320)}.get(mode, (400, 205))
            self.cdp.call("Emulation.setDeviceMetricsOverride",
                          {"width": width, "height": height, "deviceScaleFactor": 1, "mobile": False})
            for scheme in ("light", "dark"):
                self.cdp.call("Emulation.setEmulatedMedia",
                              {"features": [{"name": "prefers-color-scheme", "value": scheme}]})
                time.sleep(0.2)
                data = self.cdp.call("Page.captureScreenshot", {"format": "png"})["data"]
                (Path(SHOTS) / f"{name}-{scheme}.png").write_bytes(base64.b64decode(data))

    def result(self, name, code, out=""):
        try:
            stdout, stderr = self.proc.communicate(timeout=20)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            stdout, stderr = self.proc.communicate()
        self.stderr = stderr.decode()
        got = (self.proc.returncode, stdout.decode())
        check(name, got == (code, out), f"expected {(code, out)!r}, got {got!r}; stderr: {self.stderr[-600:]}")
        if self.cdp:
            self.cdp.close()
            try:
                wait_until(lambda: all(t["id"] != self.id for t in targets()), "the window to close", 5)
            except RuntimeError as err:
                check(f"{name}: window closed", False, err)


def message_dialogs():
    d = Dialog("--info", "--title", "Notice", "--text", "The archive was extracted.").page()
    print(f"      first dialog (starts Chromium): {d.startup * 1000:.0f} ms")
    d.shot("info")
    d.click("OK")
    d.result("info OK", 0)

    times = []
    for _ in range(5):
        d = Dialog("--info", "--text", "bench").page()
        times.append(d.startup * 1000)
        d.click("OK")
        d.result("info again", 0)
    print(f"      dialog with a warm daemon: median {sorted(times)[2]:.0f} ms")

    d = Dialog("--warning", "--text", "Disk is almost full.").page()
    d.shot("warning")
    d.key("Escape", 27)
    d.result("warning Escape", 1)

    d = Dialog("--error", "--text", "Could not open the file.").page()
    d.shot("error")
    d.key("Enter", 13)
    d.result("error Enter", 0)

    d = Dialog("--question", "--text", "Overwrite the file?", "--ok-label", "_Overwrite", "--cancel-label", "Keep").page()
    d.shot("question")
    d.click("Overwrite")
    d.result("question yes", 0)

    d = Dialog("--question", "--text", "Sure?").page()
    d.click("No")
    d.result("question no", 1)

    d = Dialog("--info", "--text", "x").page()
    d.js("void setTimeout(() => document.querySelector('[title=\"Close window\"]').click())")
    d.result("title bar close", 1)

    d = Dialog("--info", "--text", "x", "--frontend", "gtk").page()
    d.cdp.send("Page.close")
    d.result("window closed by the window manager", 1)

    d = Dialog("--info", "--text", "x", "--timeout", "3").page()
    d.result("timeout", 5)
    check("timeout takes about 3 s", 2.9 < time.time() - d.started < 6, time.time() - d.started)

    d = Dialog("--info", "--text", "x").page()
    d.proc.send_signal(signal.SIGTERM)
    d.result("SIGTERM", 1)


def input_dialogs():
    d = Dialog("--entry", "--text", "Archive name", "--entry-text", "backup").page()
    d.shot("entry")
    d.key("Enter", 13)
    d.result("entry default value", 0, "backup\n")

    d = Dialog("--entry").page()
    d.type("input", 'naïve "quoted" \\ value')
    d.click("OK")
    d.result("entry typed value", 0, 'naïve "quoted" \\ value\n')

    d = Dialog("--entry", "--entry-text", "x").page()
    d.click("Cancel")
    d.result("entry cancel", 1)

    d = Dialog("--password", "--title", "Archive password").page()
    check("password field is masked", d.js("document.querySelector('input').type") == "password")
    d.type("input", "hunter2")
    d.shot("password")
    d.key("Enter", 13)
    d.result("password", 0, "hunter2\n")
    check("password is not logged", "hunter2" not in d.stderr + (tmp / "daemon.log").read_text())

    d = Dialog("--forms", "--text", "Create archive", "--add-entry", "Name", "--add-password", "Passphrase",
               "--add-combo", "Format", "--combo-values", "zip|7z|tar.gz", "--separator", "::").page()
    d.type("#f_0", "photos")
    d.type("#f_1", "s3cret")
    d.js("document.querySelector('#f_2').focus()")
    d.key("Enter", 13)
    d.wait("document.querySelector('[role=option]')", "the list of formats")
    d.key("Escape", 27)
    d.wait("!document.querySelector('[role=option]') && document.activeElement.id === 'f_2'", "Escape to close only the list")
    d.key("Enter", 13)
    d.wait("document.activeElement.role === 'option'", "the list again")
    d.key("ArrowDown", 40)
    d.wait("document.activeElement.textContent === '7z'", "7z")
    d.key("Enter", 13)
    d.wait("document.querySelector('#f_2').textContent === '7z'", "the chosen format")
    d.shot("forms")
    d.click("OK")
    d.result("forms", 0, "photos::s3cret::7z\n")


def progress_dialogs():
    def feed(d, text):
        d.proc.stdin.write(text.encode())
        d.proc.stdin.flush()

    percent = "document.querySelector('[role=progressbar]').getAttribute('aria-valuenow')"
    label = "document.querySelector('[data-testid=progress-text]').textContent"

    def ok_disabled(d):
        return d.js("[...document.querySelectorAll('button')].find(b => b.textContent === 'OK').disabled")

    d = Dialog("--progress", "--title", "Extracting", "--text", "Starting...", "--auto-close", stdin=subprocess.PIPE).page()
    check("progress initial text", d.js(label) == "Starting...", d.js(label))
    feed(d, "# Extracting photos.zip\r\n42\n")
    d.wait(f"{percent} === '42'", "42%")
    check("progress text update", d.js(label) == "Extracting photos.zip", d.js(label))
    d.shot("progress")
    feed(d, "100\n")
    d.result("progress --auto-close at 100", 0)

    d = Dialog("--progress", "--percentage", "10", stdin=subprocess.PIPE).page()
    check("progress --percentage", d.js(percent) == "10", d.js(percent))
    check("OK disabled while running", ok_disabled(d))
    d.proc.stdin.close()
    d.proc.stdin = None
    d.wait(f"{percent} === '100'", "the end of input")
    check("OK enabled at end of input", not ok_disabled(d))
    d.click("OK")
    d.result("progress then OK", 0)

    d = Dialog("--progress", "--pulsate", "--text", "Working", stdin=subprocess.PIPE).page()
    check("progress --pulsate", d.js("!document.querySelector('[role=progressbar]').hasAttribute('aria-valuenow')"))
    d.click("Cancel")
    d.result("progress cancel", 1)

    d = Dialog("--progress", "--no-cancel", "--auto-close", stdin=subprocess.PIPE).page()
    check("--no-cancel hides Cancel", not d.js("[...document.querySelectorAll('button')].some(b => b.textContent === 'Cancel')"))
    d.proc.stdin.close()
    d.proc.stdin = None
    d.result("progress --auto-close at end of input", 0)

    Dialog("--progress", "--auto-close").result("progress from /dev/null", 0)


def file_dialogs():
    files = tmp / "files"
    (files / "sub").mkdir(parents=True)
    for name in ("a.txt", "b.txt", ".hidden"):
        (files / name).write_text(name)
    row = "[...document.querySelectorAll('[data-testid=file]')].find(r => r.querySelector('[data-testid=file-name]').textContent === '{}')"
    ready = "document.querySelector('[data-testid=file]')"

    def choose(d, name, event="click", extra=""):
        d.wait(row.format(name), name)
        d.js(f"void {row.format(name)}.dispatchEvent(new MouseEvent('{event}', {{bubbles: true{extra}}}))")

    # A relative --filename, resolved against the working directory.
    d = Dialog("--file-selection", "--filename", "files").page(ready)
    names = d.js("[...document.querySelectorAll('[data-testid=file-name]')].map(e => e.textContent)")
    check("file list: folders first, hidden left out", names == ["sub", "a.txt", "b.txt"], names)
    choose(d, "a.txt")
    d.shot("file-selection")
    d.click("Open")
    d.result("file-selection", 0, f"{files}/a.txt\n")

    d = Dialog("--file-selection", "--multiple", "--separator", ";", "--filename", f"{files}/").page(ready)
    choose(d, "a.txt")
    choose(d, "b.txt", extra=", ctrlKey: true")
    d.click("Open")
    d.result("file-selection --multiple", 0, f"{files}/a.txt;{files}/b.txt\n")

    d = Dialog("--file-selection", "--directory", "--filename", str(files)).page(ready)
    choose(d, "sub")
    d.click("Open")
    d.result("file-selection --directory", 0, f"{files}/sub\n")

    d = Dialog("--file-selection", "--save", "--confirm-overwrite", "--filename", f"{files}/a.txt").page(ready)
    d.click("Save")
    d.wait("document.querySelector('[data-testid=confirm]')", "the overwrite question")
    d.shot("file-save-overwrite")
    d.click("Overwrite")
    d.result("file-selection --save over a file", 0, f"{files}/a.txt\n")

    d = Dialog("--file-selection", "--save", "--filename", f"{files}/new.zip").page(ready)
    d.click("New folder")
    d.wait("document.querySelector('[placeholder=\"New folder name\"]')")
    d.type('[placeholder="New folder name"]', "made")
    d.click("Create")
    d.wait(row.format("made"), "the new folder")
    check("New folder", (files / "made").is_dir())
    d.click("Save")
    d.result("file-selection --save new name", 0, f"{files}/new.zip\n")


def access_control():
    d = Dialog("--password").page()
    base = d.url.split("?")[0].rsplit("/", 1)[0]
    page = d.url.split("?")[0].rsplit("/", 1)[1]
    for path in (f"/{page}", f"/{page}?k=" + "0" * 32, "/_md/spec", "/index.html", "/daemon.log"):
        try:
            code = urllib.request.urlopen(base + path, timeout=5).status
        except urllib.error.HTTPError as err:
            code = err.code
        check(f"refused without the token: {path.split('?')[0]}", code in (403, 404), code)
    d.click("Cancel")
    d.result("password cancel", 1)


def no_daemon():
    d = Dialog("--info", "--text", "x", extra_env={"AEROGEL_DAEMON": "no-such-aerogel",
                                                   "XDG_RUNTIME_DIR": str(tmp / "cache")})
    d.result("no daemon binary exits 255", 255)
    check("and says why", "aerogel daemon binary not found" in d.stderr, d.stderr[-300:])


def main():
    browser = tmp / "browser"
    browser.write_text(FAKE_BROWSER)
    browser.chmod(0o755)
    log = (tmp / "daemon.log").open("w")
    daemon = subprocess.Popen([DAEMON, "daemon", "--browser", str(browser)], env=env, stdout=log, stderr=log, cwd=tmp)
    try:
        wait_until(lambda: (tmp / "run/aerogel/daemon.sock").exists(), "the daemon")
        for group in (message_dialogs, input_dialogs, progress_dialogs, file_dialogs, access_control, no_daemon):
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


main()
