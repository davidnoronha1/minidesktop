#!/usr/bin/env python3
"""End-to-end test for md-pdf using real /usr/bin/chromium (headless CDP)
and the real md-pdf server + bridge + file capability + libnative.so + Landlock.

Pure Python stdlib (no external dependencies).
"""

import base64
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BIN = ROOT / "zig-out" / "bin" / "md-pdf"
SAMPLE_PDF = ROOT / "testdata" / "sample.pdf"


class SimpleWS:
    """Minimal RFC 6455 WebSocket client for localhost CDP."""

    def __init__(self, ws_url: str, timeout: float = 15.0):
        assert ws_url.startswith("ws://"), ws_url
        rest = ws_url[5:]
        host_port, _, path = rest.partition("/")
        path = "/" + path
        host, _, port_s = host_port.partition(":")
        port = int(port_s) if port_s else 80

        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.settimeout(timeout)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        )
        self.sock.sendall(req.encode("ascii"))
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("WS handshake closed")
            buf += chunk
        hdr, self.leftover = buf.split(b"\r\n\r\n", 1)
        if b"101 " not in hdr.split(b"\r\n", 1)[0]:
            raise RuntimeError(f"WS handshake failed: {hdr!r}")
        self._id = 0
        self.events: list[dict] = []

    def _recv_exact(self, n: int) -> bytes:
        while len(self.leftover) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("WS connection closed")
            self.leftover += chunk
        out = self.leftover[:n]
        self.leftover = self.leftover[n:]
        return out

    def send_text(self, text: str) -> None:
        payload = text.encode("utf-8")
        mask = os.urandom(4)
        hdr = bytearray([0x81])
        length = len(payload)
        if length < 126:
            hdr.append(0x80 | length)
        elif length < 65536:
            hdr.append(0x80 | 126)
            hdr.extend(struct.pack("!H", length))
        else:
            hdr.append(0x80 | 127)
            hdr.extend(struct.pack("!Q", length))
        hdr.extend(mask)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(bytes(hdr) + masked)

    def recv_text(self) -> str:
        chunks = []
        while True:
            b0, b1 = self._recv_exact(2)
            fin = (b0 & 0x80) != 0
            op = b0 & 0x0F
            masked = (b1 & 0x80) != 0
            length = b1 & 0x7F
            if length == 126:
                length = struct.unpack("!H", self._recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack("!Q", self._recv_exact(8))[0]
            mask = self._recv_exact(4) if masked else None
            data = self._recv_exact(length) if length else b""
            if mask:
                data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
            if op == 8:
                raise RuntimeError("WS closed by peer")
            if op == 9:
                continue
            chunks.append(data)
            if fin:
                return b"".join(chunks).decode("utf-8")

    def call(self, method: str, params: dict | None = None) -> dict:
        self._id += 1
        mid = self._id
        self.send_text(json.dumps({"id": mid, "method": method, "params": params or {}}))
        while True:
            msg = json.loads(self.recv_text())
            if msg.get("id") == mid:
                if "error" in msg:
                    raise RuntimeError(f"CDP {method} error: {msg['error']}")
                return msg.get("result", {})
            if "method" in msg:
                self.events.append(msg)

    def eval_js(self, expr: str, await_promise: bool = True):
        res = self.call(
            "Runtime.evaluate",
            {
                "expression": expr,
                "awaitPromise": await_promise,
                "returnByValue": True,
            },
        )
        if "exceptionDetails" in res:
            raise RuntimeError(f"JS exception: {res['exceptionDetails']}")
        val = res.get("result", {})
        return val.get("value")

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for_cdp_target(cdp_port: int, timeout: float = 10.0) -> str:
    deadline = time.monotonic() + timeout
    url = f"http://127.0.0.1:{cdp_port}/json/list"
    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=1.0) as r:
                items = json.loads(r.read().decode("utf-8"))
                for item in items:
                    if item.get("type") == "page" and "webSocketDebuggerUrl" in item:
                        return item["webSocketDebuggerUrl"]
        except Exception:
            time.sleep(0.1)
    raise RuntimeError("Timed out waiting for Chromium CDP target")


def run_server_and_wait_port(pdf_path: Path, env: dict) -> tuple[subprocess.Popen, int, list[str]]:
    proc = subprocess.Popen(
        [str(BIN), "--no-browser", str(pdf_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        env=env,
    )
    lines: list[str] = []
    port = None
    deadline = time.monotonic() + 10.0
    assert proc.stdout is not None
    while time.monotonic() < deadline:
        line = proc.stdout.readline()
        if not line:
            break
        lines.append(line.rstrip("\n"))
        m = re.search(r"http://127\.0\.0\.1:(\d+)", line)
        if m:
            port = int(m.group(1))
            break
    if port is None:
        proc.terminate()
        raise RuntimeError("md-pdf did not print listening port. Output:\n" + "\n".join(lines))
    return proc, port, lines


def launch_headless_chromium(url: str, profile_dir: Path, cdp_port: int) -> subprocess.Popen:
    cmd = [
        "/usr/bin/chromium",
        "--headless=new",
        "--no-sandbox",
        "--disable-gpu",
        "--disable-dev-shm-usage",
        "--no-first-run",
        "--no-default-browser-check",
        f"--user-data-dir={profile_dir}",
        f"--remote-debugging-port={cdp_port}",
        url,
    ]
    return subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def wait_for_rendered(ws: SimpleWS, timeout: float = 15.0) -> dict:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        info = ws.eval_js(
            """(() => {
                const m = window.__mdPdf;
                if (!m) return null;
                return {
                    path: m.state.path,
                    filename: m.state.filename,
                    token: m.state.token,
                    etag: m.state.etag,
                    isNative: m.state.isNative,
                    dirty: m.state.dirty,
                    rendered: m.state.renderedReported,
                    title: document.title,
                    pages: m.app?.pagesCount || 0,
                    hasBridge: Boolean(window.aerogel),
                    hasFileUrl: typeof window.aerogel?.fileUrl === "function",
                    disableAutoFetch: Boolean(m.app?.pdfDocument?.loadingParams?.disableAutoFetch),
                };
            })()"""
        )
        if info and info.get("rendered") and info.get("pages", 0) > 0:
            return info
        time.sleep(0.1)
    raise RuntimeError("Timed out waiting for PDF to render in pdf.js")


def main() -> int:
    if not BIN.is_file():
        print(f"Missing binary {BIN}; run `make build` first.", file=sys.stderr)
        return 1
    if not SAMPLE_PDF.is_file():
        print(f"Missing {SAMPLE_PDF}; run `make testdata` first.", file=sys.stderr)
        return 1

    workdir = Path(tempfile.mkdtemp(prefix="md-pdf-e2e-"))
    pdf_copy = workdir / "e2e_doc.pdf"
    save_as_copy = workdir / "e2e_doc_copy.pdf"
    profile_dir = workdir / "chromium-profile"
    profile_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(SAMPLE_PDF, pdf_copy)
    os.chmod(pdf_copy, 0o640)

    env = os.environ.copy()
    env["MD_PDF_APP_DIR"] = str(ROOT / "dist")

    server_proc = None
    chrome_proc = None
    ws = None
    try:
        server_proc, port, log_lines = run_server_and_wait_port(pdf_copy, env)
        cdp_port = free_port()
        chrome_proc = launch_headless_chromium("about:blank", profile_dir, cdp_port)
        ws_url = wait_for_cdp_target(cdp_port)
        ws = SimpleWS(ws_url)
        ws.call("Network.enable")
        ws.call("Page.enable")
        ws.call("Page.navigate", {"url": f"http://127.0.0.1:{port}/"})

        # Collect Network events while waiting for pdf.js to render via range requests.
        range_headers_seen = 0
        blob_requests_seen = 0
        status_206_seen = 0
        deadline = time.monotonic() + 15.0
        ready_info = None
        while time.monotonic() < deadline:
            ws.sock.settimeout(0.15)
            try:
                msg = json.loads(ws.recv_text())
                m = msg.get("method")
                if m == "Network.requestWillBeSent":
                    u = msg["params"]["request"]["url"]
                    if "/_aerogel/blob/" in u:
                        blob_requests_seen += 1
                    if "/_aerogel/file/" in u:
                        hdrs = {k.lower(): v for k, v in msg["params"]["request"].get("headers", {}).items()}
                        if "range" in hdrs:
                            range_headers_seen += 1
                elif m == "Network.responseReceived":
                    u = msg["params"]["response"]["url"]
                    if "/_aerogel/file/" in u and msg["params"]["response"]["status"] == 206:
                        status_206_seen += 1
            except Exception:
                pass
            ws.sock.settimeout(15.0)
            info = ws.eval_js(
                """(() => {
                    const m = window.__mdPdf;
                    if (!m || !m.state.renderedReported || !m.app?.pagesCount) return null;
                    return {
                        path: m.state.path,
                        filename: m.state.filename,
                        token: m.state.token,
                        etag: m.state.etag,
                        isNative: m.state.isNative,
                        dirty: m.state.dirty,
                        rendered: m.state.renderedReported,
                        title: document.title,
                        pages: m.app.pagesCount,
                        hasBridge: Boolean(window.aerogel),
                        hasFileUrl: typeof window.aerogel?.fileUrl === "function",
                        disableAutoFetch: Boolean(m.app?.pdfDocument?.loadingParams?.disableAutoFetch),
                    };
                })()"""
            )
            if info:
                ready_info = info
                break
        if ready_info is None:
            raise RuntimeError("Timed out waiting for PDF to render in pdf.js")

        print("OPEN_CHECK:", json.dumps(ready_info))
        print(f"SMALL_FILE_CHECK: range_headers={range_headers_seen} status_206={status_206_seen} blob_requests={blob_requests_seen}")
        assert ready_info["filename"] == "e2e_doc.pdf"
        assert ready_info["title"] == "e2e_doc.pdf"
        assert ready_info["isNative"] is True
        assert ready_info["pages"] == 2
        assert ready_info["hasFileUrl"] is True
        assert ready_info["token"] and len(ready_info["token"]) == 32
        assert ready_info["etag"]
        assert ready_info["disableAutoFetch"] is True
        assert blob_requests_seen == 0, f"Unexpected blob request: {blob_requests_seen}"

        # Build a >5 MiB PDF with all Page dicts up front (standard layout) and
        # 256 KiB streams separated, so pdf.js only needs chunk 0, xref, and page 1.
        big_pdf = workdir / "range_doc.pdf"
        n_big = 20
        objs_map: dict[int, bytes] = {}
        objs_map[1] = b"<< /Type /Catalog /Pages 2 0 R >>"
        objs_map[3] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        page_ids = [4 + i for i in range(n_big)]
        objs_map[2] = f"<< /Type /Pages /Kids [ {' '.join(f'{i} 0 R' for i in page_ids)} ] /Count {n_big} >>".encode("ascii")
        for i in range(n_big):
            pg_id = 4 + i
            cnt_id = 4 + n_big + i
            objs_map[pg_id] = f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents {cnt_id} 0 R >>".encode("ascii")
        pad_block = b"A" * (256 * 1024)
        for i in range(n_big):
            cnt_id = 4 + n_big + i
            stream = f"BT /F1 14 Tf 1 0 0 1 72 720 Tm (Range page {i + 1}) Tj ET\n% ".encode("ascii") + pad_block
            objs_map[cnt_id] = f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream"
        total_objs = 3 + 2 * n_big
        buf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
        offs = [0] * (total_objs + 1)
        for idx in range(1, total_objs + 1):
            offs[idx] = len(buf)
            buf.extend(f"{idx} 0 obj\n".encode("ascii") + objs_map[idx] + b"\nendobj\n")
        xp = len(buf)
        buf.extend(f"xref\n0 {total_objs+1}\n0000000000 65535 f \n".encode("ascii"))
        for idx in range(1, total_objs + 1):
            buf.extend(f"{offs[idx]:010d} 00000 n \n".encode("ascii"))
        buf.extend(f"trailer\n<< /Size {total_objs+1} /Root 1 0 R >>\nstartxref\n{xp}\n%%EOF\n".encode("ascii"))
        big_pdf.write_bytes(buf)

        # Kick off opening big_pdf and observe Range/206 events.
        range_headers_big = 0
        status_206_big = 0
        big_bytes_fetched = 0
        big_rids = set()
        big_ranges = []
        # Collect buffered + live Network events while waiting for range_doc.pdf render.
        def process_event(msg):
            nonlocal range_headers_big, status_206_big, big_bytes_fetched
            m = msg.get("method")
            if m == "Network.requestWillBeSent":
                u = msg["params"]["request"]["url"]
                if "/_aerogel/file/" in u:
                    big_rids.add(msg["params"]["requestId"])
                    hdrs = {k.lower(): v for k, v in msg["params"]["request"].get("headers", {}).items()}
                    if "range" in hdrs:
                        range_headers_big += 1
                        if len(big_ranges) < 25:
                            big_ranges.append(hdrs["range"])
            elif m == "Network.responseReceived":
                u = msg["params"]["response"]["url"]
                if "/_aerogel/file/" in u and msg["params"]["response"]["status"] == 206:
                    status_206_big += 1
            elif m == "Network.loadingFinished":
                rid = msg["params"]["requestId"]
                if rid in big_rids:
                    big_bytes_fetched += int(msg["params"].get("encodedDataLength", 0))

        ws.events.clear()
        ws.eval_js(f'window.__mdPdf.openNativeFile({json.dumps(str(big_pdf))})', await_promise=False)
        dl = time.monotonic() + 10.0
        while time.monotonic() < dl:
            while ws.events:
                process_event(ws.events.pop(0))
            ws.sock.settimeout(0.15)
            try:
                msg = json.loads(ws.recv_text())
                if "method" in msg:
                    process_event(msg)
            except Exception:
                pass
            ws.sock.settimeout(15.0)
            if ws.eval_js("Boolean(window.__mdPdf.state.filename === 'range_doc.pdf' && window.__mdPdf.state.renderedReported)"):
                while ws.events:
                    process_event(ws.events.pop(0))
                break
        # Drain any trailing loadingFinished events.
        ws.sock.settimeout(0.15)
        for _ in range(10):
            try:
                msg = json.loads(ws.recv_text())
                if "method" in msg:
                    process_event(msg)
            except Exception:
                break
        ws.sock.settimeout(15.0)
        print(f"RANGE_CHECK: file_bytes={len(buf)} range_headers={range_headers_big} status_206={status_206_big} bytes_fetched={big_bytes_fetched} ranges={big_ranges[:8]}...{big_ranges[-3:]}")
        assert range_headers_big >= 1, "Expected Range header on >1 MiB PDF"
        assert status_206_big >= 1, "Expected HTTP 206 on >1 MiB PDF"
        assert big_bytes_fetched < len(buf), f"Expected partial fetch, got {big_bytes_fetched}/{len(buf)}"

        # Re-open pdf_copy for annotation + append-save tests.
        ws.eval_js(f'window.__mdPdf.openNativeFile({json.dumps(str(pdf_copy))})')
        ws.eval_js("""(async () => {
            while (!window.__mdPdf.state.renderedReported) await new Promise(r => setTimeout(r, 20));
        })()""")

        # Add Highlight + FreeText + Ink annotations through pdf.js AnnotationStorage.
        annot_res = ws.eval_js(
            """(async () => {
                const app = window.__mdPdf.app;
                const doc = app.pdfDocument;
                const storage = doc.annotationStorage;

                storage.setValue("pdfjs_internal_editor_1", {
                    annotationType: 9,
                    color: [255, 255, 152],
                    opacity: 1,
                    quadPoints: [72, 680, 260, 680, 72, 666, 260, 666],
                    outlines: [[72, 680, 260, 680, 260, 666, 72, 666]],
                    pageIndex: 0,
                    rect: [72, 666, 260, 680],
                    rotation: 0,
                });
                storage.setValue("pdfjs_internal_editor_2", {
                    annotationType: 3,
                    color: [0, 0, 0],
                    fontSize: 14,
                    value: "md-pdf E2E note!",
                    pageIndex: 0,
                    rect: [72, 480, 280, 520],
                    rotation: 0,
                });
                storage.setValue("pdfjs_internal_editor_3", {
                    annotationType: 15,
                    color: [224, 82, 82],
                    thickness: 3,
                    opacity: 1,
                    paths: {
                        points: [[100, 420, 140, 440, 180, 420, 220, 445]],
                        lines: [[100, 420, 140, 440, 180, 420, 220, 445]],
                    },
                    pageIndex: 0,
                    rect: [96, 416, 224, 449],
                    rotation: 0,
                });

                const dirtyBefore = window.__mdPdf.state.dirty;
                const dirtyTitleBefore = document.title;

                // Compute expected full saveDocument() bytes BEFORE saving, to prove
                // append-style save produces byte-identical output to a full save.
                const fullBytes = await doc.saveDocument(app.externalServices?.printToPDF);
                window.__expectedFullLen = fullBytes.byteLength;
                const d = await crypto.subtle.digest("SHA-256", fullBytes);
                window.__expectedFullSha = Array.from(new Uint8Array(d)).map(b => b.toString(16).padStart(2, "0")).join("");

                return {
                    storageSize: storage.size,
                    dirty: dirtyBefore,
                    dirtyTitle: dirtyTitleBefore,
                    dirtyAfterSaveDoc: window.__mdPdf.state.dirty,
                    fullLen: fullBytes.byteLength,
                    fullSha: window.__expectedFullSha,
                };
            })()"""
        )
        print("ANNOT_CHECK:", json.dumps(annot_res))
        assert annot_res["storageSize"] == 3
        assert annot_res["dirty"] is True
        assert annot_res["dirtyTitle"] == "• e2e_doc.pdf"

        # Save in place via incremental append-style PUT.
        save_res = ws.eval_js(
            """(async () => {
                const ok = await window.__mdPdf.saveInPlace(false);
                return {
                    ok,
                    mode: window.__mdPdf.state.lastSaveMode,
                    sentBytes: window.__mdPdf.state.lastSaveBytes,
                    toast: document.getElementById("mdpdf-toast")?.textContent || "",
                    dirty: window.__mdPdf.state.dirty,
                    title: document.title,
                    size: window.__mdPdf.state.size,
                    fileMode: window.__mdPdf.state.mode,
                    etag: window.__mdPdf.state.etag,
                };
            })()"""
        )
        print("SAVE_CHECK:", json.dumps(save_res))
        assert save_res["ok"] is True
        assert save_res["dirty"] is False
        assert save_res["title"] == "e2e_doc.pdf"
        assert save_res["mode"] == "append", f"Expected append save, got {save_res['mode']}"
        assert save_res["sentBytes"] < save_res["size"]

        # Verify saved file is byte-identical to full saveDocument() output!
        import hashlib
        raw_pdf = pdf_copy.read_bytes()
        actual_sha = hashlib.sha256(raw_pdf).hexdigest()
        print(f"APPEND_IDENTITY_CHECK: expected={annot_res['fullSha']} actual={actual_sha} len={len(raw_pdf)}")
        assert actual_sha == annot_res["fullSha"]

        actual_mode = os.stat(pdf_copy).st_mode & 0o7777
        print(f"MODE_CHECK: expected=0o640 actual=0o{actual_mode:o}")
        assert actual_mode == 0o640

        raw_subtypes = {
            "Annots": raw_pdf.count(b"/Annots"),
            "Highlight": raw_pdf.count(b"/Subtype /Highlight") + raw_pdf.count(b"/Subtype/Highlight"),
            "FreeText": raw_pdf.count(b"/Subtype /FreeText") + raw_pdf.count(b"/Subtype/FreeText"),
            "Ink": raw_pdf.count(b"/Subtype /Ink") + raw_pdf.count(b"/Subtype/Ink"),
            "NoteText": b"md-pdf E2E note!" in raw_pdf,
        }
        print("RAW_PDF_CHECK:", json.dumps(raw_subtypes))

        # Test Save As copy (creates file & grants new token).
        save_as_res = ws.eval_js(
            f"""(async () => {{
                const ok = await window.__mdPdf.saveAs({json.dumps(str(save_as_copy))}, false);
                return {{ ok, path: window.__mdPdf.state.path, tokenLen: window.__mdPdf.state.token?.length || 0, mode: window.__mdPdf.state.lastSaveMode }};
            }})()"""
        )
        print("SAVE_AS_CHECK:", json.dumps(save_as_res))
        assert save_as_res["ok"] is True
        assert save_as_res["tokenLen"] == 32
        assert save_as_copy.is_file() and save_as_copy.stat().st_size == len(raw_pdf)

        # Test Landlock sandbox: native open_file must NOT be able to read /etc/hosts.
        sandbox_res = ws.eval_js(
            """(async () => {
                const res = await window.aerogel.call("open_file", { path: "/etc/hosts", prevToken: "" });
                return { ok: res.ok, errorMsg: res.errorMsg };
            })()"""
        )
        print("SANDBOX_CHECK:", json.dumps(sandbox_res))
        assert sandbox_res["ok"] is False

        # Test picker FileSliceRangeTransport (no whole-file read).
        sample_b64 = base64.b64encode(SAMPLE_PDF.read_bytes()).decode("ascii")
        picker_res = ws.eval_js(
            f"""(async () => {{
                const bin = atob({json.dumps(sample_b64)});
                const arr = new Uint8Array(bin.length);
                for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
                const f = new File([arr], "picker_test.pdf", {{ type: "application/pdf" }});
                const ok = await window.__mdPdf.openBrowserFile(f);
                const doc = window.__mdPdf.app.pdfDocument;
                return {{ ok, pages: doc.numPages, isNative: window.__mdPdf.state.isNative, title: document.title }};
            }})()"""
        )
        print("PICKER_RANGE_CHECK:", json.dumps(picker_res))
        assert picker_res["ok"] is True
        assert picker_res["pages"] == 2
        assert picker_res["isNative"] is False
        assert picker_res["title"] == "picker_test.pdf"

        # Test external modification -> HTTP 412 on both GET and PUT!
        reopened = ws.eval_js(
            f"""(async () => {{
                await window.__mdPdf.openNativeFile({json.dumps(str(pdf_copy))});
                return {{ token: window.__mdPdf.state.token, etag: window.__mdPdf.state.etag }};
            }})()"""
        )
        time.sleep(0.05)
        with open(pdf_copy, "ab") as f:
            f.write(b"\n% external edit\n")
        http_412 = ws.eval_js(
            f"""(async () => {{
                const url = "/_aerogel/file/{reopened['token']}";
                const g = await fetch(url);
                const p = await fetch(url, {{
                    method: "PUT",
                    headers: {{ "If-Match": '"{reopened['etag']}"' }},
                    body: new Uint8Array([37, 80, 68, 70]),
                }});
                return {{ getStatus: g.status, putStatus: p.status }};
            }})()"""
        )
        print("CONFLICT_412_CHECK:", json.dumps(http_412))
        assert http_412["getStatus"] == 412 and http_412["putStatus"] == 412

        # Re-open save_as_copy and verify all 3 annotations round-tripped cleanly.
        reopen_res = ws.eval_js(
            f"""(async () => {{
                await window.__mdPdf.openNativeFile({json.dumps(str(save_as_copy))});
                const page = await window.__mdPdf.app.pdfDocument.getPage(1);
                const annots = await page.getAnnotations();
                return annots.map(a => ({{ subtype: a.subtype, contents: a.contentsObj?.str || a.contents || "", rect: a.rect }}));
            }})()"""
        )
        print("REOPEN_ANNOTS_CHECK:", json.dumps(reopen_res))
        subtypes = {a["subtype"] for a in reopen_res}
        assert {"Highlight", "FreeText", "Ink"}.issubset(subtypes), f"Missing subtypes: {subtypes}"

        ws.close()
        ws = None
        chrome_proc.terminate()
        chrome_proc.wait(timeout=5)
        chrome_proc = None
        server_proc.terminate()
        rest_out, _ = server_proc.communicate(timeout=5)
        server_proc = None

        all_logs = "\n".join(log_lines) + "\n" + rest_out
        for line in all_logs.splitlines():
            if any(k in line for k in ("Landlock", "cold-start", "Bridge loaded", "HTTP server listening")):
                print("SERVER_LOG:", line)
        file_log_count = sum(1 for l in all_logs.splitlines() if "/_aerogel/file/" in l)
        print(f"SERVER_FILE_REQUESTS: {file_log_count}")

        print("ALL E2E CHECKS PASSED")
        return 0
    finally:
        if ws is not None:
            ws.close()
        if chrome_proc is not None:
            chrome_proc.terminate()
            try:
                chrome_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                chrome_proc.kill()
        if server_proc is not None:
            server_proc.terminate()
            try:
                server_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                server_proc.kill()
        shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
