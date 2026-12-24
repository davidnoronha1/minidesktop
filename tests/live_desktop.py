"""After building Aerogel, dialog, bar and launch, run this in a Wayland session."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "aerogel/wlproxy/tests"))

import vpointer
from _harness import DEFAULT_PROXY, Session, stop_process


def wait_for(description, check):
    for _ in range(150):
        result = check()
        if result:
            print("PASS", description)
            return result
        time.sleep(0.05)
    raise RuntimeError(f"Timeout waiting for {description}")


def main():
    session = Session(DEFAULT_PROXY, "desktop", None, b"")
    clients = []
    daemon = str(ROOT / "aerogel/zig-out/bin/aerogel-prod")
    env = None

    def start(name, *args):
        log = Path(session.tmp) / f"{name}.log"
        with log.open("w") as output:
            p = subprocess.Popen([ROOT / name / "zig-out/bin" / f"md-{name}", *args],
                                 env=env, stdout=output, stderr=output)
        clients.append(p)
        return p

    def dialog():
        return next((w for w in json.loads(session.niri_msg("-j", "windows"))
                     if "md-dialog-" in (w["app_id"] or "") and w["is_floating"]
                     and w["layout"]["window_size"] == [400, 205]), None)

    def layers():
        return {layer["layer"]: layer["keyboard_interactivity"]
                for layer in json.loads(session.niri_msg("-j", "layers"))
                if layer["namespace"] == "md-widget"}

    try:
        session.env["WAYLAND_DISPLAY"] = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        session.start_niri()
        env = dict(session.env, NIRI_SOCKET=session.niri_sock, WAYLAND_DISPLAY=session.wl,
                   AEROGEL_DAEMON=daemon, AEROGEL_LAYER_PROXY=os.path.realpath(DEFAULT_PROXY))
        start("dialog", "--info", "--text", "Registration test", "--width", "400", "--height", "205")
        original = wait_for("dialog first, floating at 400x205", dialog)
        bar = start("bar")
        wait_for("bar on the top layer", lambda: layers().get("Top") == "None")
        log = Path(session.tmp) / "bar.log"
        wait_for("bar bridge authenticated", lambda: "Bridge client authenticated" in log.read_text())
        has_pointer, (width, height) = vpointer.probe(session.rt, session.wl)
        assert has_pointer
        # Readouts vary by hardware. Hover across the right side until one opens.
        def hover():
            for x in range(width - 55, width // 2, -24):
                vpointer.move(session.rt, session.wl, x, 15)
                if layers().get("Top") == "OnDemand":
                    return True
            return False

        wait_for("bar hover requests on-demand focus through the bridge", hover)
        vpointer.move(session.rt, session.wl, 5, height - 10)
        wait_for("popout gives up focus", lambda: layers().get("Top") == "None")
        stop_process(bar)
        wait_for("bar closes independently", lambda: not layers())
        start("bar")
        wait_for("bar registers again", lambda: "Top" in layers())
        start("launch")
        wait_for("launcher takes exclusive focus", lambda: layers() == {"Top": "None", "Overlay": "Exclusive"})
        assert dialog()["id"] == original["id"]
        print("PASS original dialog survives")
    finally:
        for p in clients:
            if p.poll() is None:
                stop_process(p)
        if env:
            subprocess.run([daemon, "daemon", "shutdown"], env=env, timeout=5)
        session.cleanup()


if __name__ == "__main__":
    main()
