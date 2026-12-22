#!/usr/bin/env python3
"""Assemble self-contained dist/ bundle from web/ + aerogel.cfg.json + libnative.so."""

from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parent.parent
WEB_DIR = ROOT / "web"
DIST_DIR = ROOT / "dist"
NATIVE_SO = ROOT / "zig-out" / "lib" / "libnative.so"


def main() -> int:
    if DIST_DIR.exists():
        shutil.rmtree(DIST_DIR)
    DIST_DIR.mkdir(parents=True, exist_ok=True)

    for name in (
        "index.html",
        "md-wallpaper.css",
        "md-wallpaper.js",
        "swaybg-math.js",
        "backends.js",
        "manifest.json",
        "icon.svg",
    ):
        shutil.copy2(WEB_DIR / name, DIST_DIR / name)

    shutil.copy2(ROOT / "aerogel.cfg.json", DIST_DIR / "aerogel.cfg.json")

    if NATIVE_SO.is_file():
        native_dst = DIST_DIR / "native"
        native_dst.mkdir(parents=True, exist_ok=True)
        shutil.copy2(NATIVE_SO, native_dst / "libnative.so")

    print(f"Assembled {DIST_DIR}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
