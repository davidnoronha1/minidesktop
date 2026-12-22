#!/usr/bin/env python3
"""Assemble self-contained dist/ bundle from vendored pdf.js + web/ + libnative.so."""

from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parent.parent
VENDOR_PDFJS = ROOT / "vendor" / "pdfjs"
WEB_DIR = ROOT / "web"
DIST_DIR = ROOT / "dist"
NATIVE_SO = ROOT / "zig-out" / "lib" / "libnative.so"


def copy_tree(src: Path, dst: Path) -> None:
    if dst.exists() or dst.is_symlink():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)


def build_index_html() -> None:
    html = (VENDOR_PDFJS / "web" / "viewer.html").read_text(encoding="utf-8")

    # Adjust relative ../build/ path to ./build/ so everything serves from `/`.
    html = html.replace('../build/pdf.mjs', './build/pdf.mjs')

    # Allow manifest-src 'self', inline style attrs used by pdf.js/our UI, and localhost bridge WS.
    old_csp = (
        "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
        "worker-src 'self' blob:; style-src 'self'; img-src 'self' blob: data:; "
        "media-src blob:; font-src 'self' data:; connect-src * blob: data:; "
        "base-uri 'none'; form-action 'none';"
    )
    new_csp = (
        "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
        "worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; "
        "media-src blob:; font-src 'self' data:; "
        "connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:* blob: data:; "
        "manifest-src 'self'; base-uri 'none'; form-action 'none';"
    )
    html = html.replace(old_csp, new_csp)

    # Set clean default title.
    html = html.replace("<title>PDF.js viewer</title>", "<title>md-pdf</title>", 1)

    # Inject manifest, icon, md-pdf.css, and md-pdf.js (BEFORE viewer.mjs so webviewerloaded fires after registration).
    head_inject = (
        '    <link rel="manifest" href="/manifest.json" />\n'
        '    <link rel="icon" href="/icon.svg" type="image/svg+xml" />\n'
        '    <meta name="theme-color" content="#1e1f22" />\n'
        '    <link rel="stylesheet" href="/md-pdf.css" />\n'
        '    <script src="/md-pdf.js" type="module"></script>\n'
    )
    marker = '<script src="viewer.mjs" type="module"></script>'
    if marker not in html:
        raise RuntimeError(f"Expected marker not found in viewer.html: {marker}")
    html = html.replace(marker, head_inject + '    ' + marker, 1)

    (DIST_DIR / "index.html").write_text(html, encoding="utf-8")


def main() -> int:
    if not VENDOR_PDFJS.is_dir():
        print(f"error: missing vendored pdf.js at {VENDOR_PDFJS}", file=sys.stderr)
        return 1

    DIST_DIR.mkdir(parents=True, exist_ok=True)

    # Copy pdf.js web/ assets (skipping demo PDF and source maps to keep bundle lean).
    web_src = VENDOR_PDFJS / "web"
    for item in web_src.iterdir():
        if item.name in {"viewer.html", "compressed.tracemonkey-pldi-09.pdf"}:
            continue
        if item.name.endswith(".map"):
            continue
        dst = DIST_DIR / item.name
        if item.is_dir():
            copy_tree(item, dst)
        else:
            shutil.copy2(item, dst)

    # Copy pdf.js build/ (skipping source maps).
    build_dst = DIST_DIR / "build"
    if build_dst.exists():
        shutil.rmtree(build_dst)
    build_dst.mkdir(parents=True, exist_ok=True)
    for item in (VENDOR_PDFJS / "build").iterdir():
        if item.name.endswith(".map"):
            continue
        shutil.copy2(item, build_dst / item.name)

    # Copy md-pdf web files.
    for name in ("md-pdf.js", "md-pdf.css", "manifest.json", "icon.svg"):
        shutil.copy2(WEB_DIR / name, DIST_DIR / name)

    # Copy config & LICENSE for self-contained daemon-mode readiness.
    shutil.copy2(ROOT / "aerogel.cfg.json", DIST_DIR / "aerogel.cfg.json")
    shutil.copy2(VENDOR_PDFJS / "LICENSE", DIST_DIR / "PDFJS_LICENSE")

    # Copy built native module if present.
    if NATIVE_SO.is_file():
        native_dst = DIST_DIR / "native"
        native_dst.mkdir(parents=True, exist_ok=True)
        shutil.copy2(NATIVE_SO, native_dst / "libnative.so")

    build_index_html()
    print(f"Assembled {DIST_DIR}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
