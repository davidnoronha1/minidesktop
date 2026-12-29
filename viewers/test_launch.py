#!/usr/bin/env python3
"""Exercise the real viewer launcher and file grants in an isolated Aerogel daemon."""

import base64
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "pdf/scripts")]
import headless_daemon as daemon
from md_pdf_e2e import add_ink, has_saved_ink, modal_title, press_ctrl_s, write_pdf


def stage(name):
    prefix = daemon.tmp / "install"
    launcher = prefix / "bin" / name
    # Use the real installer with the already-built test artifacts.
    subprocess.run(["make", "-C", ROOT / name[3:], "-o", "build", "-o", "aerogel-build",
                    "install", f"PREFIX={prefix}", f"DAEMON={daemon.DAEMON}"],
                   env=daemon.env, check=True, stdout=subprocess.DEVNULL)
    return launcher


def start(launcher, *files, check=True, extra_env=None):
    # These settings would request a different wrapper if the viewer tried to
    # configure the browser despite the running daemon.
    env = dict(daemon.env, WAYLAND_DISPLAY="unused", AEROGEL_LAYER_PROXY="/usr/bin/true")
    env.update(extra_env or {})
    return subprocess.run([launcher, *files], cwd=daemon.tmp, env=env, check=check,
                          capture_output=True, text=True, timeout=25)


def page(name):
    window = daemon.Page()
    window.attach(f"//{name}.localhost:")
    return window


def close(window):
    window.cdp.call("Target.closeTarget", {"targetId": window.id})
    window.cdp.close()


def pdf():
    launcher = stage("md-pdf")
    disabled = start(launcher, check=False, extra_env={"AEROGEL_NO_DAEMON": "1"})
    daemon.check("viewer configuration requires the daemon", disabled.returncode != 0 and
                 "DaemonDisabled" in disabled.stderr)
    missing = start(launcher, "missing.pdf", check=False)
    daemon.check("missing files fail before launching", missing.returncode != 0 and
                 "missing.pdf" in missing.stderr)
    start(launcher)
    start_page = page(launcher.name)
    start_page.wait("document.getElementById('mdpdf-choose-btn')", "PDF start screen")
    daemon.check("empty PDF window opens in the daemon", True)
    close(start_page)

    first = daemon.tmp / "first café's.pdf"
    second = daemon.tmp / "second.pdf"
    write_pdf(first)
    write_pdf(second)
    second.chmod(0o444)
    first.chmod(0o640)
    link = first.with_name("-linked.pdf")
    link.symlink_to(first)
    start(launcher, link.name, second.name)
    js = "window.aerogel.launchArgs.files[0]"
    first_page, second_page = page(launcher.name), page(launcher.name)
    if first_page.js(f"{js}.path") != str(first):
        first_page, second_page = second_page, first_page
    first_page.wait("document.querySelector('.page canvas')?.width > 0", "PDF renders through a launch grant")
    daemon.check("launcher opens one window per PDF and resolves symlinks",
                 first_page.js("document.title") == first.name and second_page.js(f"{js}.path") == str(second))
    daemon.check("access is scoped to each window and respects read-only files",
                 first_page.js(f"{js}.write") is True and second_page.js(f"{js}.write") is False and
                 first_page.js("window.aerogel.launchArgs.files.length") == 1)
    second_page.cdp.call("Target.closeTarget", {"targetId": second_page.id})

    first_page.cdp.call("Page.bringToFront")
    if add_ink(first_page.cdp, 150, 310):
        press_ctrl_s(first_page.cdp)
        daemon.wait_until(lambda: has_saved_ink(first), "saving to the granted PDF")
        daemon.check("Save writes annotations in place and preserves file mode",
                     first.stat().st_mode & 0o777 == 0o640)
        first_page.wait("document.querySelector('#mdpdf-toast')?.textContent.includes('Saved')", "save confirmation")
        inked_again = add_ink(first_page.cdp, 150, 340)
        daemon.check("the PDF remains editable after a save", inked_again)
        if inked_again:
            write_pdf(first, pages=3)
            press_ctrl_s(first_page.cdp)
            daemon.wait_until(lambda: modal_title(first_page.cdp) == "File changed on disk", "the save conflict warning")
            daemon.check("a changed file is protected from overwrite", not has_saved_ink(first))
    else:
        daemon.check("launched PDF accepts ink", False)


def check_app_window(window):
    daemon.check("viewer runs in an app window", window.js(
        "matchMedia('(display-mode: standalone), (display-mode: window-controls-overlay)').matches"))


def font():
    data = Path(daemon.env["XDG_DATA_HOME"])
    shortcut = data / "applications/chrome-old-Default.desktop"
    shortcut.parent.mkdir(parents=True, exist_ok=True)
    shortcut.write_text(f"[Desktop Entry]\nName=Font Viewer\nExec=chromium --user-data-dir={data}/aerogel/daemon-browser --app-id=old\n")
    installed = daemon.tmp / "install/share/applications" / shortcut.name
    installed.parent.mkdir(parents=True, exist_ok=True)
    installed.write_text(shortcut.read_text().replace(str(data), str(installed.parent.parent)))
    launcher = stage("md-font")
    stage("md-font")
    daemon.check("reinstall keeps pinned shortcut working", installed.read_text().count("Exec=md-font %F") == 1
                 and installed.read_text().count("NoDisplay=true") == 1)
    start(launcher)
    daemon.check("Chromium shortcut routes through Aerogel", "Exec=md-font %F\nNoDisplay=true" in shortcut.read_text())
    window = page(launcher.name)
    window.wait("document.body.innerText.includes('Open files')", "font viewer start screen")
    check_app_window(window)
    # Simulate Chromium remembering a preference to open this app in a tab.
    port, endpoint = (daemon.PROFILE / "DevToolsActivePort").read_text().splitlines()
    browser = daemon.Cdp(f"ws://127.0.0.1:{port}{endpoint}")
    browser.call("PWA.changeAppUserSettings", {
        "manifestId": window.js("location.origin + '/'"), "displayMode": "browser"})
    browser.close()
    close(window)

    path = subprocess.check_output(["fc-match", "-f", "%{file}", "sans"], text=True)
    start(launcher, path)
    window = page(launcher.name)
    window.wait("document.body.innerText.includes('1 family')", "opened font")
    check_app_window(window)
    daemon.check("font reopens with a read-only grant", window.js(
        "window.aerogel.launchArgs.files[0].write === false"))


def record():
    launcher = stage("md-record")
    # Stands in for the desktop's picker and the save dialog: a red screen with a green quarter.
    fake = """(() => {
        const canvas = Object.assign(document.createElement('canvas'), { width: 640, height: 360 });
        const context = canvas.getContext('2d');
        setInterval(() => {
            context.fillStyle = 'red'; context.fillRect(0, 0, 640, 360);
            context.fillStyle = 'lime'; context.fillRect(320, 180, 320, 180);
        }, 33);
        navigator.mediaDevices.getDisplayMedia = async () => (window.shared = canvas.captureStream(30));
        window.showSaveFilePicker = async () => (window.saved = await (await navigator.storage.getDirectory())
            .getFileHandle(`${Date.now()}.mkv`, { create: true }));
        window.recorded = async () => {
            const bytes = new Uint8Array(await (await window.saved.getFile()).arrayBuffer());
            return btoa(Array.from(bytes, (byte) => String.fromCharCode(byte)).join(''));
        };
        return true;
    })()"""

    entry = (daemon.tmp / "install/share/applications/md-record.desktop").read_text()
    daemon.check("the launcher gets a screenshot action", "Actions=screenshot;" in entry and "[Desktop Action screenshot]\nName=Take a screenshot of an area\n" in entry and
                 "Exec=md-record --screenshot\n" in entry, entry)
    fakes = daemon.tmp / "fakes"
    fakes.mkdir()
    (fakes / "niri").write_text('#!/bin/sh\necho "$*"\n')
    (fakes / "niri").chmod(0o755)
    asked = start(launcher, "--screenshot-window", extra_env={"NIRI_SOCKET": "x", "PATH": f"{fakes}:{os.environ['PATH']}"})
    daemon.check("on niri, niri takes the screenshot", asked.stdout == "msg action screenshot-window --show-pointer false\n", asked)

    start(launcher, "--screenshot", extra_env={"NIRI_SOCKET": ""})
    window = page(launcher.name)
    window.wait("document.activeElement?.id === 'choose'", "the focused button to choose a source")
    check_app_window(window)
    window.js(fake)
    window.js("document.getElementById('choose').click(); true")
    window.wait("document.querySelector('canvas') && document.getElementById('copy')?.disabled === false", "the screenshot")
    daemon.check("--screenshot takes one once a source is chosen", True)
    window.cdp.call("Browser.grantPermissions", {"permissions": ["clipboardReadWrite", "clipboardSanitizedWrite"]})
    window.cdp.call("Page.bringToFront")
    window.cdp.call("Runtime.evaluate", {"expression": "document.getElementById('copy').click()", "userGesture": True})
    window.wait("document.querySelector('[role=status]')?.textContent === 'Copied'", "the copy")
    reply = window.cdp.call("Runtime.evaluate", {"awaitPromise": True, "returnByValue": True, "expression": """(async () => {
        const [item] = await navigator.clipboard.read();
        const image = await createImageBitmap(await item.getType('image/png'));
        return [image.width, image.height];
    })()"""})
    daemon.check("copies the screenshot as an image", reply["result"].get("value") == [640, 360], reply)
    close(window)

    start(launcher, "--record-area")
    window = page(launcher.name)
    window.wait("document.body.innerText.includes('Record a part of')", "the area recorder")
    window.js(fake)
    window.js("document.getElementById('choose').click(); true")
    window.wait("document.querySelector('canvas') && document.getElementById('record')?.disabled === false", "the still to select on")
    box = window.js("(({ x, y, width, height }) => [x, y, width, height])(document.querySelector('canvas').getBoundingClientRect())")
    for kind, at in (("mousePressed", 0.5), ("mouseMoved", 0.8), ("mouseMoved", 1), ("mouseReleased", 1)):
        window.cdp.call("Input.dispatchMouseEvent", {"type": kind, "button": "left", "buttons": 1, "clickCount": 1,
                                                     "x": box[0] + box[2] * at, "y": box[1] + box[3] * at})
    window.wait("document.getElementById('record')?.textContent.includes('this part')", "the selection")
    size = [int(part) for part in window.js("document.getElementById('size').textContent").split(" × ")]
    window.js("document.getElementById('record').click(); true")
    window.wait("document.querySelector('[role=timer]')?.textContent === '0:02'", "two seconds of recording")
    window.js("document.getElementById('stop').click(); true")
    window.wait("document.querySelector('[role=status]')?.textContent.startsWith('Saved')", "the saved recording")
    reply = window.cdp.call("Runtime.evaluate", {"expression": "recorded()", "awaitPromise": True, "returnByValue": True})
    # The PixelWidth element.
    daemon.check("--record-area records the part selected on a still",
                 abs(size[0] - 320) <= 4 and b"\xb0\x82" + size[0].to_bytes(2, "big") in base64.b64decode(reply["result"]["value"]), size)
    close(window)

    start(launcher)
    window = page(launcher.name)
    window.wait("document.getElementById('choose')", "recorder start screen")
    check_app_window(window)
    window.js(fake)

    def click(button):
        window.wait(f"document.getElementById('{button}')?.disabled === false", button)
        window.js(f"document.getElementById('{button}').click(); true")

    def select(element, start, end):
        box = window.js("(({ x, y, width, height }) => [x, y, width, height])"
                        f"(document.querySelector('{element}').getBoundingClientRect())")
        for kind, at in (("mousePressed", start), ("mouseMoved", (start + end) / 2), ("mouseMoved", end), ("mouseReleased", end)):
            window.cdp.call("Input.dispatchMouseEvent", {
                "type": kind, "button": "left", "buttons": 1, "clickCount": 1,
                "x": box[0] + box[2] * at, "y": box[1] + box[3] * at})

    def recording(finish):
        window.js("window.saved = null; true")
        click("record")
        window.wait("document.querySelector('[role=timer]')?.textContent === '0:02'", "two seconds of recording")
        finish()
        window.wait("document.querySelector('[role=status]')?.textContent.startsWith('Saved')", "the saved file")
        reply = window.cdp.call("Runtime.evaluate", {"expression": "recorded()", "awaitPromise": True, "returnByValue": True})
        return base64.b64decode(reply["result"]["value"])

    def is_h264(data, width, height):
        # The EBML header, the codec's name, then the PixelWidth and PixelHeight elements.
        return (data.startswith(b"\x1a\x45\xdf\xa3") and b"matroska" in data[:64] and b"V_MPEG4/ISO/AVC" in data
                and b"\xb0\x82" + width.to_bytes(2, "big") in data and b"\xba" in data
                and any(b"\xba" + bytes([0x80 | n]) + height.to_bytes(n, "big") in data
                        for n in (1, 2) if height < 256 ** n))

    def keep(name, data):
        if os.environ.get("MD_RECORD_KEEP"):
            Path(os.environ["MD_RECORD_KEEP"], name).write_bytes(data)

    def pick(name, option):
        def key(key, code):
            window.cdp.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": key, "windowsVirtualKeyCode": code})
            window.cdp.call("Input.dispatchKeyEvent", {"type": "keyUp", "key": key, "windowsVirtualKeyCode": code})
        window.js(f"document.getElementById('{name}').focus(); true")
        key("ArrowDown", 40)
        window.wait("document.querySelector('[role=option]')", f"the {name} list")
        options = window.js("[...document.querySelectorAll('[role=option]')].map((o) => o.textContent)")
        window.js(f"[...document.querySelectorAll('[role=option]')].find((o) => o.textContent === {json.dumps(option)}).focus(); true")
        window.cdp.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": "Enter", "text": "\r", "windowsVirtualKeyCode": 13})
        window.wait(f"!document.querySelector('[role=option]') && document.getElementById('{name}').textContent === {json.dumps(option)}", option)
        return options

    click("choose")
    window.wait("document.getElementById('size')?.textContent === '640 × 360'", "the preview")
    whole = recording(lambda: click("stop"))
    keep("whole.mkv", whole)
    daemon.check("records the whole source as H.264 in Matroska", is_h264(whole, 640, 360), whole[:400])

    select("video", 0.5, 1)
    window.wait("document.getElementById('whole')", "the selection")
    size = [int(part) for part in window.js("document.getElementById('size').textContent").split(" × ")]
    daemon.check("dragging selects a part", abs(size[0] - 320) <= 4 and abs(size[1] - 180) <= 4, size)
    # Ending the sharing from the desktop, instead of Stop. stop() itself sends no event.
    part = recording(lambda: window.js(
        "(() => { const [track] = shared.getVideoTracks(); track.stop(); track.dispatchEvent(new Event('ended')); return true; })()"))
    keep("part.mkv", part)
    daemon.check("records the selection, and saves it when sharing ends", is_h264(part, *size), part[:400])
    window.wait("document.getElementById('choose') && !document.getElementById('record')", "the start screen again")

    click("choose")
    click("screenshot")
    window.wait("document.querySelector('canvas') && document.getElementById('save')", "the still picture")
    # Kept although sharing ends.
    window.js("shared.getVideoTracks()[0].dispatchEvent(new Event('ended')); true")
    select("canvas", 0.4, 0.8)
    window.wait("document.getElementById('whole')", "the selection")
    size = [int(part) for part in window.js("document.getElementById('size').textContent").split(" × ")]
    window.js("window.saved = null; true")
    click("save")
    window.wait("document.querySelector('[role=status]')?.textContent.startsWith('Saved')", "the saved screenshot")
    reply = window.cdp.call("Runtime.evaluate", {"awaitPromise": True, "returnByValue": True, "expression": """(async () => {
        const file = await saved.getFile();
        const image = await createImageBitmap(file);
        const context = new OffscreenCanvas(image.width, image.height).getContext('2d');
        context.drawImage(image, 0, 0);
        const at = (x, y) => [...context.getImageData(x, y, 1, 1).data.slice(0, 3)];
        return { size: [image.width, image.height], type: [...new Uint8Array(await file.slice(1, 4).arrayBuffer())],
            corners: [at(2, 2), at(image.width - 3, image.height - 3)] };
    })()"""})
    shot = reply["result"]["value"]
    (red, green) = shot["corners"]
    daemon.check("saves the selected part of a screenshot as PNG", bytes(shot["type"]) == b"PNG" and shot["size"] == size
                 and abs(size[0] - 256) <= 4 and abs(size[1] - 144) <= 4
                 and red[0] > 200 > 60 > red[1] and green[1] > 200 > 60 > green[0], shot)
    window.wait("document.getElementById('choose') && !document.getElementById('screenshot')", "the start screen after sharing ended")

    pick("codec", "VP8")
    containers = pick("container", "MP4")
    daemon.check("a codec the file type can't hold is replaced", containers == ["MKV", "MP4", "WebM"] and
                 window.js("document.getElementById('codec').textContent") == "H.264", containers)
    pick("codec", "AV1")
    pick("fps", "15 fps")
    click("choose")
    mp4 = recording(lambda: click("stop"))
    keep("chosen.mp4", mp4)
    daemon.check("records in the chosen format", mp4[4:8] == b"ftyp" and b"av01" in mp4, mp4[:200])
    window.js("location.reload(); true")
    window.wait("document.getElementById('container')?.textContent === 'MP4' && document.getElementById('codec').textContent === 'AV1'"
                " && document.getElementById('fps').textContent === '15 fps'", "the remembered choices")
    daemon.check("the choices are remembered", True)


def broken_manifest(launcher):
    app = daemon.tmp / "broken"
    app.mkdir()
    config = json.loads((launcher.parent.parent / "share" / launcher.name / "aerogel.cfg.json").read_text())
    config["appId"] = "broken-viewer"
    (app / "aerogel.cfg.json").write_text(json.dumps(config))
    (app / "index.html").write_text("<title>Missing manifest</title>")
    result = start(launcher, check=False, extra_env={"MD_VIEWER_APP_DIR": str(app)})
    daemon.check("failed installation cannot fall back to browser UI",
                 result.returncode != 0 and not daemon.targets("//broken-viewer.localhost:"), result.stderr)


def image_viewer():
    legacy = daemon.tmp / "install/bin/md-wallpaper"
    legacy.parent.mkdir(parents=True, exist_ok=True)
    legacy.write_text("#!/bin/sh\ncase $name in\n    md-pdf|md-wallpaper) ;;\nesac\n")
    stage("md-image-viewer")
    launcher = stage("md-image-viewer")
    daemon.check("legacy command follows viewer updates", legacy.resolve() == launcher)
    start(legacy)
    start_page = page(launcher.name)
    start_page.wait("document.getElementById('start-file')", "image viewer start screen")
    daemon.check("empty image viewer opens in the daemon", True)
    check_app_window(start_page)
    close(start_page)

    names = ["wallpaper café's.svg", "-second.svg"]
    for name in names:
        (daemon.tmp / name).write_text('<svg xmlns="http://www.w3.org/2000/svg" width="60" height="40">'
                                       '<rect width="60" height="40" fill="green"/></svg>')
    start(launcher, *names)
    window = page(launcher.name)
    window.wait("document.getElementById('viewer-img')?.naturalWidth === 60", "first image rendered")
    daemon.check("a batch of images opens in order with read-only grants", window.js(
        "window.aerogel.launchArgs.files.length === 2 && window.aerogel.launchArgs.files.every(f => !f.write)"
        f" && document.getElementById('header-title')?.textContent === {json.dumps(names[0])}"))
    window.js("document.getElementById('btn-next').click(); true")
    window.wait(f"document.getElementById('header-title')?.textContent === {json.dumps(names[1])}", "next image")
    daemon.check("the viewer navigates the batch", True)
    check_app_window(window)
    broken_manifest(launcher)


if __name__ == "__main__":
    daemon.run(*{"font": (font,), "pdf": (pdf,), "image-viewer": (image_viewer,), "record": (record,), "both": (pdf, image_viewer)}[sys.argv[1]])
