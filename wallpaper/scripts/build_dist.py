#!/usr/bin/env python3
"""Assemble the dist/ bundle from web/ and aerogel.cfg.json."""

from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parent.parent
WEB_DIR = ROOT / "web"
DIST_DIR = ROOT / "dist"


def main() -> int:
    if DIST_DIR.exists():
        shutil.rmtree(DIST_DIR)
    DIST_DIR.mkdir(parents=True, exist_ok=True)

    for name in (
        "index.html",
        "md-wallpaper.css",
        "md-wallpaper.js",
        "library.js",
        "thumbs.js",
        "viewer.js",
        "wallpaper.js",
        "imageinfo.js",
        "swaybg-math.js",
        "backends.js",
        "manifest.json",
        "icon.svg",
    ):
        shutil.copy2(WEB_DIR / name, DIST_DIR / name)

    shutil.copy2(ROOT / "aerogel.cfg.json", DIST_DIR / "aerogel.cfg.json")

    print(f"Assembled {DIST_DIR}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
