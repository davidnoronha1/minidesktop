#!/usr/bin/env python3
"""The window in an isolated aerogel daemon and headless Chromium, with a stand-in for md-wallpaper that
needs no compositor. With MD_WALLPAPER=path it is the real one, on $WAYLAND_DISPLAY."""

import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
import headless_daemon as daemon

bin = daemon.tmp / "install/bin"
log = daemon.tmp / "calls"
real = os.environ.get("MD_WALLPAPER")

# Shows any shader with a main function.
FAKE = f"""#!{sys.executable}
import json, shutil, sys, tarfile
from pathlib import Path
args = sys.argv[1:]
open({str(log)!r}, "a").write(" ".join(args) + "\\n")
state, current = Path({str(daemon.tmp / "state")!r}), Path({str(daemon.tmp / "data/aerogel/md-wallpaper/current.wall")!r})
if args == ["--status"]: print(state.read_text() if state.exists() else "none")
elif args == ["--stop"]: state.unlink(missing_ok=True)
elif args[0] == "--edit":
    if not state.exists() or state.read_text() != "live": sys.exit(3)
    if "main" not in (json.loads(args[1])["shader"] or "main"): sys.exit("0:2(1): error: no main")
else:
    file = next((a for a in args if a.startswith("/")), None)
    if file:
        with tarfile.open(file) as tar:
            if "shader.frag" in tar.getnames() and b"main" not in tar.extractfile("shader.frag").read():
                sys.exit("error: 0:1(1): no main")
        shutil.copy(file, current)
    state.write_text("live" if "--live" in args else "still")
"""


def window():
    subprocess.run(["make", "-C", ROOT / "wallpaper", "-o", "build", "-o", "aerogel-build", "install",
                    f"PREFIX={daemon.tmp / 'install'}"], env=daemon.env, check=True, stdout=subprocess.DEVNULL)
    # aerogel.cfg.json has the usual folder, and md-wallpaper takes $XDG_DATA_HOME.
    (daemon.tmp / "home/.local").mkdir()
    (daemon.tmp / "home/.local/share").symlink_to(daemon.tmp / "data")
    # On a busy computer aerogel gives up on the browser before it has started.
    daemon.wait_until(lambda: subprocess.run([bin / "md-wallpaper", "--window"], env=daemon.env, timeout=25,
                                             stderr=subprocess.DEVNULL).returncode == 0, "the window to open", 40)
    program = bin / "md-wallpaper"
    program.rename(bin / "window")
    if real:
        program.symlink_to(bin / "window")
    else:
        program.write_text(FAKE)
        program.chmod(0o755)
    page = daemon.Page()
    page.attach("//md-wallpaper.localhost:")
    page.wait("document.querySelector('[role=option]')", "the list")
    current = daemon.tmp / "data/aerogel/md-wallpaper/current.wall"
    hook = globals().get("on_step", lambda page, name: None)

    def click(name):
        found = page.js(f"""(() => {{
            const button = [...document.querySelectorAll('button')].find((b) => b.textContent.trim() === {json.dumps(name)});
            button?.click(); return !!button; }})()""")
        assert found, f"no button {name}"

    def mode(name):
        page.js(f"[...document.querySelectorAll('[role=radio]')].find((b) => b.textContent.includes('{name}')).click()")

    def status():
        return subprocess.run([bin / "md-wallpaper", "--status"], env=daemon.env, capture_output=True, text=True).stdout.strip()

    def pid():
        """The one that runs."""
        return next(Path(daemon.env["XDG_RUNTIME_DIR"]).glob("md-wallpaper-*[0-9]")).read_text() if real else None

    def shown(test, what):
        """Waits until the wallpaper that shows is as `test` wants."""
        def look():
            with tarfile.open(current) as tar:
                files = {name: tar.extractfile(name).read() for name in tar.getnames()}
            return test(json.loads(files["wall.json"]), files)
        daemon.wait_until(look, what)
        daemon.check(what, True)

    def type_shader(text):
        page.js(f"""(() => {{ const area = document.querySelector('textarea');
            Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(area, {json.dumps(text)});
            area.dispatchEvent(new InputEvent('input', {{ bubbles: true }})); }})()""")

    daemon.check("opening it changes nothing", not current.exists() and status() == "none")
    click("Flowers")
    shown(lambda options, _: options["preset"] == "flowers" and options["seed"] > 0, "choosing Flowers shows them")
    page.wait("document.getElementById('command').textContent.startsWith('md-wallpaper --preset flowers --seed ')", "their command")
    page.wait("document.getElementById('off')", "that it is on")
    daemon.check("a still one", status() == "still", status())
    hook(page, "flowers")

    mode("Live")
    daemon.wait_until(lambda: status() == "live", "Live")
    page.wait("document.getElementById('command').textContent.endsWith(' --live')", "a live command")
    click("Life")
    shown(lambda options, _: options["preset"] == "life", "choosing Life shows it")
    hook(page, "life")

    click("New shader")
    shown(lambda _, files: b"hills" in files.get("shader.frag", b""), "a new shader shows")
    hook(page, "shader")
    page.wait("!document.getElementById('command')", "no command for what isn't saved")
    good = page.js("document.querySelector('textarea').value")
    daemon.check("it is highlighted", page.js("document.querySelector('pre.hljs .hljs-type, pre.hljs .hljs-keyword') !== null"))
    daemon.check("the text lies over its colors", page.js("""(() => {
        const [a, b] = ['pre.hljs', 'textarea'].map((s) => document.querySelector(s));
        return a.offsetWidth === b.offsetWidth && b.scrollHeight <= b.clientHeight && getComputedStyle(a).font === getComputedStyle(b).font; })()"""))
    before = pid()
    type_shader("#version 300 es\nbroken")
    page.wait("document.getElementById('problem').textContent.includes('0:2')", "the error")
    daemon.check("no scrollbars around a short one", page.js("""(() => { const e = document.querySelector('pre.hljs').parentElement.parentElement;
        return e.scrollWidth <= e.clientWidth && e.scrollHeight <= e.clientHeight; })()"""))
    daemon.check("its line is marked", page.js("document.querySelector('[data-wrong]').textContent") == "2")
    shown(lambda _, files: b"hills" in files["shader.frag"], "a broken shader leaves the last one")
    hook(page, "broken")
    type_shader(good.replace("0.75, 0.45, 0.55", "0.2, 0.9, 0.3"))
    shown(lambda _, files: b"0.2, 0.9, 0.3" in files["shader.frag"], "a repaired shader shows")
    page.wait("document.getElementById('problem').textContent.startsWith('It compiles')", "no more error")
    if real:
        daemon.check("without starting md-wallpaper again", pid() == before)

    # A PNG of a red half and a blue one, dropped on the window.
    page.js("""(async () => {
        const canvas = new OffscreenCanvas(300, 200), c = canvas.getContext('2d');
        c.fillStyle = '#f00'; c.fillRect(0, 0, 150, 200); c.fillStyle = '#00f'; c.fillRect(150, 0, 150, 200);
        const data = new DataTransfer();
        data.items.add(new File([await canvas.convertToBlob()], 'halves.png', { type: 'image/png' }));
        window.dispatchEvent(new DragEvent('drop', { dataTransfer: data, bubbles: true, cancelable: true }));
    })()""")
    ppm = b"P6\n300 200\n255\n" + (b"\xff\0\0" * 150 + b"\0\0\xff" * 150) * 200
    shown(lambda _, files: files.get("image.ppm") == ppm and "shader.frag" not in files, "a dropped image shows")
    page.wait("document.querySelector('main canvas')?.width === 300", "the image in the window")
    hook(page, "image")
    click("Draw it with a shader")
    shown(lambda _, files: files.get("image.ppm") == ppm and b"sampler2D image" in files.get("shader.frag", b""), "a shader draws the image")
    hook(page, "effect")

    page.js("""(() => { const input = document.getElementById('name');
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, 'Two halves');
        input.dispatchEvent(new InputEvent('input', { bubbles: true })); })()""")
    page.wait("!document.getElementById('save').disabled", "the save button")
    click("Save")
    file = daemon.tmp / "home/Pictures/Wallpapers/Two halves.wall"
    page.wait("document.querySelector('[role=status]')?.textContent.startsWith('Saved')", "saving")
    with tarfile.open(file) as tar:
        daemon.check("the file has all of it", tar.getnames() == ["wall.json", "shader.frag", "image.ppm"], tar.getnames())
    daemon.check("its command has the file", page.js("document.getElementById('command').textContent") == f"md-wallpaper '{file.resolve()}' --live")
    hook(page, "saved")

    click("Life")
    shown(lambda options, files: len(files) == 1, "back to Life")
    click("Two halves")
    shown(lambda _, files: "image.ppm" in files, "a saved one shows")
    mode("Still")
    daemon.wait_until(lambda: status() == "still", "Still")
    click("Put back")
    daemon.wait_until(lambda: status() == "none", "Put back")
    daemon.check("Put back ends what this window started", True)

    # Its library is unloaded with it, so that an update doesn't need another aerogel.
    page.cdp.call("Target.closeTarget", {"targetId": page.id})
    listed = lambda: json.loads(subprocess.run([daemon.DAEMON, "daemon", "list"], env=daemon.env, capture_output=True, text=True).stdout)["apps"]
    daemon.wait_until(lambda: not listed(), "the window to unload")
    subprocess.run([bin / "window", "--window"], env=daemon.env, timeout=25, check=True)
    page = daemon.Page()
    page.attach("//md-wallpaper.localhost:")
    page.wait("[...document.querySelectorAll('[role=option]')].some((o) => o.textContent.includes('Two halves'))", "the saved one")
    daemon.check("it opens again after closing", True)


if __name__ == "__main__":
    if real:
        daemon.env["WAYLAND_DISPLAY"] = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
    daemon.env["PATH"] = f"{bin}:{daemon.env['PATH']}"
    shots = os.environ.get("SHOTS")
    if shots:
        def on_step(page, name):
            import time
            time.sleep(1)
            png = page.cdp.call("Page.captureScreenshot", {"format": "png"})["data"]
            Path(shots, f"{name}.png").write_bytes(base64.b64decode(png))
            if real:
                subprocess.run(["niri", "msg", "action", "screenshot-screen", "--path", f"{shots}/{name}-desktop.png",
                                "--write-to-disk", "true", "--show-pointer", "false"])
                time.sleep(0.7)
    daemon.run(window)
