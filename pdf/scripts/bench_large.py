#!/usr/bin/env python3
"""Generate large PDFs in testdata/large/ and benchmark old (full-buffer `data`)
vs. new (aerogel file capability HTTP Range loading) inside real Chromium.

Pure Python stdlib, no network.
"""

import argparse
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
LARGE_DIR = ROOT / "testdata" / "large"


def make_image_heavy_pdf(out_path: Path, target_mb: int = 320, num_pages: int = 32) -> None:
    """Create a valid PDF containing ~target_mb of raw uncompressed RGB image XObjects."""
    per_page_bytes = (target_mb * 1024 * 1024) // num_pages
    # RGB 3 bytes/pixel -> choose width=1024, compute height.
    w = 1024
    h = max(1, per_page_bytes // (w * 3))
    row_len = w * 3
    # Deterministic non-uniform pattern (fast to generate, no zlib).
    base_row = os.urandom(row_len)

    print(f"Generating {out_path} ({num_pages} pages, {w}x{h} RGB each, ~{num_pages * w * h * 3 / (1024*1024):.1f} MiB)...")
    # Group Catalog, Pages, Font, and all Page dicts up front (standard PDF layout)
    # before the large image XObject streams so range readers don't seek every image.
    total_objs = 3 + num_pages * 3
    offsets = [0] * (total_objs + 1)
    with open(out_path, "wb") as f:
        f.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")

        def write_obj(obj_id: int, body: bytes) -> None:
            offsets[obj_id] = f.tell()
            f.write(f"{obj_id} 0 obj\n".encode("ascii"))
            f.write(body)
            f.write(b"\nendobj\n")

        page_ids = [4 + i for i in range(num_pages)]
        kids = " ".join(f"{pid} 0 R" for pid in page_ids).encode("ascii")
        write_obj(1, b"<< /Type /Catalog /Pages 2 0 R >>")
        write_obj(2, f"<< /Type /Pages /Kids [ {kids.decode()} ] /Count {num_pages} >>".encode("ascii"))
        write_obj(3, b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

        for i in range(num_pages):
            pg_id = 4 + i
            cnt_id = 4 + num_pages + i
            img_id = 4 + 2 * num_pages + i
            write_obj(
                pg_id,
                f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
                f"/Resources << /Font << /F1 3 0 R >> /XObject << /Im0 {img_id} 0 R >> >> "
                f"/Contents {cnt_id} 0 R >>".encode("ascii"),
            )

        for i in range(num_pages):
            cnt_id = 4 + num_pages + i
            text = f"Image-heavy benchmark page {i + 1} of {num_pages}".encode("latin-1")
            stream = (
                b"q\n468 0 0 468 72 240 cm\n/Im0 Do\nQ\n"
                b"BT /F1 16 Tf 1 0 0 1 72 740 Tm (" + text + b") Tj ET\n"
            )
            write_obj(cnt_id, f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream")

        for i in range(num_pages):
            img_id = 4 + 2 * num_pages + i
            img_len = row_len * h
            offsets[img_id] = f.tell()
            f.write(f"{img_id} 0 obj\n<< /Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length {img_len} >>\nstream\n".encode("ascii"))
            for r in range(h):
                shift = (i * 17 + r * 3) % row_len
                f.write(base_row[shift:] + base_row[:shift])
            f.write(b"\nendstream\nendobj\n")

        xref_pos = f.tell()
        f.write(f"xref\n0 {total_objs + 1}\n".encode("ascii"))
        f.write(b"0000000000 65535 f \n")
        for idx in range(1, total_objs + 1):
            f.write(f"{offsets[idx]:010d} 00000 n \n".encode("ascii"))
        f.write(f"trailer\n<< /Size {total_objs + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii"))

    print(f"  -> wrote {out_path.stat().st_size / (1024*1024):.1f} MiB")


def make_2000_page_text_pdf(out_path: Path, num_pages: int = 2000) -> None:
    print(f"Generating {out_path} ({num_pages} text pages)...")
    offsets: list[int] = [0]
    with open(out_path, "wb") as f:
        f.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")

        def write_obj(obj_id: int, body: bytes) -> None:
            offsets.append(f.tell())
            f.write(f"{obj_id} 0 obj\n".encode("ascii"))
            f.write(body)
            f.write(b"\nendobj\n")

        write_obj(1, b"<< /Type /Catalog /Pages 2 0 R >>")
        page_ids = [4 + i * 2 + 1 for i in range(num_pages)]
        kids = " ".join(f"{pid} 0 R" for pid in page_ids).encode("ascii")
        write_obj(2, f"<< /Type /Pages /Kids [ {kids.decode()} ] /Count {num_pages} >>".encode("ascii"))
        write_obj(3, b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

        for i in range(num_pages):
            cnt_id = 4 + i * 2
            pg_id = cnt_id + 1
            cmds = [b"BT /F1 16 Tf 1 0 0 1 72 740 Tm", f"(Page {i + 1} of {num_pages} - md-pdf 2000-page benchmark) Tj".encode("ascii")]
            cmds.append(b"/F1 10 Tf")
            for line in range(30):
                y = 710 - line * 18
                cmds.append(f"1 0 0 1 72 {y} Tm (Line {line + 1}: The quick brown fox jumps over the lazy dog while benchmarking range requests.) Tj".encode("ascii"))
            cmds.append(b"ET")
            stream = b"\n".join(cmds)
            write_obj(cnt_id, f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream")
            write_obj(
                pg_id,
                f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents {cnt_id} 0 R >>".encode("ascii"),
            )

        xref_pos = f.tell()
        n_objs = len(offsets)
        f.write(f"xref\n0 {n_objs}\n".encode("ascii"))
        f.write(b"0000000000 65535 f \n")
        for off in offsets[1:]:
            f.write(f"{off:010d} 00000 n \n".encode("ascii"))
        f.write(f"trailer\n<< /Size {n_objs} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii"))

    print(f"  -> wrote {out_path.stat().st_size / (1024*1024):.1f} MiB")


# Reuse minimal CDP client from e2e_test.py
sys.path.insert(0, str(ROOT / "scripts"))
from e2e_test import SimpleWS, free_port, wait_for_cdp_target, run_server_and_wait_port, launch_headless_chromium


def chromium_rss_kb(root_pid: int) -> dict[str, int]:
    """Sum VmRSS across Chromium renderer & GPU child processes."""
    res = {"renderer_kb": 0, "gpu_kb": 0, "total_kb": 0}
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            cmdline = (entry / "cmdline").read_bytes().decode("utf-8", "ignore")
            status = (entry / "status").read_text(encoding="utf-8", errors="ignore")
            ppid_m = re.search(r"^PPid:\s+(\d+)", status, re.M)
            rss_m = re.search(r"^VmRSS:\s+(\d+)", status, re.M)
            if not rss_m:
                continue
            # Restrict to our root pid tree loosely via user-data-dir marker? Better: walk PPid.
            pid = int(entry.name)
            rss = int(rss_m.group(1))
            # Check ancestry up to 4 hops
            cur = pid
            in_tree = (cur == root_pid)
            for _ in range(4):
                if in_tree or cur <= 1:
                    break
                st = Path(f"/proc/{cur}/status").read_text(encoding="utf-8", errors="ignore")
                pm = re.search(r"^PPid:\s+(\d+)", st, re.M)
                if not pm:
                    break
                cur = int(pm.group(1))
                if cur == root_pid:
                    in_tree = True
            if not in_tree:
                continue
            res["total_kb"] += rss
            if "--type=renderer" in cmdline:
                res["renderer_kb"] += rss
            elif "--type=gpu-process" in cmdline:
                res["gpu_kb"] += rss
        except OSError:
            continue
    return res


def drain_events(ws: SimpleWS, duration: float = 0.05) -> list[dict]:
    events = []
    old_to = ws.sock.gettimeout()
    ws.sock.settimeout(duration)
    try:
        while True:
            msg = json.loads(ws.recv_text())
            if "method" in msg:
                events.append(msg)
    except Exception:
        pass
    finally:
        ws.sock.settimeout(old_to)
    return events


def measure_mode(pdf_path: Path, mode: str) -> dict:
    assert mode in ("range", "full")
    env = os.environ.copy()
    env["MD_PDF_APP_DIR"] = str(ROOT / "dist")
    profile_dir = Path(tempfile.mkdtemp(prefix=f"md-pdf-bench-{mode}-"))
    server_proc = None
    chrome_proc = None
    ws = None
    try:
        server_proc, port, _ = run_server_and_wait_port(pdf_path, env)
        cdp_port = free_port()
        # Open without auto-loading so we can enable Network tracking before loading.
        url = f"http://127.0.0.1:{port}/?file="
        if mode == "range":
            url = f"http://127.0.0.1:{port}/"
            chrome_proc = launch_headless_chromium("about:blank", profile_dir, cdp_port)
        else:
            chrome_proc = launch_headless_chromium("about:blank", profile_dir, cdp_port)

        ws_url = wait_for_cdp_target(cdp_port)
        ws = SimpleWS(ws_url, timeout=60.0)
        ws.call("Network.enable")
        ws.call("Page.enable")

        # Navigate to the app shell (without auto-opening if full mode).
        if mode == "range":
            t_start = time.monotonic()
            ws.call("Page.navigate", {"url": f"http://127.0.0.1:{port}/"})
        else:
            # Navigate with empty `?` won't skip init, so intercept by evaluating after shell load.
            ws.call("Page.navigate", {"url": f"http://127.0.0.1:{port}/?file=__bench_none__"})
            deadline = time.monotonic() + 15.0
            while time.monotonic() < deadline:
                if ws.eval_js("Boolean(window.__mdPdf && window.__mdPdf.app)"):
                    break
                time.sleep(0.05)

        bytes_fetched = 0
        range_requests = 0
        file_requests: dict[str, str] = {}
        first_render_ms = None

        if mode == "full":
            t_start = time.monotonic()
            ws.eval_js(
                """(async () => {
                    const init = await (await fetch("/_mdpdf/init")).json();
                    const resp = await fetch("/_aerogel/file/" + init.token);
                    const ab = await resp.arrayBuffer();
                    const bytes = new Uint8Array(ab);
                    window.__mdPdf.state.renderedReported = false;
                    await window.__mdPdf.app.open({ data: bytes });
                    return bytes.byteLength;
                })()""",
                await_promise=False,
            )

        # Collect buffered + live Network events while waiting for first page render.
        def process_event(msg):
            nonlocal bytes_fetched, range_requests
            m = msg.get("method")
            if m == "Network.requestWillBeSent":
                req_url = msg["params"]["request"]["url"]
                if "/_aerogel/file/" in req_url:
                    file_requests[msg["params"]["requestId"]] = req_url
                    hdrs = {k.lower(): v for k, v in msg["params"]["request"].get("headers", {}).items()}
                    if "range" in hdrs:
                        range_requests += 1
            elif m == "Network.loadingFinished":
                rid = msg["params"]["requestId"]
                if rid in file_requests:
                    bytes_fetched += int(msg["params"].get("encodedDataLength", 0))

        deadline = time.monotonic() + 60.0
        while time.monotonic() < deadline:
            while ws.events:
                process_event(ws.events.pop(0))
            ws.sock.settimeout(0.2)
            try:
                msg = json.loads(ws.recv_text())
                if "method" in msg:
                    process_event(msg)
            except Exception:
                pass

            ws.sock.settimeout(30.0)
            rendered = ws.eval_js("Boolean(window.__mdPdf?.state?.renderedReported)")
            if rendered:
                first_render_ms = (time.monotonic() - t_start) * 1000.0
                while ws.events:
                    process_event(ws.events.pop(0))
                break

        # Capture any trailing Network.loadingFinished from first render
        ws.sock.settimeout(0.2)
        for _ in range(15):
            try:
                msg = json.loads(ws.recv_text())
                if "method" in msg:
                    process_event(msg)
            except Exception:
                break
        ws.sock.settimeout(60.0)

        rss = chromium_rss_kb(chrome_proc.pid)

        # Jump to last page and measure time until rendered.
        t_jump = time.monotonic()
        jump_res = ws.eval_js(
            """(async () => {
                const app = window.__mdPdf.app;
                const last = app.pagesCount;
                await new Promise((resolve) => {
                    const onRendered = (evt) => {
                        if (evt.pageNumber === last) {
                            app.eventBus.off("pagerendered", onRendered);
                            resolve();
                        }
                    };
                    app.eventBus.on("pagerendered", onRendered);
                    app.page = last;
                });
                return last;
            })()""",
            await_promise=True,
        )
        jump_ms = (time.monotonic() - t_jump) * 1000.0

        return {
            "pdf": pdf_path.name,
            "size_mb": round(pdf_path.stat().st_size / (1024 * 1024), 1),
            "mode": mode,
            "first_render_ms": round(first_render_ms, 1) if first_render_ms is not None else None,
            "bytes_fetched_first_render": bytes_fetched,
            "range_requests": range_requests,
            "renderer_gpu_rss_mb": round((rss["renderer_kb"] + rss["gpu_kb"]) / 1024.0, 1),
            "renderer_rss_mb": round(rss["renderer_kb"] / 1024.0, 1),
            "gpu_rss_mb": round(rss["gpu_kb"] / 1024.0, 1),
            "jump_last_page": jump_res,
            "jump_last_ms": round(jump_ms, 1),
        }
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
        shutil.rmtree(profile_dir, ignore_errors=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--generate-only", action="store_true")
    ap.add_argument("--image-mb", type=int, default=320)
    ap.add_argument("--text-pages", type=int, default=2000)
    args = ap.parse_args()

    LARGE_DIR.mkdir(parents=True, exist_ok=True)
    img_pdf = LARGE_DIR / f"image_heavy_{args.image_mb}mb.pdf"
    txt_pdf = LARGE_DIR / f"text_{args.text_pages}p.pdf"

    if not img_pdf.is_file():
        make_image_heavy_pdf(img_pdf, target_mb=args.image_mb)
    if not txt_pdf.is_file():
        make_2000_page_text_pdf(txt_pdf, num_pages=args.text_pages)

    if args.generate_only:
        return 0

    results = []
    for pdf in (img_pdf, txt_pdf):
        for mode in ("full", "range"):
            r = measure_mode(pdf, mode)
            print(json.dumps(r))
            results.append(r)

    print("\nSUMMARY_JSON:")
    print(json.dumps(results, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
