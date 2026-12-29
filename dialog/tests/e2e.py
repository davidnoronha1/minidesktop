#!/usr/bin/env python3
"""Drives every md-dialog mode end to end through an aerogel daemon and headless Chromium, which
the shared test harness sets up away from the desktop. Usage: e2e.py [md-dialog binary].
MD_DIALOG_SHOTS=DIR saves a screenshot of each dialog.
"""

import base64
import os
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT.parent / "tests"))
from headless_daemon import Page, check, env, run, targets, tmp, wait_until  # noqa: E402

BIN = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "zig-out/bin/md-dialog").resolve()
SHOTS = os.environ.get("MD_DIALOG_SHOTS")
MARKER = "/md-dialog-"


class Dialog(Page):
    """One running md-dialog and, once `page()` has been called, its page."""

    def __init__(self, *args, stdin=subprocess.DEVNULL, extra_env=None):
        self.started = time.time()
        self.proc = subprocess.Popen([BIN, *args], stdin=stdin, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, env={**env, **(extra_env or {})}, cwd=tmp)
        self.cdp = None

    def page(self, ready="document.querySelector('[data-testid=buttons]')"):
        self.attach(MARKER)
        self.wait(ready, "the dialog")
        self.startup = time.time() - self.started
        return self

    def click(self, label):
        self.wait(f"[...document.querySelectorAll('button')].some(b => b.textContent.trim() === {label!r})", label)
        self.js(f"void setTimeout(() => [...document.querySelectorAll('button')]"
                f".find(b => b.textContent.trim() === {label!r}).click())")

    def type(self, selector, text):
        self.js(f"(() => {{ const el = document.querySelector({selector!r}); el.focus(); el.value = ''; }})()")
        self.cdp.call("Input.insertText", {"text": text})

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
                wait_until(lambda: all(t["id"] != self.id for t in targets(MARKER)), "the window to close", 5)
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


def area_selection():
    picture = tmp / "screen.svg"
    picture.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="800" height="600"><rect width="800" height="600" fill="green"/></svg>')
    ready = "document.querySelector('img')?.naturalWidth === 800"
    d = Dialog("--area-selection", "--filename", picture.name).page(ready)
    size = d.js("innerWidth + 'x' + innerHeight")
    d.key("Enter", 13)
    d.result("area selection without a selection is the whole screen", 0, f"0,0 {size}\n")

    d = Dialog("--area-selection", "--filename", picture).page(ready)
    for kind, x, y in (("mousePressed", 300, 250), ("mouseMoved", 200, 150), ("mouseMoved", 100, 50), ("mouseReleased", 100, 50)):
        d.cdp.call("Input.dispatchMouseEvent", {"type": kind, "button": "left", "buttons": 1, "clickCount": 1, "x": x, "y": y})
    d.wait("[...document.querySelectorAll('button')].some((b) => b.textContent === 'Use this part')", "the selection")
    d.key("Enter", 13)
    d.result("area selection", 0, "100,50 200x200\n")

    d = Dialog("--area-selection", "--filename", picture).page(ready)
    d.key("Escape", 27)
    d.result("area selection Escape", 1)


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

    d = Dialog("--progress", stdin=subprocess.PIPE).page()
    feed(d, "# Half a ")
    time.sleep(0.2)
    feed(d, "line\n5")
    d.wait(f"{label} === 'Half a line'", "a line in two pieces")
    check("a number is not read before its line ends", d.js(percent) == "0", d.js(percent))
    feed(d, "5\n" + "x" * 10000 + "\n")
    d.wait(f"{percent} === '55'", "55%")
    feed(d, "60\n")
    d.wait(f"{percent} === '60'", "the line after one that is too long")
    d.click("Cancel")
    d.result("progress in pieces", 1)

    states = "[...document.querySelectorAll('[data-testid=step]')].map(s => s.dataset.state).join()"
    d = Dialog("--progress", "--text", "Installing", stdin=subprocess.PIPE).page()
    feed(d, '{"step":"a","label":"md-bar","state":"running","detail":"Compiling","seconds":4}\n{"step":"b","label":"md-pdf"}\n{"bad\n')
    d.wait(f"{states} === 'running,waiting'", "two steps")
    feed(d, '{"step":"a","label":"md-bar","state":"failed","log":"error: <b>no</b>"}\n50\n')
    d.wait(f"{states} === 'failed,waiting' && {percent} === '50'", "the step to change")
    check("a step's log is text", "error: <b>no</b>" in d.js("document.body.innerText"))
    d.click("Cancel")
    d.result("progress with steps", 1)

    shown = "document.querySelector('[data-testid=output]')?.innerText"
    d = Dialog("--progress", "--text", "Installing", stdin=subprocess.PIPE).page()
    check("no output toggle without output", "Show output" not in d.js("document.body.innerText"))
    feed(d, "| first <b>\n")
    d.wait("document.body.innerText.includes('Show output')", "the output toggle")
    check("output starts hidden", d.js(shown) is None, d.js(shown))
    d.click("Show output")
    d.wait(f"{shown}?.trim() === 'first <b>'", "the output")
    feed(d, "".join(f"| line {i}\n" for i in range(2000)))
    d.wait(f"{shown}.trim().split('\\n').length === 2001 && {shown}.trim().endsWith('line 1999')", "all of the output")
    check("output stays at its end", d.js("document.querySelector('[data-testid=output]').scrollTop") == 0)
    d.shot("output")
    d.click("Hide output")
    d.wait(f"{shown} === undefined", "the output to hide")
    d.click("Cancel")
    d.result("progress with output", 1)

    lines = tmp / "progress.txt"
    lines.write_text("# Reading\n" * 1000 + "30\n# Last line")
    with lines.open() as file:
        d = Dialog("--progress", stdin=file).page()
    d.wait(f"{percent} === '100'", "the end of the file")
    check("progress from a regular file", d.js(label) == "Last line", d.js(label))
    d.click("OK")
    d.result("progress from a regular file, then OK", 0)

    terminal, stdin = os.openpty()
    d = Dialog("--progress", stdin=stdin).page()
    os.write(terminal, b"# Typed\n45\n")
    d.wait(f"{percent} === '45' && {label} === 'Typed'", "input from a terminal")
    os.write(terminal, b"\x04")
    d.wait(f"{percent} === '100'", "Ctrl+D")
    d.click("OK")
    d.result("progress from a terminal", 0)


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


run(message_dialogs, input_dialogs, area_selection, progress_dialogs, file_dialogs, access_control, no_daemon)
