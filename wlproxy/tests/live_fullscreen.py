#!/usr/bin/env python3
"""Live test: unset_fullscreen (Esc, F11, JS exitFullscreen) must reply with
synthetic fullscreen configure and settle without looping.
"""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _harness import Session

HTML = b"""<!doctype html><meta charset=utf-8><title>FullscreenTest</title><link rel=manifest href=/m.manifest>
<style>html,body{margin:0;height:100%;background:#1e293b;color:#fff;font:16px sans-serif}
body{box-sizing:border-box;border:4px solid #0ff}</style>
<button id="fs">fs</button>
<script>
document.addEventListener('keydown', e => { window.__lastKey = e.key; });
</script>"""


def main():
    proxy = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "zig-out", "bin", "md-layer-proxy")
    tag = sys.argv[2] if len(sys.argv) > 2 else "fs"
    want_w, want_h = (int(x) for x in (sys.argv[3] if len(sys.argv) > 3 else "360x260").lower().split("x"))

    conf = f"chrome-* layer=top anchor=top,right size={want_w}x{want_h} margin=20,20,0,0 exclusive=0 keyboard=on-demand\n"
    sess = Session(proxy, tag, conf, HTML)
    failures = []

    def check(name, ok, detail=""):
        print(f"[{tag}] {'PASS' if ok else 'FAIL'}: {name}" + (f" ({detail})" if detail else ""))
        if not ok:
            failures.append(f"{name}: {detail}")

    try:
        sess.start(launch_wait=3.0)
        sid = sess.attach_widget()

        dims_before = sess.eval_js(sid, "[innerWidth,innerHeight]")
        check("initial exact size", dims_before == [want_w, want_h], str(dims_before))

        # Send Escape (tap and hold) and F11 via CDP.
        for key, code, vk in [("Escape", "Escape", 27), ("F11", "F11", 122)]:
            sess.call("Input.dispatchKeyEvent", sid, type="rawKeyDown", key=key, code=code, windowsVirtualKeyCode=vk)
            if key == "Escape":
                time.sleep(1.2)
            sess.call("Input.dispatchKeyEvent", sid, type="keyUp", key=key, code=code, windowsVirtualKeyCode=vk)
            time.sleep(0.6)

        # Also attempt JS exitFullscreen() (safe no-op if not element-fullscreen).
        js_res = sess.eval_js(sid, "(async()=>{try{if(document.fullscreenElement)await document.exitFullscreen();return 'ok';}catch(e){return String(e);}})()")
        print(f"[{tag}] INFO: JS exitFullscreen -> {js_res}")
        time.sleep(1.0)

        # Verify widget settled at exact configured size and still lives on top layer.
        dims_after = sess.eval_js(sid, "[innerWidth,innerHeight]")
        dmode_after = sess.eval_js(sid, "['standalone','fullscreen','browser'].find(m=>matchMedia(`(display-mode:${m})`).matches)")
        check("size unchanged after Esc/F11/exitFullscreen", dims_after == [want_w, want_h], f"after={dims_after}")
        check("still in fullscreen display-mode", dmode_after == "fullscreen", f"mode={dmode_after}")

        layers = sess.niri_msg("layers")
        wins = sess.niri_msg("windows")
        check("still listed in niri msg layers", "md-widget" in layers, layers.strip().replace("\n", " | "))
        check("still absent from niri msg windows", "FullscreenTest" not in wins, wins.strip().replace("\n", " | "))
        check("proxy still alive", sess.proc.poll() is None)

        rc, sock_gone = sess.close_browser()
        check("browser exited cleanly", rc == 0, f"rc={rc}")
        check("proxy socket removed", sock_gone)

        lines = sess.proxy_log_lines()
        unset_lines = [l for l in lines if "unset_fullscreen" in l]
        synth_lines = [l for l in lines if "synth configure" in l]
        swallowed = [l for l in lines if "swallowed synth ack_configure" in l]
        cfg_lines = [l for l in lines if "layer_surface#" in l and " configure " in l]

        print(f"[{tag}] INFO: unset_fullscreen={len(unset_lines)} synth_configure={len(synth_lines)} swallowed_acks={len(swallowed)} real_configures={len(cfg_lines)}")
        for l in unset_lines + synth_lines + swallowed:
            print(f"[{tag}]   {l}")

        check("no synthetic configure loop", len(synth_lines) <= 10, f"count={len(synth_lines)}")
        check("every synthetic configure was acked or bounded", len(swallowed) <= len(synth_lines), f"swallowed={len(swallowed)} synth={len(synth_lines)}")
        check("no real layer_surface reconfigure loop", len(cfg_lines) <= 2, f"count={len(cfg_lines)}")
    finally:
        sess.cleanup()

    if failures:
        print(f"[{tag}] FAILED ({len(failures)} checks)")
        sys.exit(1)
    print(f"[{tag}] ALL CHECKS PASSED")


if __name__ == "__main__":
    main()
