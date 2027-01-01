#!/usr/bin/env python3
"""End-to-end tests for md-pdf in headless Chromium (`make test`). Pure Python stdlib.

The browser loads the viewer from a local test server. PDF and folder drops use
real browser handles. The tests supply permission answers and implement writes
through the test server because Chromium's permission prompts are unavailable in
headless mode. Daemon launch grants are covered separately in viewers/test_launch.py.
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tests"))
from cdp import Cdp, free_port  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
CHROMIUM = os.environ.get("CHROMIUM", "/usr/bin/chromium")
PORT = 0
BIG_MB = int(os.environ.get("MD_PDF_BIG_MB", "200"))

PERM_STUB = """
(() => {
  window.__mdTestPerm = 'granted';
  const P = FileSystemFileHandle.prototype;
  P.queryPermission = async function () { return window.__mdTestPerm === 'denied' ? 'denied' : 'granted'; };
  P.requestPermission = async function () { return window.__mdTestPerm; };
  // Headless Chromium never answers the write prompt behind createWritable(), so the last
  // step (bytes to disk) is done by the test server. Everything before it is the app's own.
  P.createWritable = async function () {
    const name = this.name;
    const parts = [];
    return {
      async write(chunk) { parts.push(chunk); },
      async close() {
        const r = await fetch('/__write?name=' + encodeURIComponent(name), { method: 'POST', body: new Blob(parts) });
        if (!r.ok) throw new Error('test write failed: ' + r.status);
      },
      async abort() {},
    };
  };
})();
"""

results = []
TARGETS = {}  # file name -> path on disk, for the faked write


def check(name, ok, detail=""):
    results.append((name, bool(ok)))
    print(("PASS " if ok else "FAIL ") + name + (f"  [{detail}]" if detail else ""), flush=True)
    return bool(ok)


def wait_for(fn, timeout=60.0, interval=0.2):
    end = time.time() + timeout
    value = None
    while time.time() < end:
        value = fn()
        if value:
            return value
        time.sleep(interval)
    return value


# ---------------------------------------------------------------------------
# PDF fixtures
# ---------------------------------------------------------------------------


def write_pdf(path, pages=2, big_bytes=0, with_image=False, link=None):
    """A small valid PDF with selectable text. With big_bytes, an unreferenced stream of that many
    zero bytes is added, so the file is big but the document is still valid."""
    path.parent.mkdir(parents=True, exist_ok=True)
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b""]
    objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")  # object 3
    if with_image:
        objs.append(b"<< /Type /XObject /Subtype /Image /Width 2 /Height 1 "
                    b"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 6 >>\n"
                    b"stream\n\xff\x00\x00\x00\xff\x00\nendstream")
    if link:
        objs.append(f"<< /Type /Annot /Subtype /Link /Rect [72 695 285 719] "
                    f"/A << /S /URI /URI ({link}) >> >>".encode())
        link_object = len(objs)
    kids = []
    for i in range(pages):
        text = f"Page {i + 1}: md-pdf test document (text for selection and annotation)."
        stream = f"BT /F1 14 Tf 72 700 Td ({text}) Tj ET\n".encode("latin-1")
        image_resources = ""
        if with_image and i == 1:
            stream += b"q 100 0 0 50 72 600 cm /Im0 Do Q\n"
            image_resources = "/XObject << /Im0 4 0 R >>"
        objs.append(f"<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"endstream")
        content = len(objs)
        annotations = f"/Annots [{link_object} 0 R]" if link and i == 1 else ""
        objs.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
            f"/Resources << /Font << /F1 3 0 R >> {image_resources} >> "
            f"/Contents {content} 0 R {annotations} >>".encode()
        )
        kids.append(len(objs))
    objs[1] = f"<< /Type /Pages /Kids [{' '.join(f'{k} 0 R' for k in kids)}] /Count {pages} >>".encode()
    big_index = None
    if big_bytes:
        objs.append(None)  # filled in below, written in chunks
        big_index = len(objs)
    with open(path, "wb") as f:
        f.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for i, body in enumerate(objs, start=1):
            offsets.append(f.tell())
            f.write(f"{i} 0 obj\n".encode())
            if i == big_index:
                f.write(f"<< /Length {big_bytes} >>\nstream\n".encode())
                chunk = bytes(1 << 20)
                left = big_bytes
                while left > 0:
                    n = min(left, len(chunk))
                    f.write(chunk[:n])
                    left -= n
                f.write(b"\nendstream")
            else:
                f.write(body)
            f.write(b"\nendobj\n")
        xref = f.tell()
        f.write(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
        for off in offsets:
            f.write(f"{off:010d} 00000 n \n".encode())
        f.write(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())


def write_script_pdf(path):
    """A form whose script fills field "out" when the document opens; "in" is for typing."""
    objects = [
        "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R] /DA (/Helv 12 Tf 0 g)"
        " /DR << /Font << /Helv 6 0 R >> >> >>"
        " /OpenAction << /S /JavaScript /JS (this.getField\\(\"out\"\\).value = \"ran\";) >> >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Annots [4 0 R 5 0 R] >>",
        "<< /Type /Annot /Subtype /Widget /FT /Tx /T (out) /F 4 /Rect [50 200 250 230] /DA (/Helv 12 Tf 0 g) /P 3 0 R >>",
        "<< /Type /Annot /Subtype /Widget /FT /Tx /T (in) /F 4 /Rect [50 100 250 130] /DA (/Helv 12 Tf 0 g) /P 3 0 R >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    data, offsets = b"%PDF-1.7\n", []
    for number, body in enumerate(objects, 1):
        offsets.append(len(data))
        data += f"{number} 0 obj\n{body}\nendobj\n".encode()
    xref = len(data)
    data += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    data += b"".join(f"{offset:010d} 00000 n \n".encode() for offset in offsets)
    data += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    Path(path).write_bytes(data)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# ---------------------------------------------------------------------------
# Browser, server and page helpers
# ---------------------------------------------------------------------------


class Browser:
    def __init__(self, profile, env):
        self.profile = profile
        # A DevToolsActivePort left by an earlier run would point at a dead port.
        (profile / "DevToolsActivePort").unlink(missing_ok=True)
        self.proc = subprocess.Popen(
            [CHROMIUM, f"--user-data-dir={profile}", "--headless=new", "--no-first-run",
             "--no-default-browser-check", "--remote-debugging-port=0", "--disable-gpu", "--window-size=1200,1000",
             f"http://localhost:{PORT}/"],
            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        port_file = profile / "DevToolsActivePort"
        port = wait_for(lambda: port_file.exists() and port_file.read_text().split("\n")[0] or None, 60)
        if not port:
            raise RuntimeError("Chromium did not expose DevTools")
        self.devtools_port = int(port)
        self.ws = None

    def page(self):
        def find():
            try:
                tabs = json.load(urllib.request.urlopen(f"http://127.0.0.1:{self.devtools_port}/json/list"))
            except OSError:
                return None
            return next((t for t in tabs if t["type"] == "page" and t["url"].startswith(f"http://localhost:{PORT}")), None)

        tab = wait_for(find, 60)
        if not tab:
            raise RuntimeError("no app page target")
        ws = Cdp(tab["webSocketDebuggerUrl"])
        ws.call("Runtime.enable")
        ws.call("Page.enable")
        ws.call("Page.addScriptToEvaluateOnNewDocument", {"source": PERM_STUB})
        # The page may already be loaded: the stub must also run in it now.
        def stubbed():
            try:
                ws.evaluate(PERM_STUB)
                return True
            except RuntimeError:  # the document is still being replaced
                return False

        if not wait_for(stubbed, 30):
            raise RuntimeError("could not install the test stubs in the page")
        self.ws = ws
        return ws

    def rss_kb(self):
        """Resident memory of every Chromium process that uses this profile."""
        total = 0
        for pid in os.listdir("/proc"):
            if not pid.isdigit():
                continue
            try:
                cmd = Path(f"/proc/{pid}/cmdline").read_bytes().decode(errors="replace")
                if str(self.profile) not in cmd:
                    continue
                for line in Path(f"/proc/{pid}/status").read_text().splitlines():
                    if line.startswith("VmRSS:"):
                        total += int(line.split()[1])
            except OSError:
                continue
        return total

    def close(self):
        if self.ws:
            self.ws.close()
        self.proc.terminate()
        try:
            self.proc.wait(15)
        except subprocess.TimeoutExpired:
            self.proc.kill()


class Server:
    """Serves the viewer and receives writes from the test shim."""

    def __init__(self):
        class Quiet(SimpleHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                # The faked createWritable() above: replace the dropped file with the posted bytes.
                url = urllib.parse.urlparse(self.path)
                name = urllib.parse.parse_qs(url.query).get("name", [""])[0]
                target = TARGETS.get(name)
                body = self.rfile.read(int(self.headers["Content-Length"]))
                if url.path == "/__write" and target:
                    target.write_bytes(body)
                self.send_response(204 if url.path == "/__write" and target else 404)
                self.end_headers()

        self.httpd = ThreadingHTTPServer(("127.0.0.1", PORT), partial(Quiet, directory=str(DIST)))
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()


def drop(ws, paths):
    """Drops files or folders on the page. The page gets real File System Access handles."""
    for p in map(Path, paths):
        for f in (p.rglob("*") if p.is_dir() else [p]):
            TARGETS[f.name] = f.resolve()
    data = {"items": [], "files": [str(p) for p in paths], "dragOperationsMask": 1}
    for kind in ("dragEnter", "dragOver", "drop"):
        ws.call("Input.dispatchDragEvent", {"type": kind, "x": 300, "y": 300, "data": data, "modifiers": 0})


def doc_name(ws):
    return ws.evaluate("(() => { const s = window.__mdPdf.state; return s.app && s.app.pdfDocument && s.name ? s.name : ''; })()")


def open_by_drop(ws, path):
    drop(ws, [path])
    return wait_for(lambda: doc_name(ws) == Path(path).name, 90)


def start_page_visible(ws):
    return ws.evaluate("(() => { const el = document.getElementById('mdpdf-open-screen'); return !!el; })()")


def add_ink(ws, x0=150, y0=400):
    if not wait_for(lambda: ws.evaluate("!!document.getElementById('viewer-tools')"), 10):
        return False
    ws.evaluate("document.querySelector('#viewer-tools[aria-expanded=false]')?.click(); true")
    if not wait_for(lambda: ws.evaluate("document.getElementById('mdpdf-editorInkButton')?.offsetWidth > 0"), 5):
        return False
    ws.evaluate("document.getElementById('mdpdf-editorInkButton').click(); 1")
    time.sleep(0.3)
    ws.call("Input.dispatchMouseEvent", {"type": "mousePressed", "x": x0, "y": y0, "button": "left", "clickCount": 1, "buttons": 1})
    for i in range(1, 12):
        ws.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x0 + i * 6, "y": y0 + (i % 2) * 10, "button": "left", "buttons": 1})
    ws.call("Input.dispatchMouseEvent", {"type": "mouseReleased", "x": x0 + 66, "y": y0, "button": "left", "clickCount": 1, "buttons": 0})
    ws.evaluate("PDFViewerApplication.pdfViewer._layerProperties.annotationEditorUIManager.endCurrentEditing(); 1")
    return wait_for(lambda: ws.evaluate("PDFViewerApplication.pdfDocument.annotationStorage.size") > 0, 10)


def press_ctrl_s(ws):
    for kind in ("keyDown", "keyUp"):
        ws.call("Input.dispatchKeyEvent", {"type": kind, "key": "s", "code": "KeyS", "windowsVirtualKeyCode": 83, "modifiers": 2})


def toast(ws):
    return ws.evaluate("(() => { const t = document.getElementById('mdpdf-toast'); return t ? t.textContent : ''; })()") or ""


def modal_title(ws):
    return ws.evaluate("(() => { const h = document.querySelector('[role=alertdialog] h1'); return h ? h.textContent : ''; })()") or ""


def click_modal(ws, label):
    return ws.evaluate(
        "(() => { const b = [...document.querySelectorAll('[role=alertdialog] button')]"
        f".find(x => x.textContent.startsWith({json.dumps(label)})); if (!b) return false; b.click(); return true; }})()"
    )


def has_saved_ink(path):
    data = Path(path).read_bytes()
    return b"/Annots" in data and b"/Ink" in data


def ink_count(ws):
    return ws.evaluate(
        "PDFViewerApplication.pdfDocument.getPage(1).then(p => p.getAnnotations())"
        ".then(a => a.filter(x => x.subtype === 'Ink').length)"
    ) or 0


DIALOGS = []


def reload(ws):
    """Reloads the page, accepting the beforeunload dialog that a page with unsaved changes raises
    (recorded in DIALOGS). The dialog is answered on the connection that asked for the reload."""
    reload_id = ws.send("Page.reload", {"ignoreCache": True})
    while True:
        msg = ws.read()
        if msg.get("method") == "Page.javascriptDialogOpening":
            DIALOGS.append(msg["params"]["type"])
            ws.send("Page.handleJavaScriptDialog", {"accept": True})
        elif msg.get("id") == reload_id:
            break
    # Events sent before the reply were read above; a dialog can also arrive after it.
    ws.sock.settimeout(1)
    try:
        while True:
            msg = ws.read()
            if msg.get("method") == "Page.javascriptDialogOpening":
                DIALOGS.append(msg["params"]["type"])
                ws.send("Page.handleJavaScriptDialog", {"accept": True})
    except TimeoutError:
        pass
    finally:
        ws.sock.settimeout(60)
    return wait_for(lambda: ws.evaluate("!!(window.__mdPdf && window.__mdPdf.state.app)") is True, 60)


def set_input_files(ws, selector, paths):
    doc = ws.call("DOM.getDocument", {"depth": -1})
    node = ws.call("DOM.querySelector", {"nodeId": doc["root"]["nodeId"], "selector": selector})["nodeId"]
    if not node:
        return False
    ws.call("DOM.setFileInputFiles", {"nodeId": node, "files": [str(p) for p in paths]})
    return True


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------


def test_start_page(ws):
    shown = wait_for(lambda: start_page_visible(ws), 15)
    check("no file given: start page shows", shown)
    check("start page offers Open file, Open folder, Browse folder (read-only) and drop", ws.evaluate(
        "!!document.getElementById('mdpdf-choose-btn') && !!document.getElementById('mdpdf-folder-btn') "
        "&& !!document.getElementById('mdpdf-browse-btn') && !!document.getElementById('mdpdf-dir-input') "
        "&& document.body.innerText.includes('drop a PDF or a folder')"))


def test_early_drop(env, tmp):
    """A drop right after the app boots, before the open screen exists. It used to land on pdf.js's
    own drop handler, which opened the file without a handle: no name, and Save went to Save As."""
    sample = tmp / "early" / "early drop.pdf"
    write_pdf(sample)
    b = Browser(tmp / "browser", env)
    try:
        ws = b.page()
        wait_for(lambda: ws.evaluate("!!(window.__mdPdf && window.__mdPdf.state.app)") is True, 60)
        open_by_drop(ws, sample)
        check("a drop right after start opens the file with its name", doc_name(ws) == "early drop.pdf",
              repr(doc_name(ws)))
        check("the early-drop file keeps its handle (window title shows the name)",
              ws.evaluate("document.title") == "early drop.pdf", ws.evaluate("document.title"))
        time.sleep(1)  # let the editor layer come up before drawing
        inked = add_ink(ws, 150, 400)
        press_ctrl_s(ws)
        check("Ctrl+S saves the early-drop file in place", wait_for(lambda: has_saved_ink(sample), 60),
              f"inked={inked} toast={toast(ws)!r} dialog={modal_title(ws)!r}")
    finally:
        b.close()


def test_drop_save_reopen(ws, sample):
    check("drop of a file opens it (real handle, name shown)", open_by_drop(ws, sample))
    check("Save is enabled once a file is open", ws.evaluate(
        "!document.getElementById('downloadButton').disabled && !document.getElementById('secondaryDownload').disabled"))
    check("start page is hidden while a document is open", not start_page_visible(ws))
    check("reader fills the window with two floating controls", wait_for(lambda: ws.evaluate("""
        !!document.getElementById('viewer-tools') && !document.getElementById('toolbarContainer').offsetHeight &&
        document.getElementById('viewerContainer').getBoundingClientRect().top === 0 &&
        [...document.querySelectorAll('#mdpdf-ui header button')].filter(b => b.offsetWidth).length === 2
    """), 5))
    ws.evaluate("document.getElementById('viewer-tools').click(); true")
    check("Radix tools fit above the page without a second toolbar", wait_for(lambda: ws.evaluate("""
        document.getElementById('mdpdf-next')?.offsetWidth > 0 &&
        document.documentElement.scrollWidth === innerWidth &&
        getComputedStyle(document.getElementById('toolbarViewer')).visibility === 'hidden' &&
        document.getElementById('mdpdf-actions').getBoundingClientRect().bottom ===
          document.getElementById('viewerContainer').getBoundingClientRect().top
    """), 5))
    ws.evaluate("document.getElementById('mdpdf-next').click(); true")
    check("the page field follows navigation", wait_for(lambda: ws.evaluate(
        "document.getElementById('mdpdf-page').value === '2'"), 5))
    ws.evaluate("document.getElementById('mdpdf-previous').click(); true")
    wait_for(lambda: ws.evaluate("document.getElementById('mdpdf-page').value === '1'"), 5)
    os.chmod(sample, 0o640)
    check("annotation is added in the editor", add_ink(ws))
    ws.evaluate("document.getElementById('viewer-tools').click(); true")
    check("returning to reader mode exits ink and keeps unsaved changes", wait_for(lambda: ws.evaluate("""
        PDFViewerApplication.pdfViewer.annotationEditorMode === 0 && window.__mdPdf.state.dirty &&
        !document.getElementById('toolbarContainer').offsetHeight
    """), 5))
    press_ctrl_s(ws)
    check("Ctrl+S writes /Annots and /Ink to the file on disk", wait_for(lambda: has_saved_ink(sample), 60))
    check("the file keeps its mode (0640)", (os.stat(sample).st_mode & 0o777) == 0o640, oct(os.stat(sample).st_mode & 0o777))
    check("toast says the file was saved", wait_for(lambda: "Saved" in toast(ws), 10) and True, toast(ws))
    reload(ws)
    check("file survives reopening: the ink annotation is still there",
          open_by_drop(ws, sample) and (wait_for(lambda: ink_count(ws), 30) or 0) >= 1, f"ink={ink_count(ws)}")


def test_scripts(ws, tmp):
    print("scripts in PDFs", flush=True)
    path = tmp / "script.pdf"
    write_script_pdf(path)
    check("a PDF with a script opens", open_by_drop(ws, path))
    value = "document.querySelector('.textWidgetAnnotation input[name=out]')?.value"
    check("the PDF's script fills its field", wait_for(lambda: ws.evaluate(value) == "ran", 15), ws.evaluate(value))
    check("a script's change is not unsaved work", ws.evaluate("window.__mdPdf.state.dirty") is False)
    ws.evaluate("(() => { const i = document.querySelector('.textWidgetAnnotation input[name=in]'); i.focus();"
                " i.value = 'typed'; i.dispatchEvent(new Event('input', { bubbles: true })); return 1; })()")
    check("typing in the form is unsaved work", wait_for(lambda: ws.evaluate("window.__mdPdf.state.dirty") is True, 5))
    ws.evaluate("PDFViewerApplication.pdfDocument.annotationStorage.resetModified(); 1")
    missing = ws.evaluate(
        "Promise.all(['cMapUrl', 'iccUrl', 'standardFontDataUrl', 'wasmUrl'].map(async (name) => {"
        " const file = { cMapUrl: '78-H.bcmap', iccUrl: 'CGATS001Compat-v2-micro.icc',"
        " standardFontDataUrl: 'FoxitFixed.pfb', wasmUrl: 'quickjs-eval.wasm' }[name];"
        " return (await fetch(PDFViewerApplicationOptions.get(name) + file)).ok ? '' : name; })).then((r) => r.join(' ').trim())")
    check("pdf.js finds its fonts, character maps, colour profiles and WebAssembly", missing == "", missing)


def test_close(ws, sample):
    button = "document.getElementById('mdpdf-close-btn')"
    reload(ws)
    open_by_drop(ws, sample)
    check("Close button is visible while a document is open", ws.evaluate(f"{button}.getBoundingClientRect().width > 0"))
    before = sha(sample)
    add_ink(ws)
    check("the new ink marks the document unsaved", wait_for(lambda: ws.evaluate("window.__mdPdf.state.dirty"), 10))
    ws.evaluate(f"{button}.click(); 1")
    check("Close with unsaved changes asks first", wait_for(lambda: "Discard" in (modal_title(ws) or ""), 10))
    click_modal(ws, "Discard changes")
    check("Close returns to the start page", wait_for(lambda: start_page_visible(ws), 10))
    check("discarded changes are not written", sha(sample) == before)
    check("the document can be opened again", open_by_drop(ws, sample) and not start_page_visible(ws))


def test_external_link(ws, tmp):
    sample = tmp / "links.pdf"
    target = f"http://127.0.0.1:{PORT}/icon.svg"
    write_pdf(sample, link=target)
    reload(ws)
    if not check("PDF with a web link opens", open_by_drop(ws, sample)):
        return
    add_ink(ws, 150, 420)
    ws.evaluate("""
        document.getElementById('mdpdf-editorInkButton').click();
        PDFViewerApplication.pdfViewer.currentPageNumber = 2;
        true;
    """)
    link_selector = f"document.querySelector('a[href={json.dumps(target)}]')"
    position = wait_for(lambda: ws.evaluate(f"""
        (() => {{
          const link = {link_selector};
          if (!link) return null;
          link.scrollIntoView({{ block: 'center' }});
          const rect = link.getBoundingClientRect();
          return {{ x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 }};
        }})()
    """), 15)
    if not check("linked page renders a clickable web link", position):
        return
    ws.evaluate("window.originalPdf = PDFViewerApplication.pdfDocument; true")
    for event in ("mousePressed", "mouseReleased"):
        ws.call("Input.dispatchMouseEvent", {"type": event, **position, "button": "left", "clickCount": 1})
    shown = wait_for(lambda: ws.evaluate(f"""
        document.querySelector('dialog[open] iframe')?.src === {json.dumps(target)}
    """), 10)
    if check("web link opens inside the PDF window", shown):
        ws.evaluate("document.getElementById('mdpdf-link-close').click(); true")
        check("closing the linked page leaves the PDF on page 2 with unsaved edits",
              wait_for(lambda: ws.evaluate("""
                  !document.querySelector('dialog iframe, #mdpdf-open-screen') &&
                  PDFViewerApplication.pdfDocument === window.originalPdf &&
                  PDFViewerApplication.pdfViewer.currentPageNumber === 2 && window.__mdPdf.state.dirty
              """), 5))


def test_exports(ws, tmp):
    sample = tmp / "exports.pdf"
    write_pdf(sample, pages=3, with_image=True)
    reload(ws)
    if not check("export fixture opens", open_by_drop(ws, sample)):
        return
    add_ink(ws, 150, 420)
    ws.evaluate("""
        PDFViewerApplication.pdfViewer.currentPageNumber = 2;
        document.getElementById('mdpdf-export').click();
        true;
    """)
    current = wait_for(lambda: ws.evaluate("""
        (() => {
          const button = document.getElementById('mdpdf-export-current');
          if (!button?.draggable) return null;
          const data = new DataTransfer();
          button.dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: data }));
          return data.getData('DownloadURL');
        })()
    """), 15)
    check("current page is draggable as a PDF", (current or "").startswith(
        "application/pdf:exports-page-2.pdf:blob:"), current or "")

    folder = tmp / "downloads"
    folder.mkdir()
    ws.call("Page.setDownloadBehavior", {"behavior": "allow", "downloadPath": str(folder)})
    ws.evaluate("""
        (() => {
          const input = document.getElementById('mdpdf-export-range');
          input.value = '1, 3';
          input.dispatchEvent(new Event('input', { bubbles: true }));
          return true;
        })()
    """)
    ws.evaluate("document.querySelector('#mdpdf-export-range').form.requestSubmit(); true")
    selected = folder / "exports-selected-pages.pdf"
    check("exporting a selection downloads a separate PDF", wait_for(selected.exists, 15))
    if selected.exists():
        data = json.dumps(list(selected.read_bytes()))
        pages = ws.evaluate(f"""
            import('/build/pdf.mjs').then(async (module) => {{
              const task = module.getDocument({{ data: new Uint8Array({data}) }});
              const pdf = await task.promise;
              try {{
                return await Promise.all(Array.from({{ length: pdf.numPages }}, async (_, i) => {{
                  const page = await pdf.getPage(i + 1);
                  const text = await page.getTextContent();
                  const annotations = await page.getAnnotations();
                  return [text.items[0].str.slice(0, 6), annotations.some(a => a.subtype === 'Ink')];
                }}));
              }} finally {{
                await task.destroy();
              }}
            }})
        """)
        check("selected PDF contains pages 1 and 3 with the ink on page 1",
              pages == [["Page 1", True], ["Page 3", False]], repr(pages))
    check("exporting keeps the original marked as unsaved", ws.evaluate("window.__mdPdf.state.dirty"))
    ws.evaluate("document.getElementById('mdpdf-export-page-png').click(); true")
    page_png = wait_for(lambda: ws.evaluate("""
        (() => {
          const link = document.querySelector('a[download="exports-page-2.png"]');
          if (!link) return null;
          const data = new DataTransfer();
          link.dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: data }));
          return [...data.files].map(file => [file.name, file.type]);
        })()
    """), 15)
    check("a rendered page can be dragged as PNG file data",
          page_png == [["exports-page-2.png", "image/png"]], repr(page_png))
    ws.evaluate("""
        document.getElementById('mdpdf-export-images').click();
        true;
    """)
    image = wait_for(lambda: ws.evaluate("""
        (() => {
          const link = document.querySelector('a[download="exports-page-2-image-1.png"]');
          if (!link) return null;
          const data = new DataTransfer();
          link.dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: data }));
          return data.getData('DownloadURL');
        })()
    """), 15)
    check("embedded image is draggable as a PNG",
          (image or "").startswith("image/png:exports-page-2-image-1.png:blob:"), image or "")
    if image:
        ws.evaluate("document.querySelector('a[download=\"exports-page-2-image-1.png\"]').click(); true")
        png = folder / "exports-page-2-image-1.png"
        check("image download contains the native 2 × 1 pixels",
              wait_for(png.exists, 15) and png.read_bytes()[16:24] == bytes.fromhex("0000000200000001"))


def test_changed_on_disk(ws, sample):
    reload(ws)
    check("reopen for the changed-on-disk test", open_by_drop(ws, sample))
    add_ink(ws, 150, 430)
    with open(sample, "ab") as f:
        f.write(b"\n% changed by another program\n")
    external = sha(sample)
    press_ctrl_s(ws)
    check("save of a file changed on disk shows the conflict dialog",
          wait_for(lambda: modal_title(ws) == "File changed on disk", 20))
    click_modal(ws, "Cancel")
    time.sleep(1)
    check("Cancel leaves the other program's version untouched", sha(sample) == external)
    press_ctrl_s(ws)
    wait_for(lambda: modal_title(ws) == "File changed on disk", 20)
    click_modal(ws, "Overwrite anyway")
    check("Overwrite anyway writes the annotations", wait_for(lambda: has_saved_ink(sample), 60))


def test_denied_permission(ws, sample):
    reload(ws)
    check("reopen for the denied-permission test", open_by_drop(ws, sample))
    add_ink(ws, 150, 460)
    before = sha(sample)
    ws.evaluate("window.__mdTestPerm = 'denied'; 1")
    press_ctrl_s(ws)
    time.sleep(3)
    check("a denied write permission saves nothing and says so",
          sha(sample) == before and "permission" in toast(ws).lower(), toast(ws))
    ws.evaluate("window.__mdTestPerm = 'granted'; 1")
    # The save failed, so the document still has unsaved changes: closing or reloading asks first.
    asked = len(DIALOGS)
    reload(ws)
    check("a page with unsaved changes asks before it is reloaded or closed", len(DIALOGS) > asked)


def test_symlink(ws, tmp):
    """Chromium cannot open a file through a symbolic link (the launcher resolves real paths for
    that reason). A dropped link must say so and leave both the link and its target alone."""
    real = tmp / "symlink-target" / "linked.pdf"
    write_pdf(real)
    link = tmp / "symlink-link.pdf"
    link.symlink_to(real)
    before = sha(real)
    reload(ws)
    drop(ws, [link])
    body = lambda: ws.evaluate("document.body.innerText")
    check("a dropped symlink is refused with an explanation",
          wait_for(lambda: "symbolic link" in body(), 30), body()[:200])
    check("the link and its target are untouched", link.is_symlink() and sha(real) == before)


def test_spaces_and_quotes(ws, tmp):
    p = tmp / "spaces dir" / "sp ace's \"q\".pdf"
    write_pdf(p)
    reload(ws)
    check("drop of a path with spaces, quotes and an apostrophe opens it", open_by_drop(ws, p))
    add_ink(ws, 150, 520)
    press_ctrl_s(ws)
    check("saves a path with spaces, quotes and an apostrophe", wait_for(lambda: has_saved_ink(p), 60))


def test_folder(ws, tmp):
    folder = tmp / "folder with spaces"
    write_pdf(folder / "b second.pdf")
    write_pdf(folder / "a first.pdf")
    (folder / "notes.txt").write_text("not a pdf")
    reload(ws)
    drop(ws, [folder])
    shown = wait_for(lambda: ws.evaluate(
        "(() => { const p = document.getElementById('mdpdf-folder-panel'); return !!p; })()"), 30)
    check("drop of a folder shows its folder panel", shown)
    names = ws.evaluate("[...document.querySelectorAll('#mdpdf-folder-list button')].map(b => b.textContent)")
    check("folder list has only the PDFs, sorted", names == ["a first.pdf", "b second.pdf"], repr(names))
    ws.evaluate("[...document.querySelectorAll('#mdpdf-folder-list button')].find(b => b.textContent === 'b second.pdf').click(); 1")
    check("clicking a PDF in the folder list opens it", wait_for(lambda: doc_name(ws) == "b second.pdf", 60))
    add_ink(ws, 150, 550)
    press_ctrl_s(ws)
    check("a file opened from a folder still saves in place",
          wait_for(lambda: has_saved_ink(folder / "b second.pdf"), 60))
    drop(ws, [folder])
    wait_for(lambda: start_page_visible(ws), 10)
    ws.evaluate("document.getElementById('mdpdf-back-btn').click(); 1")
    check("Back from a folder while a document is open returns to the document",
          wait_for(lambda: not start_page_visible(ws), 10))


def test_browse_folder(ws, tmp):
    """The read-only folder button: its file input gets the folder, and its PDFs open read-only."""
    folder = tmp / "browse dir"
    write_pdf(folder / "only.pdf")
    (folder / "sub").mkdir()
    write_pdf(folder / "sub" / "nested.pdf")
    before = sha(folder / "only.pdf")
    reload(ws)
    wait_for(lambda: start_page_visible(ws), 15)
    check("Browse folder: the folder's files are given to the page's file input",
          set_input_files(ws, "#mdpdf-dir-input", [folder]))
    shown = wait_for(lambda: ws.evaluate(
        "(() => { const p = document.getElementById('mdpdf-folder-panel'); return !!p; })()"), 30)
    names = ws.evaluate("[...document.querySelectorAll('#mdpdf-folder-list button')].map(b => b.textContent)") or []
    check("Browse folder lists the top-level PDFs only", bool(shown) and names == ["only.pdf"], repr(names))
    ws.evaluate("document.querySelector('#mdpdf-folder-list button').click(); 1")
    check("a browsed PDF opens", wait_for(lambda: doc_name(ws) == "only.pdf", 60))
    add_ink(ws, 150, 620)
    press_ctrl_s(ws)
    time.sleep(3)
    check("a browsed PDF is read-only: Ctrl+S does not write it in place (Save As is the way out)",
          sha(folder / "only.pdf") == before)


def test_big_pdf(ws, tmp, browser):
    big = tmp / "big" / f"big-{BIG_MB}mb.pdf"
    t0 = time.time()
    write_pdf(big, pages=2, big_bytes=BIG_MB * 1024 * 1024)
    print(f"  wrote {big.stat().st_size / 1e6:.0f} MB fixture in {time.time() - t0:.1f}s", flush=True)
    reload(ws)
    t0 = time.time()
    check(f"{BIG_MB} MB PDF opens by drop", open_by_drop(ws, big), f"{time.time() - t0:.1f}s")
    add_ink(ws, 150, 580)
    peak = [0]
    stop = threading.Event()

    def sample_rss():
        while not stop.is_set():
            peak[0] = max(peak[0], browser.rss_kb())
            time.sleep(0.5)

    sampler = threading.Thread(target=sample_rss, daemon=True)
    sampler.start()
    t0 = time.time()
    press_ctrl_s(ws)
    ok = wait_for(lambda: has_saved_ink(big), 600, 0.5)
    dur = time.time() - t0
    stop.set()
    sampler.join(2)
    check(f"{BIG_MB} MB PDF saves in place", ok, f"{dur:.1f}s")
    print(f"  peak Chromium RSS during save: {peak[0] / 1024:.0f} MB; file {big.stat().st_size / 1e6:.0f} MB", flush=True)
    check("the big save finishes within 300 s", dur < 300, f"{dur:.1f}s")


def main():
    global PORT
    PORT = free_port()
    print(f"md-pdf tests use localhost:{PORT} (a free port of their own)", flush=True)
    if not Path(CHROMIUM).exists():
        print(f"md-pdf tests: Chromium not found at {CHROMIUM}; set CHROMIUM=...", file=sys.stderr)
        return 1
    if not (DIST / "index.html").exists():
        print("md-pdf tests: dist/ is missing; run make build first", file=sys.stderr)
        return 1

    tmp = Path(tempfile.mkdtemp(prefix="md-pdf-e2e-"))
    home = tmp / "home"
    home.mkdir()
    env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
    env.update(HOME=str(home), XDG_DATA_HOME=str(home / ".local/share"), XDG_CONFIG_HOME=str(home / ".config"))
    server = browser = None
    try:
        server = Server()
        # Its own browser on the same profile, so it runs before the main one starts.
        test_early_drop(env, tmp)
        browser = Browser(tmp / "browser", env)
        ws = browser.page()
        check("viewer boots (window.__mdPdf has an app)",
              wait_for(lambda: ws.evaluate("!!(window.__mdPdf && window.__mdPdf.state.app)") is True, 60))
        test_start_page(ws)
        sample = tmp / "sample.pdf"
        write_pdf(sample)
        test_drop_save_reopen(ws, sample)
        test_exports(ws, tmp)
        test_external_link(ws, tmp)
        test_close(ws, sample)
        test_scripts(ws, tmp)
        test_changed_on_disk(ws, sample)
        test_denied_permission(ws, sample)
        test_symlink(ws, tmp)
        test_spaces_and_quotes(ws, tmp)
        test_folder(ws, tmp)
        test_browse_folder(ws, tmp)
        test_big_pdf(ws, tmp, browser)
    finally:
        if browser:
            browser.close()
        if server:
            try:
                server.stop()
            except OSError:
                pass
        shutil.rmtree(tmp, ignore_errors=True)
    failed = [n for n, ok in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} checks passed")
    if failed:
        print("failed: " + "; ".join(failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
