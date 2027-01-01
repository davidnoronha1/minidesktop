#!/usr/bin/env python3
"""Drives md-launch end to end through an aerogel daemon and headless Chromium, which
the shared test harness sets up away from the desktop. Usage: e2e.py [md-launch binary].
MD_LAUNCH_SHOTS=DIR saves screenshots.
"""

import base64
import json
import http.server
import threading
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT.parent / "tests"))
from headless_daemon import Page, check, env, run, tmp, wait_until  # noqa: E402

BIN = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "zig-out/bin/md-launch").resolve()
SHOTS = os.environ.get("MD_LAUNCH_SHOTS")
STARTED = tmp / "started"  # What the stand-in programs were run with, a line each.
ROW_TEXT = "e => { const c = e.cloneNode(true); c.querySelectorAll('[data-kind-badge]').forEach(n => n.remove()); return c.textContent; }"
SELECTED = f"(() => {{ const e = document.querySelector('[role=option][aria-selected=true]'); return e ? ({ROW_TEXT})(e) : ''; }})()"
TITLES = f"[...document.querySelectorAll('[role=option]')].map({ROW_TEXT})"
BADGES = "[...document.querySelectorAll('[role=option] [data-kind-badge]')].map(e => e.textContent)"
HEADERS = "[...document.querySelectorAll('[role=presentation][data-mode]')].map(e => e.dataset.mode)"


def write_pdf(path, pages):
    """A PDF of blank portrait pages, taller than the preview."""
    kids = " ".join(f"{n + 3} 0 R" for n in range(pages))
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", f"<< /Type /Pages /Kids [{kids}] /Count {pages} >>"]
    objects += ["<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 900] >>"] * pages
    data, offsets = b"%PDF-1.7\n", []
    for number, body in enumerate(objects, 1):
        offsets.append(len(data))
        data += f"{number} 0 obj\n{body}\nendobj\n".encode()
    xref = len(data)
    data += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    data += b"".join(f"{offset:010d} 00000 n \n".encode() for offset in offsets)
    data += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    path.write_bytes(data)


def set_up_programs():
    programs = tmp / "bin"
    programs.mkdir()
    # Never invoke a real provider when a test pauses on the AI fallback.
    config = Path(env["HOME"]) / ".config/md-chat"
    config.mkdir(parents=True)
    env.pop("NVIDIA_API_KEY", None)
    for name in ("xdg-open", "fake-editor", "foot", "dbus-send"):
        (programs / name).write_text(f'#!/bin/sh\necho "{name} $*" >> {STARTED}\n')
        (programs / name).chmod(0o755)
    image = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGP4DwABAQEAsTj2FAAAAABJRU5ErkJggg==")
    (tmp / "clip.png").write_bytes(image)
    clip_file = Path(env["HOME"]) / "note.txt"
    clip_file.write_text("hello from file preview")
    clip_uri = clip_file.as_uri()
    clip_path_img = Path(env["HOME"]) / "pic.png"
    clip_path_img.write_bytes(image)
    clip_pdf = Path(env["HOME"]) / "pages.pdf"
    write_pdf(clip_pdf, 40)
    (programs / "cliphist").write_text(f"""#!/bin/sh
case "$1:$2" in
    list:) printf '6\\t{clip_path_img}\\n5\\t{clip_uri}\\n4\\tfirst line…\\n3\\t[[ binary data 67 B png 1x1 ]]\\n2\\t{clip_pdf}\\n' ;;
    decode:6) printf '{clip_path_img}' ;;
    decode:5) printf '{clip_uri}\\r\\n' ;;
    decode:4) printf 'first line\\nsecond line' ;;
    decode:2) printf '{clip_pdf}' ;;
    decode:3) cat '{tmp / "clip.png"}' ;;
    *) exit 1 ;;
esac
""")
    (programs / "xdg-settings").write_text(f"#!/bin/sh\ncat '{tmp / 'default-browser'}'\n")
    (tmp / "default-browser").write_text("chromium.desktop\n")
    (programs / "wl-copy").write_text(f"#!/bin/sh\necho \"$*\" > '{tmp / 'copied_args'}'\ncat > '{tmp / 'copied'}'\n")
    for name in ("cliphist", "wl-copy", "xdg-settings"):
        (programs / name).chmod(0o755)
    env["PATH"] = f"{programs}:{env['PATH']}"
    env["XDG_DATA_DIRS"] = str(tmp / "system")
    env.pop("TERMINAL", None)
    env.pop("NIRI_SOCKET", None)
    applications = tmp / "system/applications"
    applications.mkdir(parents=True)
    (tmp / "system/icons").mkdir()
    icon = tmp / "system/icons/editor.svg"
    icon.write_text('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><rect width="1" height="1" fill="orange"/></svg>')
    for name, exec_, extra in [("Editor", "fake-editor --new %F", f"Icon={icon}\nGenericName=Text Editor\nActions=scratch;\n"
                                "[Desktop Action scratch]\nName=Jot a note\nExec=fake-editor --scratch"),
                               ("Process Viewer", "fake-editor top", "Terminal=true"),
                               ("Broken", "no-such-program", ""),
                               ("Secret", "fake-editor", "NoDisplay=true")]:
        (applications / f"{name.split()[0].lower()}.desktop").write_text(
            f"[Desktop Entry]\nType=Application\nName={name}\nExec={exec_}\n{extra}\n")


def last_started():
    lines = STARTED.read_text().splitlines() if STARTED.exists() else []
    return lines[-1] if lines else None


class Launch(Page):
    def __init__(self, *args):
        STARTED.unlink(missing_ok=True)
        begun = time.time()
        self.proc = subprocess.Popen([BIN, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=tmp)
        self.attach("/md-launch")
        self.wait("document.querySelector('[role=option]')", "the applications")
        self.startup = time.time() - begun

    def type(self, text):
        self.js("document.querySelector('input').select()")
        self.cdp.call("Input.insertText", {"text": text})

    def expect(self, name, expression, value):
        try:
            wait_until(lambda: self.js(expression) == value, name, 5)
            check(name, True)
        except RuntimeError:
            check(name, False, f"expected {value!r}, got {self.js(expression)!r}")

    def shot(self, name):
        if SHOTS:
            Path(SHOTS).mkdir(parents=True, exist_ok=True)
            self.cdp.call("Emulation.setDeviceMetricsOverride", {"width": 640, "height": 440, "deviceScaleFactor": 1, "mobile": False})
            time.sleep(0.2)
            (Path(SHOTS) / f"{name}.png").write_bytes(base64.b64decode(self.cdp.call("Page.captureScreenshot", {"format": "png"})["data"]))

    def exits(self, name, started=None):
        try:
            code = self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            code = "still running"
        check(f"{name}: exits", code == 0, f"{code}: {self.proc.stderr.read().decode()[-600:]}")
        if started:
            try:
                wait_until(last_started, started, 5)
            except RuntimeError:
                pass
        check(f"{name}: started {started or 'nothing'}", last_started() == started, last_started())
        self.cdp.close()


def applications():
    p = Launch()
    print(f"      first start (starts Chromium): {p.startup * 1000:.0f} ms")
    p.expect("lists applications that aren't hidden", TITLES, ["Broken", "EditorText Editor", "Process Viewer"])
    p.expect("the box has the keyboard", "document.activeElement.tagName", "INPUT")
    p.type("edi")
    p.expect("finds by name", SELECTED, "EditorText Editor")
    p.wait("document.querySelector('[role=option] img')", "the icon")
    p.shot("apps")
    p.key("Enter", 13)
    p.exits("Enter", "fake-editor --new")
    usage = json.loads((tmp / "data/aerogel/md-launch/usage.json").read_text())
    check("counts the use", usage == {"editor.desktop": 1}, usage)

    p = Launch()
    p.type("jot")
    p.expect("finds an application's action", SELECTED, "Jot a noteEditor")
    p.expect("and marks it as one", f"({BADGES})[0]", "Action")
    p.shot("actions")
    p.key("Enter", 13)
    p.exits("an action", "fake-editor --scratch")
    (tmp / "data/aerogel/md-launch/usage.json").write_text(json.dumps(usage))

    p = Launch()
    p.expect("most used first", TITLES, ["EditorText Editor", "Broken", "Process Viewer"])
    p.key("ArrowDown", 40)
    p.key("ArrowDown", 40)
    p.expect("arrows move the selection", SELECTED, "Process Viewer")
    p.key("Enter", 13)
    p.exits("a terminal application", "foot -e fake-editor top")

    p = Launch()
    p.type("broken")
    p.key("Enter", 13)
    p.expect("says why an application didn't start", "document.body.textContent.includes('ProgramNotFound')", True)
    p.key("Escape", 27)
    p.exits("Escape")

    times = []
    for _ in range(5):
        p = Launch()
        times.append(p.startup * 1000)
        p.key("Escape", 27)
        p.proc.wait(timeout=10)
        p.cdp.close()
    print(f"      with a warm daemon, start to the list drawn: median {sorted(times)[2]:.0f} ms")


def answers():
    p = Launch()
    resources = "performance.getEntriesByType('resource')"
    size = p.js(f"{resources}.reduce((sum, r) => sum + r.decodedBodySize, 0)")
    print(f"      startup resources: {size:,} bytes")
    # Catch accidental inlining as well as preloading of the heavy optional modules.
    check("startup resources under 1 MB", 0 < size < 1_000_000, size)
    start = time.perf_counter()
    p.type("2+2")
    p.expect("math comes first", SELECTED, "42+2")
    p.expect("math row has Calc badge", f"{BADGES}[0]", "Calc")
    print(f"      first calculation: {(time.perf_counter() - start) * 1000:.0f} ms")
    p.shot("math")
    p.key("Enter", 13, modifiers=2)
    p.expect("Ctrl+Enter continues with the result", "document.querySelector('input').value", "4")
    p.type("=pi")
    p.expect("= asks only the calculator", TITLES, ["3.14159265359pi"])
    p.key("Enter", 13)
    p.exits("copying")


def searches():
    p = Launch()
    p.type("!g")
    p.expect("lists bangs", f"{TITLES}[0]", "Google!g")
    p.shot("bangs")
    p.key("ArrowDown", 40)
    p.key("Enter", 13)
    p.expect("choosing one fills it in", "document.querySelector('input').value", "!gh ")
    p.type("!gh zig")
    p.key("Enter", 13)
    p.exits("a known bang", "xdg-open https://github.com/search?q=zig")

    p = Launch()
    p.type("alien !imdb")
    p.key("Enter", 13)
    p.exits("another bang", "xdg-open https://search.brave.com/search?q=!imdb%20alien")

    p = Launch()
    p.type("nothing like that")
    p.expect("web search comes before the AI", f"({SELECTED}).includes('Brave Search')", True)
    p.key("Enter", 13)
    p.exits("a plain search", "xdg-open https://search.brave.com/search?q=nothing%20like%20that")

    for typed in ("@s 2+2", "! 2+2"):
        p = Launch()
        p.type(typed)
        p.key("Enter", 13)
        p.exits(f"{typed} searches the web, not the calculator", "xdg-open https://search.brave.com/search?q=2%2B2")


def file_search():
    home = Path(env["HOME"])
    names = "[...document.querySelectorAll('[role=option]')].map(e => e.textContent).filter(t => t.includes('zzq'))"
    deep = home / "a/b/c/d/e/f/g/h"
    deep.mkdir(parents=True)
    (deep / "zzq-deep.txt").write_text("x")
    p = Launch()
    p.type("@f zzq")
    p.expect("finds a file eight folders down", f"{names}.length", 1)
    times = []
    for query in ("@f zzq-", "@f zzq-d", "@f zzq-de", "@f zzq-dee", "@f zzq-deep"):
        p.type("@f")
        p.wait(f"{names}.length === 0", "an empty list")
        start = time.perf_counter()
        p.type(query)
        p.wait(f"{names}.length === 1", "the file")
        times.append((time.perf_counter() - start) * 1000)
    print(f"      file search, typing to the row drawn: median {sorted(times)[2]:.0f} ms")
    (home / "a/zzq-new.txt").write_text("x")
    p.type("@f zzq-n")
    p.expect("finds a file made since the last search", f"{names}.length === 1 && {names}[0].includes('zzq-new')", True)
    (home / "a/zzq-new.txt").unlink()
    p.type("@f zzq-ne")
    p.expect("and not once it is deleted", f"{names}.length", 0)
    (home / "a/zzq-my-report.pdf").write_text("x")
    p.type("zzq report")
    p.expect("plain words find files", f"{names}.some(t => t.includes('zzq-my-report'))", True)
    p.expect("with web search still offered", f"{TITLES}.some(t => t.includes('Brave Search'))", True)
    (home / "a/zzq-my-report.pdf").unlink()
    p.key("Escape", 27)
    p.exits("file search")

    (home / "a/zzq shown me.txt").write_text("x")
    p = Launch()
    p.type("@f zzq shown")
    p.expect("a file to show", f"{names}.length", 1)
    p.js("[...document.querySelectorAll('[role=option]')].find(e => e.textContent.includes('zzq shown')).dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))")
    p.exits("a right click shows it in the file manager", "dbus-send --session --print-reply --reply-timeout=3000 --dest=org.freedesktop.FileManager1 "
            f"/org/freedesktop/FileManager1 org.freedesktop.FileManager1.ShowItems array:string:file://{home.resolve()}/a/zzq%20shown%20me.txt string:")
    (home / "a/zzq shown me.txt").unlink()

    (home / "a/zzq-later.txt").write_text("x")
    with socket.socket(socket.AF_UNIX) as daemon:
        daemon.connect(str(tmp / "run/aerogel/daemon.sock"))
        daemon.sendall(json.dumps({"id": 1, "method": "files.search", "params": {
            "roots": [str(home)], "maxDepth": 10, "query": "zzq"}}).encode() + b"\n")
        found = json.loads(daemon.makefile().readline())["result"]["found"]
    check("the daemon answers file searches", sorted(Path(f["path"]).name for f in found) == ["zzq-deep.txt", "zzq-later.txt"], found)


def closing():
    p = Launch()
    second = subprocess.run([BIN], env=env, cwd=tmp, timeout=10)
    check("a second start exits", second.returncode == 0, second.returncode)
    p.exits("a second start closes the first")

    p = Launch()
    p.js("void setTimeout(() => window.dispatchEvent(new Event('blur')))")
    p.exits("losing the keyboard")

    p = Launch()
    p.proc.send_signal(signal.SIGTERM)
    p.exits("SIGTERM")


def inline_answer():
    p = Launch()
    # A config change after startup must be visible on first use.
    config = Path(env["HOME"]) / ".config/md-chat/provider.json"
    class Nim(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            assert self.headers["Authorization"] == "Bearer test"
            assert body["model"] == "lazy-test-model" and body["stream"]
            assert body["chat_template_kwargs"] == {"enable_thinking": False}
            assert body["messages"][-1] == {"role": "user", "content": "render this?"}
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for text in ("**Ready**", " and $x^2$"):
                frame = json.dumps({"choices": [{"delta": {"content": text}}]})
                self.wfile.write(f"data: {frame}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")

    server = http.server.HTTPServer(("127.0.0.1", 0), Nim)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    config.write_text(json.dumps({"api_key": "test", "model": "lazy-test-model",
                                  "endpoint": f"http://127.0.0.1:{server.server_port}/v1/chat/completions"}))
    p.type("@ai render this?")
    p.expect("provider loaded on first preview", "document.body.innerText.includes('lazy-test-model')", True)
    p.expect("rich AI answer", "document.querySelector('strong')?.textContent", "Ready")
    p.expect("math typesetting", "!!document.querySelector('.katex')", True)
    p.key("Escape", 27)
    p.exits("AI preview")
    server.shutdown()
    server.server_close()


def clipboard_history():
    p = Launch("@c")
    pane = "document.querySelector('[aria-label=\"Clipboard preview\"]')"
    file_pane = "document.querySelector('[aria-label=\"File preview\"]')"
    p.expect("CLI opens clipboard history", "document.querySelector('input').value", "@c")
    p.expect("plain image path previews as image via FilePreview", f"{file_pane}?.querySelector('img')?.naturalWidth", 1)
    p.shot("clipboard")
    p.key("ArrowDown", 40)
    p.expect("file URI previews via FilePreview", f"{file_pane}?.textContent?.includes('hello from file preview')", True)
    p.key("ArrowDown", 40)
    p.expect("previews full multiline clipboard text", f"{pane}?.querySelector('pre')?.textContent",
             "first line\nsecond line")
    p.key("ArrowDown", 40)
    p.expect("selection previews clipboard image", f"{pane}?.querySelector('img')?.naturalWidth", 1)
    p.type("@c note.txt")
    p.expect("filters clipboard file URI", f"{TITLES}[0]?.includes('note.txt')", True)
    p.key("Enter", 13)
    p.exits("copy file URI from clipboard history")
    check("preserves text/uri-list MIME on wl-copy", (tmp / "copied_args").read_text().strip() == "--type text/uri-list")

    p = Launch("@c")
    p.type("@c first")
    p.expect("filters clipboard history", TITLES, ["first line…"])
    p.key("Enter", 13)
    p.exits("copy from clipboard history")
    check("copies the original bytes", (tmp / "copied").read_bytes() == b"first line\nsecond line")


def pdf_preview():
    p = Launch("@c")
    p.type("@c pages.pdf")
    page = "document.querySelector('[aria-label=\"Page number\"]')?.value"
    pages = "[...document.querySelectorAll('[data-page]')]"
    stage = "document.querySelector('[data-page]').parentElement.parentElement"
    drawn = f"{pages}.filter(e => e.querySelector('canvas')).map(e => +e.dataset.page)"
    p.expect("a PDF previews its first page", page, "1")
    p.expect("the preview opens at the very top", f"{stage}.scrollTop", 0)
    p.expect("every page has its place in one column", f"{pages}.length", 40)
    p.expect("only pages near the view are drawn", f"{drawn}.includes(1) && {drawn}.length < 5", True)
    x, y = p.js(f"(() => {{ const r = {stage}.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; }})()")

    def wheel(delta):
        before = p.js(f"{stage}.scrollTop")
        p.cdp.call("Input.dispatchMouseEvent", {"type": "mouseWheel", "x": x, "y": y, "deltaX": 0, "deltaY": delta})
        time.sleep(0.4)
        return p.js(f"{stage}.scrollTop") - before

    p.js(f"{stage}.scrollTop = {pages}[1].offsetTop - {stage}.clientHeight; 1")
    time.sleep(0.2)
    moved = wheel(120)
    check("scrolling moves smoothly across a page boundary", abs(moved - 120) <= 1, moved)
    check("both pages show at the boundary", p.js(f"[1, 2].every(n => {drawn}.includes(n))"), p.js(drawn))
    wheel(300)
    p.expect("the page number follows scrolling", page, "2")
    p.js("document.querySelector('[aria-label=\"Next page\"]').click(); 1")
    p.expect("the next-page button scrolls to the next page", page, "3")
    p.js(f"{stage}.scrollTop = {pages}[29].offsetTop + 100; 1")
    p.expect("a far page is drawn once in view", f"{drawn}.includes(30)", True)
    p.expect("pages far from view give up their pictures", f"{drawn}.includes(1) || {drawn}.length > 5", False)
    p.js("document.querySelector('[aria-label=\"Zoom in\"]').click(); 1")
    time.sleep(0.4)
    p.expect("zooming keeps the page", page, "30")
    p.js(f"{stage}.scrollTop = {stage}.scrollHeight; 1")
    p.expect("the last page is reached at the end", page, "40")
    p.key("Escape", 27)
    p.exits("Escape from a PDF preview")


def windows_search():
    sock_path = tmp / "niri.sock"
    sock_path.unlink(missing_ok=True)
    actions = []
    stop = threading.Event()

    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(sock_path))
    server.listen(8)
    server.settimeout(0.2)

    ws_reply = json.dumps({"Ok": {"Workspaces": [
        {"id": 10, "idx": 1, "name": "code", "output": "eDP-1"},
        {"id": 20, "idx": 2, "name": None, "output": "eDP-1"},
    ]}}) + "\n"
    win_reply = json.dumps({"Ok": {"Windows": [
        {"id": 101, "title": "Docs - Chromium", "app_id": "chromium", "workspace_id": 10, "is_focused": True,
         "layout": {"pos_in_scrolling_layout": [1, 1]}, "focus_timestamp": {"secs": 200, "nanos": 0}},
        {"id": 102, "title": "Shell", "app_id": "foot", "workspace_id": 20, "is_focused": False,
         "layout": {"pos_in_scrolling_layout": [1, 1]}, "focus_timestamp": {"secs": 100, "nanos": 0}},
        {"id": 103, "title": "md-launch", "app_id": "md-launch", "workspace_id": 10, "is_focused": False,
         "layout": {"pos_in_scrolling_layout": [2, 1]}, "focus_timestamp": {"secs": 999, "nanos": 0}},
    ]}}) + "\n"

    def serve():
        while not stop.is_set():
            try:
                conn, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with conn:
                data = b""
                while b"\n" not in data:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                req = data.decode().strip()
                if req == '"Windows"':
                    conn.sendall(win_reply.encode())
                elif req == '"Workspaces"':
                    conn.sendall(ws_reply.encode())
                else:
                    actions.append(json.loads(req))
                    conn.sendall(b'{"Ok":"Handled"}\n')

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    env["NIRI_SOCKET"] = str(sock_path)
    try:
        p = Launch()
        p.expect("shows windows above apps by default", TITLES, [
            "Docs - Chromiumchromium · code",
            "Shellfoot · ws 2",
            "EditorText Editor",
            "Process Viewer",
            "Broken",
        ])
        p.expect("groups windows and apps with headers", HEADERS, ["windows", "apps"])
        p.expect("badges distinguish windows from apps", BADGES, ["Window", "Window", "App", "App", "App"])
        p.shot("windows_and_apps")
        p.type("@w")
        p.expect("@w shows only open windows", TITLES, [
            "Docs - Chromiumchromium · code",
            "Shellfoot · ws 2",
        ])
        p.expect("single-mode view omits group headers", HEADERS, [])
        p.type("@w shell")
        p.expect("@w filters windows", TITLES, ["Shellfoot · ws 2"])
        p.key("Enter", 13)
        p.exits("focus window")
        check("sent FocusWindow action", actions[-1] == {"Action": {"FocusWindow": {"id": 102}}}, actions)

        p = Launch("@w")
        p.expect("CLI opens @w directly", "document.querySelector('input').value", "@w")
        p.expect("CLI @w lists open windows", TITLES, [
            "Docs - Chromiumchromium · code",
            "Shellfoot · ws 2",
        ])
        p.key("Enter", 13, modifiers=2)
        p.exits("close window")
        check("sent CloseWindow action", actions[-1] == {"Action": {"CloseWindow": {"id": 101}}}, actions)

        p = Launch()
        p.type("nothing like that")
        p.key("Enter", 13)
        p.exits("a search with a browser open", "xdg-open https://search.brave.com/search?q=nothing%20like%20that")
        check("focused the open browser window", actions[-1] == {"Action": {"FocusWindow": {"id": 101}}}, actions)

        actions.clear()
        (tmp / "default-browser").write_text("firefox.desktop\n")
        p = Launch()
        p.type("nothing like that")
        p.key("Enter", 13)
        p.exits("a search with another default browser", "xdg-open https://search.brave.com/search?q=nothing%20like%20that")
        check("left the other browser's window alone", actions == [], actions)
    finally:
        env.pop("NIRI_SOCKET", None)
        stop.set()
        server.close()
        thread.join(timeout=2)
        sock_path.unlink(missing_ok=True)


def access_control():
    p = Launch()
    base = p.url.split("/md-launch")[0]
    for path, token in (("/_md/call/apps.list", None), ("/_md/call/apps.list", "0" * 32), ("/daemon.log", None)):
        request = urllib.request.Request(base + path, data=b"{}" if "call" in path else None, headers={"X-MD-Token": token} if token else {})
        try:
            code = urllib.request.urlopen(request, timeout=5).status
        except urllib.error.HTTPError as err:
            code = err.code
        check(f"refused: {path} with {'a wrong' if token else 'no'} token", code in (403, 404), code)
    p.key("Escape", 27)
    p.exits("Escape again")


set_up_programs()
run(applications, answers, searches, file_search, closing, inline_answer, clipboard_history, pdf_preview, windows_search, access_control)
