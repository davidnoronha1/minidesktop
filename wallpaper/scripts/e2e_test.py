#!/usr/bin/env python3
"""Headless Chromium E2E test and screenshot capture for md-wallpaper.

showDirectoryPicker() and showOpenFilePicker() cannot be driven headlessly, so
the page's pickers are replaced by shims that fill an Origin Private File System
folder with the generated test images and return its handles. Drag and drop is
driven with synthetic drop events whose DataTransfer items return those same
OPFS handles from getAsFileSystemHandle(). Everything else is the real app.

Checks: start page, service worker cache, folder grid and thumbnails, subfolders toggle,
undecodable file, remembered folder offered on the start page after reload, viewer zoom/pan
keys and navigation, wallpaper layouts, the assumed $HOME path, resolution and setter
controls, the launchQueue path (files handed over by the installed app, as handles), the
folder fallback (a real webkitdirectory input), a dropped folder entry (webkitGetAsEntry),
Select file, and dropping a folder or a file on the start page and while browsing.

Writes screenshots into docs/. Never opens a window on the user's screen.
"""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Chromium, Site  # noqa: E402
from make_tiff import write_tiff  # noqa: E402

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
    chrome.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": key, "code": code, "text": key if len(key) == 1 else "", "windowsVirtualKeyCode": vk})
    chrome.call("Input.dispatchKeyEvent", {"type": "keyUp", "key": key, "code": code, "windowsVirtualKeyCode": vk})


def files_in(folder: Path):
    return sorted(p.name for p in folder.iterdir() if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in IMAGE_EXTS)


def picker_shim(top_files, sub_files):
    entries = [{"dir": "", "name": n, "url": f"/_testdata/{n}"} for n in top_files]
    entries += [{"dir": "subfolder", "name": n, "url": f"/_testdata/subfolder/{n}"} for n in sub_files]
    return f"""
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__fillWallpapers = async () => {{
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
window.showDirectoryPicker = async () => window.__fillWallpapers();
window.showOpenFilePicker = async () => {{
  const dir = await window.__fillWallpapers();
  return [await dir.getFileHandle('landscape-1920x1080.png')];
}};
"""


def card_names(chrome):
    return chrome.evaluate("[...document.querySelectorAll('[data-testid=thumb]')].map(c => c.querySelector('[data-testid=thumb-name]').textContent)")


def run_library(site, top, sub):
    chrome = Chromium(width=1920, height=1080)
    try:
        chrome.add_init_script(picker_shim(top, sub))
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page")
        check(True, "fresh start shows the start page")

        chrome.evaluate("document.getElementById('start-folder').click()")
        n_top = len(top) + 1  # plus broken.png
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="folder listing")
        names = card_names(chrome)
        check(len(names) == n_top and not any(n.startswith(".") for n in names), f"lists {n_top} top-level images, hidden files skipped")
        check(not any("nested" in n for n in names), "subfolder images are hidden until Subfolders is on")

        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb] canvas:not([hidden])').length === {len(top)}", what="thumbnails")
        chrome.wait_for("[...document.querySelectorAll('[data-testid=thumb-placeholder]')].some(p => p.textContent === 'Cannot preview')", what="undecodable card")
        check(True, "decodable images get thumbnails; the broken file says Cannot preview")
        dims = chrome.wait_for(
            "(() => { const c = [...document.querySelectorAll('[data-testid=thumb]')].find(c => c.querySelector('[data-testid=thumb-name]').textContent.startsWith('landscape')); const d = c && c.querySelector('[data-testid=thumb-dims]').textContent; return d && d !== '—' ? d : false; })()",
            what="landscape dims",
        )
        check(dims == "1920×1080", f"grid shows header dimensions: {dims}")

        chrome.evaluate("document.getElementById('chk-recursive').click()")
        n_rec = n_top + len(sub)
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_rec}", what="recursive listing")
        check(any("subfolder" in n or "nested" in n for n in card_names(chrome)), "Subfolders reveals nested images")
        chrome.evaluate("document.getElementById('chk-recursive').click()")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="back to top level")
        chrome.screenshot(DOCS / "grid.png")

        # Reload: the start page offers the remembered folder; one click reopens it.
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false && document.querySelectorAll('#start-recent [data-testid=recent]').length === 1", what="recent folder on start page")
        check(True, "remembered folder is offered on the start page after reload")
        chrome.evaluate("document.querySelector('#start-recent [data-testid=recent]').click()")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="recent folder reopens")
        check(True, "clicking the recent folder reopens it without the picker")

        # Viewer.
        landscape_idx = card_names(chrome).index("landscape-1920x1080.png")
        chrome.evaluate(f"document.querySelectorAll('[data-testid=thumb]')[{landscape_idx}].click()")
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
        # Shift+drag a region: it grows to fill the view.
        press(chrome, "f", "KeyF", 70)
        before = chrome.evaluate("parseFloat(document.getElementById('viewer-img').style.width)")
        chrome.evaluate("(() => { const s = document.getElementById('viewer-stage'); const r = s.getBoundingClientRect(); const at = (dx, dy) => ({bubbles: true, pointerId: 1, button: 0, shiftKey: true, clientX: r.left + r.width / 2 + dx, clientY: r.top + r.height / 2 + dy}); s.dispatchEvent(new PointerEvent('pointerdown', at(-r.width / 8, -r.height / 8))); s.dispatchEvent(new PointerEvent('pointermove', at(r.width / 8, r.height / 8))); s.dispatchEvent(new PointerEvent('pointerup', at(r.width / 8, r.height / 8))); })()")
        after = chrome.evaluate("parseFloat(document.getElementById('viewer-img').style.width)")
        check(abs(after / before - 4) < 0.05, f"Shift+drag over a quarter of the view zooms 4x ({before:.0f} -> {after:.0f}px)")

        # Zoom to a percentage, then crop part of the image for this screen.
        chrome.evaluate("const z = document.getElementById('zoom-input'); z.value = '200'; z.dispatchEvent(new Event('change'))")
        check(chrome.evaluate("document.getElementById('viewer-img').style.width") == "3840px", "the zoom field sets 200%")
        press(chrome, "c", "KeyC", 67)
        check(chrome.evaluate("!document.getElementById('viewer-frame').hidden && !document.getElementById('btn-save-crop').hidden"), "c shows the crop frame and the save button")
        aspect = chrome.evaluate("(() => { const r = document.getElementById('viewer-frame').getBoundingClientRect(); return r.width / r.height - screen.width / screen.height; })()")
        check(abs(aspect) < 0.01, "the crop frame has the screen's aspect ratio")
        chrome.evaluate("const z2 = document.getElementById('zoom-input'); z2.value = '400'; z2.dispatchEvent(new Event('change'))")
        kept = chrome.evaluate("document.getElementById('viewer-info').textContent")
        check(kept.startswith("keeps "), f"the viewer says what the crop keeps: {kept}")
        chrome.evaluate("window.showSaveFilePicker = async (o) => (await (await navigator.storage.getDirectory()).getDirectoryHandle('crops', { create: true })).getFileHandle(o.suggestedName, { create: true })")
        chrome.evaluate("document.getElementById('btn-save-crop').click()")
        chrome.wait_for("document.getElementById('view-wallpaper').hidden === false && document.getElementById('cmd-shell').textContent.includes('-crop-')", what="cropped wallpaper")
        size = chrome.evaluate("`${Math.round(screen.width * (window.devicePixelRatio || 1))}×${Math.round(screen.height * (window.devicePixelRatio || 1))}`")
        chrome.wait_for(f"document.getElementById('meta-bar').textContent.includes('Image {size}')", what="crop has the screen size")
        check(True, "Use as wallpaper saves a screen-sized crop and shows its layouts")

        # Back to the folder (now a remembered one) for the rest.
        chrome.navigate(site.url)
        chrome.wait_for("document.querySelectorAll('#start-recent [data-testid=recent]').length === 1", what="start page after crop")
        chrome.evaluate("document.querySelector('#start-recent [data-testid=recent]').click()")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="library again")
        chrome.evaluate(f"document.querySelectorAll('[data-testid=thumb]')[{landscape_idx}].click()")
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').naturalWidth === 1920", what="viewer again")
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
        check(chrome.evaluate("document.querySelectorAll('[data-mode]').length") == 6, "six layout cards")
        screen_size = chrome.evaluate("`${Math.round(screen.width * (window.devicePixelRatio || 1))}×${Math.round(screen.height * (window.devicePixelRatio || 1))}`")
        check(label == f"This screen · {screen_size}", f"'this screen' is the page's screen size x devicePixelRatio: {label} vs {screen_size}")
        check(f"Output {screen_size}" in chrome.evaluate("document.getElementById('meta-bar').textContent"), "output pill shows the screen size")
        conf = chrome.evaluate("document.getElementById('cmd-config').textContent")
        check(conf.startswith('spawn-at-startup "sh" "-c"'), f"niri autostart wraps the $HOME path in sh: {conf[:40]}")

        chrome.evaluate("document.querySelector('[data-mode=tile]').click()")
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
        chrome.wait_for(f"document.getElementById('view-grid').hidden === false && document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="Esc to grid")
        check(True, "Esc steps back: wallpaper, viewer, grid")

        # Drop a single image while the library is open: it opens in the viewer.
        drop_file = "landscape-1920x1080.png"
        chrome.evaluate(DROP_JS + f"""
          (async () => {{
            const dir = await window.__fillWallpapers();
            const fh = await dir.getFileHandle('{drop_file}');
            window.dispatchEvent(dropEvent('drop', [fh]));
          }})()""")
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').naturalWidth === 1920", what="file dropped while browsing")
        check(chrome.evaluate("document.getElementById('header-title').textContent") == drop_file, "a file dropped while browsing opens in the viewer")
        press(chrome, "w", "KeyW", 87)
        chrome.wait_for("document.getElementById('view-wallpaper').hidden === false", what="wallpaper for dropped file")
        cmd = chrome.evaluate("document.getElementById('cmd-shell').textContent")
        check('"$HOME/Pictures/landscape-1920x1080.png"' in cmd, f"a dropped file has no folder, so it uses the assumed ~/Pictures path: {cmd}")
        check("Assumed path" in chrome.evaluate("document.getElementById('cmd-note').textContent"), "the note says the path is assumed")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-viewer').hidden === false", what="back to viewer after drop")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-grid').hidden === false && document.querySelectorAll('[data-testid=thumb]').length === 1", what="dropped file in the library")
        check(True, "Esc from a dropped file goes to its one-card library")

        # Drop a folder while browsing: it replaces the library.
        chrome.evaluate(DROP_JS + """
          (async () => {
            const dir = await window.__fillWallpapers();
            window.dispatchEvent(dropEvent('drop', [dir]));
          })()""")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {n_top}", what="folder dropped while browsing")
        check(chrome.evaluate("document.getElementById('header-title').textContent") == "Wallpapers", "a folder dropped while browsing replaces the library")

        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors: {errors}")
    finally:
        chrome.close()


DROP_JS = """
window.dropEvent = (type, handles) => {
  const ev = new Event(type, { bubbles: true, cancelable: true });
  const items = handles.map((h) => ({ kind: 'file', getAsFileSystemHandle: async () => h }));
  ev.dataTransfer = { types: ['Files'], items, files: [] };
  return ev;
};
"""


def run_start_page(site, top):
    """Start page: Select file, the drop zone with a hint, and dropping a folder on it."""
    chrome = Chromium(width=1920, height=1080)
    try:
        chrome.add_init_script(picker_shim(top, []))
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page")
        # The service worker precaches the bundle; wait for it, then the cache must hold the app.
        chrome.wait_for("navigator.serviceWorker.ready.then(() => true)", what="service worker ready")
        cached = chrome.wait_for(
            "caches.keys().then(async (ks) => { for (const k of ks) { if (k.startsWith('md-wallpaper-') && await (await caches.open(k)).match('/md-wallpaper.js')) return k; } return false; })",
            what="precached app",
        )
        check(str(cached).startswith("md-wallpaper-"), f"the service worker caches the app: {cached}")
        check(chrome.evaluate("document.getElementById('start-recent-wrap') === null") is True, "no recent folders on a fresh start")
        chrome.screenshot(DOCS / "start.png")

        chrome.evaluate("document.getElementById('start-file').click()")
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').naturalWidth === 1920", what="Select file opens viewer")
        check(chrome.evaluate("document.getElementById('header-title').textContent") == "landscape-1920x1080.png", "Select file opens one image in the viewer")
        check(chrome.evaluate("document.getElementById('btn-prev').disabled && document.getElementById('btn-next').disabled") is True, "a single picked file has no neighbours")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-grid').hidden === false && document.querySelectorAll('[data-testid=thumb]').length === 1", what="Esc to one-card library")
        check(True, "Select file lists the one image in the library")

        # Back on a fresh page: the drop zone shows a hint while a file is dragged over.
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page again")
        chrome.evaluate("window.dispatchEvent(Object.assign(new Event('dragenter', {bubbles: true, cancelable: true}), {dataTransfer: {types: ['Files'], items: []}}))")
        check(chrome.evaluate("document.getElementById('drop-hint').hidden") is False, "dragging a file over the page shows the drop hint")
        chrome.evaluate("window.dispatchEvent(Object.assign(new Event('dragleave', {bubbles: true}), {dataTransfer: {types: ['Files'], items: []}}))")
        check(chrome.evaluate("document.getElementById('drop-hint').hidden") is True, "leaving the page hides the hint")

        chrome.evaluate(DROP_JS + """
          (async () => {
            const dir = await window.__fillWallpapers();
            window.dispatchEvent(dropEvent('drop', [dir]));
          })()""")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {len(top) + 1}", what="folder dropped on start page")
        check(True, "dropping a folder on the start page opens it as the library")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors on the start page: {errors}")
    finally:
        chrome.close()


LAUNCH_SHIM = """
window.__errors = []; window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__consumer = null;
Object.defineProperty(window, 'launchQueue', { configurable: true, value: { setConsumer(cb) { window.__consumer = cb; } } });
"""


def run_launch(site, top):
    """The installed app receives files through launchQueue, as handles (never paths)."""
    chrome = Chromium(width=1920, height=1080)
    try:
        chrome.add_init_script(LAUNCH_SHIM + picker_shim(top, []))
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false && window.__consumer !== null", what="launch consumer registered")
        check(True, "the page registers a launchQueue consumer")
        # A launch without files leaves the start page where it is.
        chrome.evaluate("window.__consumer({ files: [] })")
        check(chrome.evaluate("document.getElementById('view-start').hidden") is False, "a launch without files keeps the start page")
        chrome.evaluate(
            "(async () => { const dir = await window.__fillWallpapers();"
            " await window.__consumer({ files: [await dir.getFileHandle('landscape-1920x1080.png')] }); })()"
        )
        chrome.wait_for("document.getElementById('view-viewer').hidden === false && document.getElementById('viewer-img').naturalWidth === 1920", what="launch file opens")
        check(True, "a file handed over by launchQueue opens straight into the viewer")
        press(chrome, "w", "KeyW", 87)
        chrome.wait_for("document.getElementById('view-wallpaper').hidden === false", what="wallpaper from launch file")
        cmd = chrome.evaluate("document.getElementById('cmd-shell').textContent")
        check('"$HOME/Pictures/landscape-1920x1080.png"' in cmd, f"a launched file has no path, so it uses the assumed path: {cmd}")
        note = chrome.evaluate("document.getElementById('cmd-note').textContent")
        check("Assumed path" in note, "the note says the path is assumed")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.getElementById('view-viewer').hidden === false", what="back to viewer")
        press(chrome, "Escape", "Escape", 27)
        chrome.wait_for("document.querySelectorAll('[data-testid=thumb]').length === 1", what="launch files in the grid")
        check(True, "the launched file is also listed in the grid")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors on the launch path: {errors}")
    finally:
        chrome.close()


def run_fallbacks(site, top, sub):
    """The folder fallback (a real webkitdirectory input) and a dropped folder entry."""
    chrome = Chromium(width=1920, height=1080)
    try:
        chrome.add_init_script(picker_shim(top, sub))
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page")
        check(chrome.evaluate("!!document.getElementById('start-choose') && document.getElementById('input-folder').webkitdirectory === true"), "the start page offers a folder input")

        # Choose folder…: the browser's own file input, given the real test folder.
        doc = chrome.call("DOM.getDocument", {"depth": 1})["root"]["nodeId"]
        node = chrome.call("DOM.querySelector", {"nodeId": doc, "selector": "#input-folder"})["nodeId"]
        chrome.call("DOM.setFileInputFiles", {"nodeId": node, "files": [str(TESTDATA)]})
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {len(top)}", what="input folder listing")
        check(True, "Choose folder… lists the folder's top-level images")
        check(chrome.evaluate("document.getElementById('recursive-wrap').hidden") is False, "the Subfolders toggle is offered for the folder")
        chrome.evaluate("document.getElementById('chk-recursive').click()")
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {len(top) + len(sub)}", what="input folder subfolders")
        check(True, "Subfolders reveals nested images in a chosen folder")
        chrome.evaluate("document.getElementById('chk-recursive').click()")
        chrome.wait_for("document.getElementById('header-title').textContent === 'testdata'", what="folder name")
        check(True, "the chosen folder is named in the header")
        chrome.wait_for("document.querySelectorAll('[data-testid=thumb] canvas:not([hidden])').length >= 1", what="thumbnails from the input folder")
        check(True, "thumbnails load for the chosen folder")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors in the folder fallback: {errors}")
    finally:
        chrome.close()

    # A dropped folder given as a directory entry (webkitGetAsEntry), read without the picker.
    chrome = Chromium(width=1920, height=1080)
    try:
        chrome.add_init_script(picker_shim(top, sub) + ENTRY_JS)
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page again")
        chrome.evaluate(
            """(async () => {
              const dir = await window.__fillWallpapers();
              const entry = await window.__toEntry(dir);
              const ev = new Event('drop', { bubbles: true, cancelable: true });
              ev.dataTransfer = { types: ['Files'], files: [], items: [{ kind: 'file', webkitGetAsEntry: () => entry }] };
              window.dispatchEvent(ev);
            })()"""
        )
        chrome.wait_for(f"document.querySelectorAll('[data-testid=thumb]').length === {len(top) + 1}", what="dropped folder entry")
        check(chrome.evaluate("document.getElementById('header-title').textContent") == "Wallpapers", "a dropped folder entry opens as the library")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors on the dropped entry path: {errors}")
    finally:
        chrome.close()


ENTRY_JS = """
window.__toEntry = async function toEntry(h) {
  if (h.kind === 'file') {
    return { isFile: true, isDirectory: false, name: h.name, file: (ok, err) => h.getFile().then(ok, err) };
  }
  const kids = [];
  for await (const c of h.values()) kids.push(await window.__toEntry(c));
  return {
    isFile: false, isDirectory: true, name: h.name,
    createReader: () => { let served = false; return { readEntries: (ok) => { const batch = served ? [] : kids; served = true; setTimeout(() => ok(batch), 0); } }; },
  };
};
"""


def run_tiff(folder: Path):
    """TIFFs, which Chromium cannot decode: thumbnails, progressive zoom and the wallpaper view."""
    write_tiff(folder / "strips.tif", 3000, 2000)
    write_tiff(folder / "tiled-pyramid.tif", 4096, 3072, tile=256, deflate=True, levels=4)
    write_tiff(folder / "deep16.tiff", 640, 480, bits=16, deflate=True)
    subprocess.run(["tiffcp", "-c", "lzw", str(folder / "strips.tif"), str(folder / "lzw.tif")], check=True)
    chrome = Chromium(width=1200, height=800)
    try:
        chrome.add_init_script("window.__errors = []; window.addEventListener('error', (e) => window.__errors.push(String(e.message)));")
        site = Site()
        chrome.navigate(site.url)
        chrome.wait_for("document.getElementById('view-start').hidden === false", what="start page")
        doc = chrome.call("DOM.getDocument", {"depth": 1})["root"]["nodeId"]
        node = chrome.call("DOM.querySelector", {"nodeId": doc, "selector": "#input-folder"})["nodeId"]
        chrome.call("DOM.setFileInputFiles", {"nodeId": node, "files": [str(folder)]})
        chrome.wait_for("document.querySelectorAll('[data-testid=thumb] canvas:not([hidden])').length === 4", what="TIFF thumbnails")
        check(True, "strip, LZW, tiled pyramid and 16-bit TIFFs get thumbnails")

        # The colour of the finest layer at a point of the image, in image pixels.
        sample = """((ix, iy) => { const img = document.querySelector('[data-testid=tiff-base]').getBoundingClientRect();
          const z = img.width / %d; const sx = img.left + ix * z, sy = img.top + iy * z;
          const layers = [...document.querySelectorAll('#viewer-tiff canvas')].reverse();
          for (const c of layers) { const r = c.getBoundingClientRect();
            if (sx < r.left || sx >= r.right || sy < r.top || sy >= r.bottom) continue;
            return [...c.getContext('2d').getImageData((sx - r.left) * c.width / r.width, (sy - r.top) * c.height / r.height, 1, 1).data]; } })(%d, %d)"""
        for name, width, height in (("strips.tif", 3000, 2000), ("lzw.tif", 3000, 2000), ("tiled-pyramid.tif", 4096, 3072), ("deep16.tiff", 640, 480)):
            chrome.evaluate(f"[...document.querySelectorAll('[data-testid=thumb]')].find(c => c.title === '{name}').click()")
            chrome.wait_for(f"document.getElementById('header-title').textContent === '{name}' && document.getElementById('viewer-tiff')?.dataset.ready === '0'", what=f"{name} reduced copy")
            px = chrome.evaluate(sample % (width, width * 3 // 4, height // 4))
            check(abs(px[0] - 191) < 8 and abs(px[1] - 63) < 8, f"{name}: the reduced copy has the picture's colours {px}")
            if width > 1000:
                chrome.evaluate("(() => { const z = document.getElementById('zoom-input'); z.value = '100'; z.dispatchEvent(new Event('change')); })()")
                chrome.wait_for("Number(document.getElementById('viewer-tiff').dataset.ready) > 0", what=f"{name} sharp region")
                line = width // 2 // 8 * 8
                on, off = chrome.evaluate(sample % (width, line, height // 2)), chrome.evaluate(sample % (width, line + 3, height // 2))
                check(on[2] > 230 and off[2] < 70, f"{name}: zoomed to 100% the one-pixel lines are sharp ({on[2]} on, {off[2]} off)")
                decoded = chrome.evaluate("[...document.querySelectorAll('[data-testid=tiff-detail]')].pop().width")
                check(decoded < width * 0.75, f"{name}: only the visible region is decoded ({decoded}px of {width})")
            chrome.evaluate("document.getElementById('btn-to-grid').click()")
            chrome.wait_for("document.getElementById('view-grid').hidden === false", what="grid")

        chrome.evaluate("[...document.querySelectorAll('[data-testid=thumb]')].find(c => c.title === 'strips.tif').click()")
        chrome.wait_for("document.getElementById('viewer-tiff')?.dataset.ready", what="viewer")
        press(chrome, "w", "KeyW", 87)
        chrome.wait_for("document.getElementById('meta-bar').textContent.includes('3000×2000')", what="TIFF wallpaper view")
        check(True, "the wallpaper view shows the TIFF's full size")
        errors = chrome.evaluate("window.__errors")
        check(not errors, f"no page errors with TIFFs: {errors}")
        site.close()
    finally:
        chrome.close()


def main() -> int:
    if not (TESTDATA / "landscape-1920x1080.png").exists():
        subprocess.run([sys.executable, str(ROOT / "scripts" / "make_testdata.py"), str(TESTDATA)], check=True)
    top = files_in(TESTDATA)
    sub = files_in(TESTDATA / "subfolder")
    site = Site(static={"/_testdata/": str(TESTDATA)})
    try:
        run_library(site, top, sub)
        run_start_page(site, top)
        run_launch(site, top)
        run_fallbacks(site, top, sub)
        with tempfile.TemporaryDirectory() as tiffs:
            run_tiff(Path(tiffs))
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
