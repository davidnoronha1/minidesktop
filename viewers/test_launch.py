#!/usr/bin/env python3
"""Exercise the real viewer launcher and file grants in an isolated Aerogel daemon."""

import json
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
    daemon.run(*{"font": (font,), "pdf": (pdf,), "image-viewer": (image_viewer,), "both": (pdf, image_viewer)}[sys.argv[1]])
