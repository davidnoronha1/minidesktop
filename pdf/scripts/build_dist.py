#!/usr/bin/env python3
"""Assemble the static web app in dist/: vendored pdf.js + web/ + a generated service worker.

Nothing here is compiled. dist/ is the whole app: install_app.py serves it once to fill the
service worker cache, and after that the installed app runs from that cache alone.
"""

from pathlib import Path
import hashlib
import json
import shutil
import sys

ROOT = Path(__file__).resolve().parent.parent
VENDOR_PDFJS = ROOT / "vendor" / "pdfjs"
WEB_DIR = ROOT / "web"
DIST_DIR = ROOT / "dist"
SKIP_WEB = {"viewer.html", "compressed.tracemonkey-pldi-09.pdf", "debugger.css", "debugger.mjs"}
WEB_FILES = ("md-pdf.js", "md-pdf.css", "manifest.json", "icon.svg")

OLD_CSP = (
    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
    "worker-src 'self' blob:; style-src 'self'; img-src 'self' blob: data:; "
    "media-src blob:; font-src 'self' data:; connect-src * blob: data:; "
    "base-uri 'none'; form-action 'none';"
)
NEW_CSP = (
    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
    "worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; "
    "media-src blob:; font-src 'self' data:; connect-src 'self' blob: data:; "
    "manifest-src 'self'; base-uri 'none'; form-action 'none';"
)
VIEWER_MARKER = '<script src="viewer.mjs" type="module"></script>'
HEAD_INJECT = (
    '    <link rel="manifest" href="/manifest.json" />\n'
    '    <link rel="icon" href="/icon.svg" type="image/svg+xml" />\n'
    '    <meta name="theme-color" content="#1e1f22" />\n'
    '    <link rel="stylesheet" href="/md-pdf.css" />\n'
    '    <script src="/md-pdf.js" type="module"></script>\n'
)


def build_index_html():
    html = (VENDOR_PDFJS / "web" / "viewer.html").read_text(encoding="utf-8")
    html = html.replace("../build/pdf.mjs", "./build/pdf.mjs")
    if OLD_CSP not in html:
        raise RuntimeError("pdf.js viewer.html CSP changed; update OLD_CSP")
    html = html.replace(OLD_CSP, NEW_CSP)
    html = html.replace("<title>PDF.js viewer</title>", "<title>md-pdf</title>", 1)
    if VIEWER_MARKER not in html:
        raise RuntimeError(f"marker not found in viewer.html: {VIEWER_MARKER}")
    # md-pdf.js must register its hooks before viewer.mjs fires webviewerloaded.
    html = html.replace(VIEWER_MARKER, HEAD_INJECT + "    " + VIEWER_MARKER, 1)
    (DIST_DIR / "index.html").write_text(html, encoding="utf-8")


def main():
    if not VENDOR_PDFJS.is_dir():
        print(f"error: missing vendored pdf.js at {VENDOR_PDFJS}", file=sys.stderr)
        return 1
    if DIST_DIR.exists():
        shutil.rmtree(DIST_DIR)
    DIST_DIR.mkdir(parents=True)

    for item in (VENDOR_PDFJS / "web").iterdir():
        if item.name in SKIP_WEB or item.name.endswith(".map"):
            continue
        dst = DIST_DIR / item.name
        if item.is_dir():
            shutil.copytree(item, dst, ignore=shutil.ignore_patterns("*.map"))
        else:
            shutil.copy2(item, dst)

    (DIST_DIR / "build").mkdir()
    for item in (VENDOR_PDFJS / "build").iterdir():
        if not item.name.endswith(".map"):
            shutil.copy2(item, DIST_DIR / "build" / item.name)

    for name in WEB_FILES:
        shutil.copy2(WEB_DIR / name, DIST_DIR / name)
    shutil.copy2(VENDOR_PDFJS / "LICENSE", DIST_DIR / "PDFJS_LICENSE")
    build_index_html()

    # Every file the app needs, served from the root. The cache name is a hash of the contents,
    # so a rebuild with changed files installs a new cache and the old one is dropped.
    files = sorted(p for p in DIST_DIR.rglob("*") if p.is_file())
    assets = ["/"] + ["/" + p.relative_to(DIST_DIR).as_posix() for p in files]
    digest = hashlib.sha256()
    for p in files:
        digest.update(p.relative_to(DIST_DIR).as_posix().encode())
        digest.update(p.read_bytes())
    cache = "md-pdf-" + digest.hexdigest()[:16]
    manifest = {"cache": cache, "assets": assets}
    (DIST_DIR / "asset-manifest.json").write_text(json.dumps(manifest, indent=1), encoding="utf-8")

    sw = (WEB_DIR / "sw.js").read_text(encoding="utf-8")
    sw = sw.replace("__MANIFEST__", json.dumps(manifest))
    (DIST_DIR / "sw.js").write_text(sw, encoding="utf-8")

    print(f"Assembled {DIST_DIR}: {len(assets)} cached assets, cache {cache}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
