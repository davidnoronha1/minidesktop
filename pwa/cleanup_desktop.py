"""Retire Chromium desktop registrations replaced by the project launcher."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def update_associations(path, old_ids, desktop_id, mime_types):
    if not path.is_file():
        return
    original = path.read_text()
    lines = []
    group = ""
    for line in original.splitlines(keepends=True):
        stripped = line.strip()
        if stripped.startswith("["):
            group = stripped
        if group in ("[Default Applications]", "[Added Associations]", "[Removed Associations]"):
            mime, sep, value = stripped.partition("=")
            entries = value.rstrip(";").split(";")
            if sep and old_ids.intersection(entries):
                kept = []
                for entry in entries:
                    if entry in old_ids:
                        if mime not in mime_types or group == "[Removed Associations]":
                            continue
                        entry = desktop_id
                    if entry not in kept:
                        kept.append(entry)
                if kept:
                    lines.append(f"{mime}={';'.join(kept)};\n")
                continue
        lines.append(line)
    updated = "".join(lines)
    if updated == original:
        return
    # Follow an existing symlink, as used by some dotfile managers.
    path = path.resolve()
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as temporary:
        try:
            temporary.write(updated)
            temporary.close()
            shutil.copymode(path, temporary.name)
            os.replace(temporary.name, path)
        finally:
            Path(temporary.name).unlink(missing_ok=True)


def main():
    desktop, launcher, app_id, public_data, profile, aerogel, browser = sys.argv[1:]
    desktop, launcher, public_data, profile = map(Path, (desktop, launcher, public_data, profile))
    if not re.fullmatch(r"[a-p]{32}", app_id):
        raise ValueError("Invalid Chromium app ID")
    app_ids = {app_id}
    if launcher.is_file():
        # Older releases used the same launcher path, including before the PWA migration.
        with launcher.open("rb") as old:
            contents = old.read(4096)
        previous = re.search(rb"^APP_ID='([a-p]{32})'$", contents, re.MULTILINE)
        if previous:
            old_id = previous[1].decode()
            app_ids.add(old_id)
            previous_profile = re.search(rb"^PROFILE='([^'\n]+)'$", contents, re.MULTILINE)
            if previous_profile:
                old_profile = Path(os.fsdecode(previous_profile[1]))
                if old_id != app_id or old_profile.resolve() != profile.resolve():
                    uninstall_previous(old_profile, old_id, aerogel, browser)
    old_ids = {f"chrome-{app}-Default.desktop" for app in app_ids}
    mime_types = {
        mime
        for line in desktop.read_text().splitlines()
        if line.startswith("MimeType=")
        for mime in line.removeprefix("MimeType=").split(";")
        if mime
    }
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    app_dirs = {public_data / "applications", desktop.parent}
    for folder in {config, *app_dirs}:
        for path in folder.glob("*mimeapps.list"):
            update_associations(path, old_ids, desktop.name, mime_types)
    for folder in app_dirs:
        if not folder.is_dir():
            continue
        for old_id in old_ids:
            (folder / old_id).unlink(missing_ok=True)
        if shutil.which("update-desktop-database"):
            subprocess.run(["update-desktop-database", str(folder)], check=True)


def uninstall_previous(profile, app_id, aerogel, browser):
    resources = profile / "Default/Web Applications/Manifest Resources" / app_id
    if not resources.is_dir():
        return
    registry = profile / "aerogel-web-apps.tsv"
    for line in registry.read_text().splitlines() if registry.is_file() else ():
        origin, _, installed_id = line.partition("\t")
        match = re.fullmatch(r"http://localhost:(\d+)/", origin)
        if installed_id == app_id and match:
            data_home = profile / "desktop-integration"
            data_home.mkdir(exist_ok=True)
            subprocess.run(
                [aerogel, "install-pwa", "--uninstall", "--profile", str(profile),
                 "--port", match[1], "--browser", browser],
                env=dict(os.environ, XDG_DATA_HOME=str(data_home)), check=True,
            )
            return
    raise RuntimeError(f"Could not identify the previous installation in {profile}")


if __name__ == "__main__":
    main()
