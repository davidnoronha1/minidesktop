#!/usr/bin/env python3
"""Headless Chromium E2E test and screenshot capture for md-wallpaper.

showDirectoryPicker() cannot be driven headlessly, so the page's picker is
replaced by a shim that fills an Origin Private File System folder with the
generated test images and returns its handle. Everything else is the real app.

Checks: folder grid and thumbnails, subfolders toggle, undecodable file, remembered
folder reopened on reload, viewer zoom/pan keys and navigation, wallpaper layouts,
the assumed $HOME path, resolution and setter controls, and the launch-argument
path (a file handed over by the launcher, read-only).

Writes screenshots into docs/. Never opens a window on the user's screen.
"""

import json
import sys
import tempfile
import shutil
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Chromium, Site  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
TESTDATA = ROOT / "testdata"
DOCS = ROOT / "docs"
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".avif", ".svg"}
FAILS = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        FAILS.append(what)


def press(chrome, key, code, vk):
    chrome.call([("Input.dispatchKeyEvent", {"type": "keyDown", "key": key, "code": code, "text": key if len(key) == 1 else "", "windowsVirtualKeyCode": vk})])
    chrome.call([("Input.dispatchKeyEvent", {"type": "keyUp", "key": key, "code": code, "windowsVirtualKeyCode": vk})])


def files_in(folder: Path):
    return sorted(p.name for p in folder.iterdir() if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in IMAGE_EXTS)


def picker_shim(top_files, sub_files):
    entries = [{"dir": "", "name": n, "url": f"/_testdata/{n}"} for n in top_files]
    entries += [{"dir": "subfolder", "name": n, "url": f"/_testdata/subfolder/{n}"} for n in sub_files]
    return f"""
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.showDirectoryPicker = async () => {{
  const root = await navigator.storage.getDirectory();
  const dir = await root.getDirectoryHandle('Wallpapers', {{ create: true }});
  const entries = {json.dumps(entries)};
  for (const e of entries) {{
    const target = e.dir ? await dir.getDirectoryHandle(e.dir, {{ create: true }}) : dir;
    const blob = await (await fetch(e.url)).blob();
    const w = await (await target.getFileHandle(e.name, {{ create: true }})).createWritable();
    await w.write(blob);
    await w.close();
  }}
  const bad = await dir.getFileHandle('broken.png', {{ create: true }});
  const bw = await bad.createWritable();
  await bw.write(new Blob(['this is not an image']));
  await bw.close();
  return dir;
}};
"""


def card_names(chrome):
    return chrome.evaluate("[...document.querySelectorAll('.thumb-card')].map(c => c.querySelector('.thumb-name').textContent)")


def run_library(site, top, sub):
    chrome = Chromium(width=1920, height=1080, dpr=1)
    try:
        chrome.add_init_script(picker_shim(top, sub))
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('grid-status').textContent.includes('Open folder')", what="empty state")
        check(True, "fresh start shows the empty state")

        chrome.evaluate("document.getElementById('btn-open').click()")
        n_top = len(top) + 1  # plus broken.png
        chrome.wait_for(f"document.querySelectorAll('.thumb-card').length === {n_top}", what="folder listing")
        names = card_names(chrome)
        check(len(names) == n_top and not any(n.startswith(".") for n in names), f"lists {n_top} top-level images, hidden files skipped")
        check(not any("nested" in n for n in names), "subfolder images are hidden until Subfolders is on")

        chrome.wait_for(f"document.querySelectorAll('.thumb-card canvas:not([hidden])').length === {len(top)}", what="thumbnails")
        chrome.wait_for("[...document.querySelectorAll('.thumb-ph')].some(p => p.textContent === 'Cannot preview')", what="undecodable card")
        check(True, "decodable images get thumbnails; the broken file says Cannot preview")
        dims = chrome.wait_for(
            "(() => { const c = [...document.querySelectorAll('.thumb-card')].find(c => c.querySelector('.thumb-name').textContent.startsWith('landscape')); const d = c && c.querySelector('.thumb-dims').textContent; return d && d !== '—' ? d : false; })()",
            what="landscape dims",
        )
        check(dims == "1920×1080", f"grid shows header dimensions: {dims}")

        chrome.evaluate("document.getElementById('chk-recursive').click()")
        n_rec = n_top + len(sub)
        chrome.wait_for(f"document.querySelectorAll('.thumb-card').length === {n_rec}", what="recursive listing")
        check(any("subfolder" in n or "nested" in n for n in card_names(chrome)), "Subfolders reveals nested images")
        chrome.evaluate("document.getElementById('chk-recursive').click()")
        chrome.wait_for(f"document.querySelectorAll('.thumb-card').length === {n_top}", what="back to top level")
        chrome.screenshot(DOCS / "grid.png")

        # Reload: the remembered folder reopens by itself.
        chrome.navigate(site.url)
        chrome.wait_for(f"document.querySelectorAll('.thumb-card').length === {n_top}", what="remembered folder reopens")
        check(True, "remembered folder reopens on reload without the picker")

        # Viewer.
        landscape_idx = card_names(chrome).index("landscape-1920x1080.png")
        chrome.evaluate(f"document.querySelectorAll('.thumb-card')[{landscape_idx}].click()")
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').complete && document.getElementById('viewer-img').naturalWidth === 1920", what="viewer image")
        info = chrome.evaluate("document.getElementById('viewer-info').textContent")
        check("1920×1080" in info, f"viewer shows natural size and file size: {info!r}")
        press(chrome, "1", "Digit1", 49)
        check(chrome.evaluate("document.getElementById('viewer-img').style.width") == "1920px", "key 1 shows 100%")
        press(chrome, "f", "KeyF", 70)
        fit_w = chrome.evaluate("parseFloat(document.getElementById('viewer-img').style.width)")
        check(0 < fit_w < 1920, f"key f fits the window ({fit_w:.0f}px wide)")
        press(chrome, "+", "Equal", 187)
        check(chrome.evaluate("parseFloat(document.getElementById('viewer-img').style.width)") > fit_w, "key + zooms in")
        chrome.evaluate("document.getElementById('viewer-stage').dispatchEvent(new PointerEvent('pointerdown', {button: 0, clientX: 10, clientY: 10, bubbles: true, pointerId: 1}))")
        chrome.evaluate("document.getElementById('viewer-stage').dispatchEvent(new PointerEvent('pointermove', {clientX: 40, clientY: 10, bubbles: true, pointerId: 1}))")
        chrome.evaluate("document.getElementById('viewer-stage').dispatchEvent(new PointerEvent('pointerup', {bubbles: true, pointerId: 1}))")
        chrome.screenshot(DOCS / "viewer.png")
        press(chrome, "ArrowRight", "ArrowRight", 39)
        want = f"{landscape_idx + 2} / {n_top}"
        sub_label = chrome.wait_for(f"document.getElementById('header-sub').textContent === '{want}' && document.getElementById('header-sub').textContent", what="next image")
        check(sub_label == want, f"ArrowRight goes to the next image: {sub_label}")
        press(chrome, "ArrowLeft", "ArrowLeft", 37)

        # Wallpaper layouts for the landscape image.
        press(chrome, "w", "KeyW", 87)
        chrome.wait_for("document.getElementById('view-wallpaper').hidden === false", what="wallpaper view")
        cmd = chrome.evaluate("document.getElementById('cmd-shell').textContent")
        check(cmd.startswith("swaybg -i \"$HOME/Pictures/Wallpapers/landscape-1920x1080.png\"") or "$HOME/Pictures/Wallpapers/landscape-1920x1080.png" in cmd, f"command uses the assumed path: {cmd}")
        check(chrome.evaluate("document.getElementById('res-select').value") == "screen", "resolution defaults to this screen")
        label = chrome.evaluate("document.getElementById('res-select').selectedOptions[0].textContent")
        check(label.startswith("This screen · "), f"resolution label: {label}")
        check(chrome.evaluate("document.getElementById('backend-select').value") == "swaybg", "setter defaults to swaybg")
        check(chrome.evaluate("document.querySelectorAll('.mode-card').length") == 6, "six layout cards")
        screen_size = chrome.evaluate("`${Math.round(screen.width * (window.devicePixelRatio || 1))}×${Math.round(screen.height * (window.devicePixelRatio || 1))}`")
        check(label == f"This screen · {screen_size}", f"'this screen' is the page's screen size x devicePixelRatio: {label} vs {screen_size}")
        check(f"Output {screen_size}" in chrome.evaluate("document.getElementById('meta-bar').textContent"), "output pill shows the screen size")
        conf = chrome.evaluate("document.getElementById('cmd-config').textContent")
        check(conf.startswith('spawn-at-startup "sh" "-c"'), f"niri autostart wraps the $HOME path in sh: {conf[:40]}")

        chrome.evaluate("document.querySelector('.mode-card[data-mode=tile]').click()")
        check("-m tile" in chrome.evaluate("document.getElementById('cmd-shell').textContent"), "clicking Tile updates the command")
        press(chrome, "3", "Digit3", 51)
        check("-m stretch" in chrome.evaluate("document.getElementById('cmd-shell').textContent"), "key 3 selects Stretch")
        chrome.screenshot(DOCS / "wallpaper.png")

        chrome.evaluate("document.getElementById('res-select').value = 'custom'; document.getElementById('res-select').dispatchEvent(new Event('change'))")
        chrome.evaluate("document.getElementById('res-w').value = '2560'; document.getElementById('res-w').dispatchEvent(new Event('change'))")
        chrome.evaluate("document.getElementById('res-h').value = '1440'; document.getElementById('res-h').dispatchEvent(new Event('change'))")
        check("Output 2560×1440" in chrome.evaluate("document.getElementById('meta-bar').textContent"), "custom resolution changes the output")

        chrome.evaluate("document.getElementById('backend-select').value = 'feh'; document.getElementById('backend-select').dispatchEvent(new Event('change'))")
        check("feh" in chrome.evaluate("document.getElementById('cmd-shell').textContent"), "setter dropdown switches the command")

        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-viewer').hidden === false", what="Esc to viewer")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for(f"document.getElementById('view-grid').hidden === false && document.querySelectorAll('.thumb-card').length === {n_top}", what="Esc to grid")
        check(True, "Esc steps back: wallpaper, viewer, grid")

        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors: {errors}")
    finally:
        chrome.close()


def run_launch(site):
    chrome = Chromium(width=1920, height=1080, dpr=1)
    try:
        token = "0123456789abcdef0123456789abcdef"
        chrome.add_init_script(
            "window.__errors = []; window.addEventListener('error', (e) => window.__errors.push(String(e.message)));"
            "window.aerogel = { ready: Promise.resolve(),"
            f" launchArgs: {{ files: [{{ path: '/home/u/Pictures/sky.png', token: '{token}', size: 35979, read: true, write: false }}] }},"
            " fileUrl: (t) => '/_aerogel/file/' + t, onLaunch(cb) { return () => {}; } };"
        )
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').naturalWidth === 1920", what="launch file opens")
        check(True, "a launch-argument file opens straight into the viewer")
        press(chrome, "w", "KeyW", 87)
        chrome.wait_for("document.getElementById('view-wallpaper').hidden === false", what="wallpaper from launch file")
        cmd = chrome.evaluate("document.getElementById('cmd-shell').textContent")
        check("/home/u/Pictures/sky.png" in cmd and "$HOME" not in cmd, f"launch file keeps its real path: {cmd}")
        note = chrome.evaluate("document.getElementById('cmd-note').textContent")
        check("from the command line" in note, "the note says the path came from the command line")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-viewer').hidden === false", what="back to viewer")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.querySelectorAll('.thumb-card').length === 1", what="launch files in the grid")
        check(True, "the launch file is also listed in the grid")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors on the launch path: {errors}")
    finally:
        chrome.close()


def main() -> int:
    if not (TESTDATA / "landscape-1920x1080.png").exists():
        import subprocess
        subprocess.run([sys.executable, str(ROOT / "scripts" / "make_testdata.py"), str(TESTDATA)], check=True)
    top = files_in(TESTDATA)
    sub = files_in(TESTDATA / "subfolder")
    launch_file = TESTDATA / "landscape-1920x1080.png"
    token = "0123456789abcdef0123456789abcdef"
    site = Site(tokens={token: str(launch_file)}, static={"/_testdata/": str(TESTDATA)})
    try:
        run_library(site, top, sub)
        run_launch(site)
    finally:
        site.close()
    print()
    if FAILS:
        print(f"{len(FAILS)} check(s) failed")
        return 1
    print("all end-to-end checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
