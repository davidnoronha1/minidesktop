# Minidesktop Manifest

Dependency inventory for the Linux target. Basic POSIX facilities are omitted; only notable kernel interfaces and Linux-specific behavior are listed. Native linkage details of the `aerogel/` submodule are documented in `aerogel/MANIFEST.md`.

## 1. Linux APIs / Kernel Interfaces

### Wayland (raw wire protocol, no libwayland)
- Used by `md-layer-proxy` (`wlproxy`), `md-wallpaper`, `md-lock`.
- Protocols: core Wayland (`wl_display`, `wl_registry`, `wl_compositor`, `wl_surface`, `wl_region`, `wl_shm*`, `wl_output`, `wl_seat`, `wl_pointer`, `wl_keyboard`), `xdg-shell`, `xdg-decoration`, `linux-dmabuf`, `viewporter`, `cursor-shape`, `wlr-layer-shell`, `ext-session-lock-v1` (lock).
- Compositor socket at `$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY` (or inherited `WAYLAND_SOCKET` fd for lock).
- Runtime expects a niri-like compositor with layer-shell/screencopy support (`wlr-screencopy`, `wlr-layer-shell` documented requirements; `wlr-virtual-pointer` for wlproxy live tests only).

### D-Bus
- **Session bus**: StatusNotifier tray (`org.kde.StatusNotifierWatcher`, `StatusNotifierHost`, `StatusNotifierItem`, `com.canonical.dbusmenu`).
- **System bus**: BlueZ (`org.bluez` `Adapter1`, `Device1`, `AgentManager1`, `Battery1`, `org.freedesktop.DBus.ObjectManager`).
- Via libdbus (`dbus-1`); no libsystemd/sd-bus, no polkit.

### Filesystems & device interfaces
- **`/proc`**: `/proc/stat`, `/proc/meminfo`, `/proc/<pid>/{stat,statm,smaps_rollup,cmdline,comm}`, `/proc/self/exe`, `/proc/self/autogroup`, `/proc/<pid>/fd/<fd>` (sysinfo, archive, wallpaper, launcher).
- **`/sys`**: `power_supply`, `firmware/acpi/platform_profile`, `backlight`, `leds`, `hwmon`, `drm`, `devices/system/cpu`, `devices/platform/asus-nb-wmi`, `bus/pci/drivers/nvidia`, `dev/char/<major>:<minor>/device/drm/*`.
- **`/dev`**: `/dev/fuse`, `/dev/dri/{renderD*,card*}`, `/dev/udmabuf`, `/dev/nvidia0`, `/dev/nvidiactl`, `/dev/null`.
- **inotify**: NVIDIA device nodes, Pulse/audio socket dirs, Tailscale socket dir, keyboard brightness file.
- **netlink KOBJECT_UEVENT**: backlight, power supply, LED change events.
- **memfd + seals** (`F_ADD_SEALS`, `SEAL_SHRINK`): wallpaper/lock shared-memory buffers.
- **DMA-BUF / udmabuf / DRM ioctls**: wallpaper buffers, `DMA_BUF` sync, udmabuf ioctl, drop DRM master (`IO('d',0x1f)`); no libdrm/KMS API.
- **openat2** (`RESOLVE_BENEATH|RESOLVE_NO_SYMLINKS`), **statx** (incl. `STATX_FORCE_SYNC`, `AT_EMPTY_PATH`), `O_PATH`/`O_NOFOLLOW`/`O_DIRECTORY`, `ftruncate`, `mmap/munmap`, `flock/fcntl`, `close_range`, `dup2/dup3`, `umask`.
- **Process**: `fork`, `setsid`, `getsid`, `waitpid`, `kill`, `pidfd_open`.
- **prctl / mlock**: lock auth worker `PR_SET_DUMPABLE=0`, `mlock`, `close_range`.
- **sched / autogroup**: wallpaper writes `19` to `/proc/self/autogroup` and `sched_setscheduler(SCHED_IDLE)`.

### Sockets / IPC
- **AF_UNIX** sockets: proxy listen/control/upstream, datagram control socket, `SOCK_SEQPACKET` PAM auth channel, Pulse connect check, niri IPC, Tailscale local API; **SCM_RIGHTS** fd passing.
- **Niri IPC** (`$NIRI_SOCKET`, JSON lines): `EventStream`, `Windows`, `Workspaces`; actions `FocusWorkspace`, `FocusWindow`, `CloseWindow`, `MaximizeColumn`, `ToggleOverview`, `Spawn`.
- **Tailscale local API**: `/run/tailscale/tailscaled.sock` (`/localapi/v0/status`, `/localapi/v0/watch-ipn-bus`).
- **Bluetooth RFCOMM** (`AF_BLUETOOTH`, `BTPROTO_RFCOMM`): Nothing/CMF earbud battery protocol.

### Auth / input / graphics
- **PAM**: `pam_start("login", ...)`, `pam_authenticate`, `/etc/pam.d/login` (lock).
- **libxkbcommon** keymaps/modifiers + XKB Compose tables (lock).
- **Cairo / FreeType** text rendering (lock).
- **EGL / OpenGL ES 3 / GBM** — `md-wallpaper` only, loaded with `dlopen` when it draws a shader.
- **PulseAudio / PipeWire**: via `pactl` subprocess + inotify on `$XDG_RUNTIME_DIR/pulse/native`; optional `wpctl`; no libpulse/libpipewire.
- **NVIDIA user-space**: `/dev/nvidia*` inotify + `nvidia-smi` queries.
- **udev rules**: ASUS keyboard/GPU sysfs controls installed by `bar/Makefile`; no libudev.
- **Screen capture**: `md-record` uses Chromium `getDisplayMedia` (PipeWire/ScreenCast portal indirectly); `md-record --record-area` uses `slurp` + `wf-recorder`.

### Not used
No X11/XCB, cgroups v2, fanotify, epoll, eventfd/signalfd/timerfd, io_uring, seccomp, landlock (in minidesktop code; aerogel sandbox is inside the submodule), libsystemd, libudev, libpulse/libpipewire, libwayland, libdrm/KMS API.

---

## 2. Libraries and Header Files Linked Against

| Component | Libraries / Headers | Notes |
|---|---|---|
| All Zig executables | **libc** (`link_libc = true`) | Standard builds |
| `md-shared` | **dbus-1** via `@cInclude` `src/dbus/libdbus.h` → `<dbus/dbus.h>`; libc | Lazy: linked only for consumers selecting tray/sysinfo |
| `md-bar` | libc; **dbus-1** transitively via `md-shared` | Needs D-Bus dev package (`dbus-devel`/`libdbus-1-dev`) + `pkg-config` |
| `md-chat`, `md-dialog`, `md-launch` | libc; `aerogel` + `md-shared` modules | `md-shared` includes `niri` for windows; chat uses std HTTP/TLS (no external TLS library) |
| `md-archive` | libc, **libc++ runtime** (`link_libcpp`), `pthread`, `dl`, **libfuse3** via `pkg-config --cflags fuse3` + `linkSystemLibrary("fuse3")`; headers `<fuse_lowlevel.h>`, `<pthread.h>`, `<sys/stat.h>`, `<dirent.h>`, `<fcntl.h>`; C shims `src/fuse_shim.c`, `src/shim.cpp`, `src/c_all.h`; vendored 7-Zip C/C++ | Static 7-Zip linkage (no `7z` CLI); FUSE mount helper |
| `md-wallpaper` | libc; `aerogel` `wayland` module (no libwayland); translate-C `src/gpu.h` (`<EGL/egl.h>`, `<EGL/eglext.h>`, `<GLES3/gl3.h>`, `<gbm.h>`) | Embeds `shaders/life.frag`; `dlopen`s EGL, GLESv2 and gbm for shaders. Its window loads `libmd-wallpaper-window.so` (libc, `aerogel/runtime/aerogel.zig`), which starts it |
| `md-lock` | **libcairo.so.2**, **libfreetype.so.6**, **libxkbcommon.so.0**, **libpam.so.0** located via `cc -print-file-name=...` + `addObjectFile`; hand-written `extern fn` declarations (no headers) | Embedded Inter WOFF2; mock PAM test swaps `libpam.so.0` |
| `md-layer-proxy` (`wlproxy`) | **No libc, no libwayland, no external libraries** | Pure Zig direct Linux syscalls; shares wire/socket code via `wayland` module |
| Transitive via `aerogel` module | **sqlite3** (`sqlite3.h` + `linkSystemLibrary`, libc host builds) | Every browser-based tool imports the aerogel module |
| Node side (build/dev only) | `preact`, `react`/`react-dom`→`@preact/compat`, `@preact/signals`, `@radix-ui/themes`, `lucide-preact`, `marked`, `highlight.js`, `katex`, `mermaid`, `mathjs`, `fuzzysort`, `dompurify`, `fontkit`, `idb`, `p-limit`, `nanotar`, `postcss`, `typescript`, `@preact/preset-vite` | All pure JS |
| Native npm (dev only) | `vite` → platform binaries `@esbuild/linux-x64`, `@rollup/rollup-linux-x64-gnu` | Dev server/HMR only; not used by production `build.ts` |
| Vendored assets | `pdf/vendor/pdfjs/`, `image-viewer/web/vendor/geotiff/`, `archive/vendor/7zip/` | Static JS/C/C++ |

No Rust/Cargo; no `dlopen`/`dlsym` usage in minidesktop scope.

---

## 3. Command Line Tools Used / Needed

### Build-time / install-time

| Tool | Used for |
|---|---|
| **zig** (`>= 0.17.1`) | Compile all native tools; default `$(HOME)/.local/bin/zig` |
| **bun** | `bun install`, frontend builds (`bun build.ts <app>`), `bun test`, `bun run typecheck`, workspace runs |
| **make** | Recursive builds/installs/tests |
| **pkg-config** | `archive` locates libfuse3 (`--cflags fuse3`); D-Bus dev discovery documented for `bar` |
| **cc** | `lock/build.zig` resolves runtime `.so` paths via `cc -print-file-name=` |
| **python3** | Archive/PDF/image-viewer/font/record/dialog/viewer/lock test harnesses |
| **vite**, **tsc** | Dev server and typecheck via `bun` scripts |
| **POSIX sh / bash + coreutils** (`install`, `cp`, `mv`, `rm`, `mkdir`, `sed`, `awk`, `grep`, `find`, `mktemp`, `tr`, `tail`, `tee`, `readlink`, `ln`, ...) | `install.sh`, `build_dist.sh`, `launch.sh`, Makefiles, tests |
| **sudo** | Install `md-archive.tap` into `/usr/libexec/thunar-archive-plugin`; udev rules into `/etc/udev/rules.d/` |
| **update-desktop-database**, **xdg-mime** | Register archive desktop entry / default MIME apps |
| **udevadm** | Reload/trigger ASUS udev rules |
| **niri** | `make reload` spawns bar; live desktop tests |
| **git** | Initialize vendored submodules (`archive/vendor/7zip`, `aerogel`) |
| **dbus-run-session** | Bar integration tests on a private bus |
| **chromium** (or `$CHROMIUM`) | Headless browser tests |
| **tiffcp** | Image-viewer test fixture (LZW TIFF) |
| **pgrep**, **pkill**, **pidof**, **fusermount3** | Reload/stop helpers and archive tests |

### Runtime (feature-dependent)

| Tool | Used by / purpose |
|---|---|
| **niri** | Screenshots/logout/session actions; bar reload spawn; compositor IPC |
| **loginctl** | Suspend / reboot / poweroff |
| **swaylock** | Default lock command in `SessionCommands` (bar overrides with `md-lock -f`) |
| **pactl** | Long-running `pactl subscribe`, `pactl -f json list...`, volume/mute/default (wrapped by `timeout 3 env LC_ALL=C.UTF-8 LANGUAGE=`) |
| **wpctl** | Optional higher-quality volume steps; falls back to `pactl` |
| **brightnessctl** | Backlight and keyboard LED brightness |
| **rfkill** | Unblock Bluetooth when BlueZ reports `org.bluez.Error.Blocked` |
| **nvidia-smi** | GPU VRAM and per-process `pmon`; optional (wrapped by `timeout`) |
| **cliphist** | Clipboard history (`cliphist list`, `cliphist decode`) |
| **wl-copy** | Copy clipboard bytes (optionally `--type text/uri-list`); `wl-paste` documented for clipboard-history setup |
| **xdg-open** | File/URL opener fallback |
| **thunar** | Preferred file manager for mounted archives; falls back `xdg-open` |
| **md-dialog** | Dialog provider (password/forms/progress/folder picker) |
| **zenity**, **kdialog** | Fallback dialog/folder-picker tools |
| **xdg-user-dir** | Video directory (`xdg-user-dir VIDEOS`, fallback `$HOME/Videos`) |
| **slurp**, **wf-recorder** | `md-record --record-area` selection/recording |
| **notify-send** | Recording saved/failed notifications |
| **fusermount3** | FUSE mount/unmount helper (+ `/dev/fuse`) |
| **foot** or `$TERMINAL` | Launching `Terminal=true` desktop entries |
| **md-* tools** (`md-chat`, `md-lock`, `md-launch`, `md-bar`, `md-record`, `md-pdf`, `md-image-viewer`, `md-font`, `md-archive`) | Cross-invoked by launcher, session shortcuts, desktop/menu scripts |
| **md-layer-proxy**, **aerogel-prod** | Runtime binaries for browser-based tools (found via `AEROGEL_LAYER_PROXY`/`AEROGEL_DAEMON` or next to tool / `$PATH`) |
| **Chromium** | Browser engine for all tool windows/pages |
| **timeout**, **env** (coreutils) | Wrappers for `pactl`, `nvidia-smi`, desktop-entry `Path=` handling |

Explicitly not used: `ffmpeg`/`ffprobe` (only mentioned as optional manual MKV fix), `gst-launch`, `yt-dlp`, `curl`, `7z`/`zip`/`unzip`/`tar`/`gzip` CLIs, `pdftoppm`/`mutool`, `convert`/`magick`, `fc-list`, `upx`, `node`/`npm`, `zathura`, `grim`/`wayshot`, `busctl`/`gdbus`/`dbus-send`.

---

## 4. Folders / Folder Structure Depended On

### Project-local

| Path | Dependency |
|---|---|
| `aerogel/` (git submodule) | Required sibling; tools depend on `../aerogel`; expects `aerogel/zig-out/bin/{aerogel-prod,md-layer-proxy,aerogel-tool}`; build via `zig build runtime` |
| `archive/vendor/7zip/` | 7-Zip 26.06 submodule; C/C++ sources compiled into `md-archive` |
| `pdf/vendor/pdfjs/` | Vendored pdf.js `build/` + `web/` copied into dist |
| `image-viewer/web/` (screen.js, imageinfo.js, tiff.js, tiff-worker.js, layouts.js, `vendor/geotiff/`), `public/` | Copied into `dist/` |
| `node_modules/` + `bun.lock`, `bunfig.toml`, `package.json` | Hoisted workspace deps; `katex/dist/fonts` for launch; `@fontsource-variable/inter` WOFF2 for lock |
| `md-shared/` | Shared Zig modules + UI helpers (`ui/{capabilities,files,signals,clipboard}.ts`) + JS tests |
| `ui/` (shared + per-app: `bar`, `chat`, `dialog`, `launch`, `image-viewer`, `pdf`, `font`, `record`, `wallpaper`) | Shared UI source; `ui/pdf/icon.svg`, `ui/image-viewer/icon.svg` |
| `viewers/` (`app.mk`, `launch.sh`, `test_launch.py`) | Shared viewer launcher/install rules |
| `tests/` (`cdp.py`, `headless_daemon.py`, `live_desktop.py`) | Headless Chromium/CDP harness |
| Per-tool build output | `{tool}/zig-out/bin/md-*`, `{tool}/.zig-cache`, `{tool}/dist`, `pdf/dist-ui`, `lock/dist/inter.woff2`, `dist/preview.png` |
| `launch/chromium-tabs/` | Browser extension folder for tabs mode and md-bar's tab volumes (`ws://127.0.0.1:47311/_hub/{tabs,tab-audio}`) |
| `bar/udev/99-md-bar-*.rules` | Installed to `/etc/udev/rules.d/` |
| `wallpaper/shaders/life.frag` | Embedded |
| `archive/md-archive.desktop`, `archive/md-archive.tap` | Desktop/tap install files |
| `*/md-*.desktop`, `*/aerogel.cfg.json` | Installed/copied desktop entries and app configs |
| `archive/src/c_all.h`, `fuse_shim.{c,h}`, `shim.cpp/h`; `md-shared/src/dbus/libdbus.h`; `wallpaper/src/gpu.h` | Translate-C / C-shim inputs |

### Installed paths

| Path | Contents |
|---|---|
| `${PREFIX:-$HOME/.local}/bin` (default `~/.local/bin`) | All installed binaries (`md-*`, viewer launchers, `aerogel-prod`, `md-layer-proxy`) |
| `$PREFIX/share/applications` | `.desktop` entries |
| `$PREFIX/share/icons/hicolor/scalable/apps` | Scalable app icons |
| `$PREFIX/share/<viewer-name>/` (`md-pdf`, `md-image-viewer`, `md-font`, `md-record`, `md-wallpaper`) | Viewer app assets (`app_dir = bin_dir/../share/<name>`) |
| `$PREFIX/share/licenses/md-lock/Inter.txt`, `$PREFIX/share/md-lock/night.png` | Lock assets/license |
| `/usr/libexec/thunar-archive-plugin/md-archive.tap` | Thunar archive plugin (sudo; `TAPDIR` override) |
| `/etc/udev/rules.d/99-md-bar-kbd.rules`, `99-md-bar-gpu.rules` | ASUS keyboard/GPU udev rules |

### Runtime / system directories

| Path | Use |
|---|---|
| `$HOME/.config/md-chat/provider.json` | Chat provider/model/API key config (hardcoded `HOME/.config`; also `NVIDIA_API_KEY`) |
| `$XDG_CONFIG_HOME` / `~/.config` | `mimeapps.list`, `gtk-3.0/settings.ini` (`gtk-icon-theme-name`), documented niri config binds |
| `$XDG_CACHE_HOME` / `~/.cache` | Thumbnails (`thumbnails/{normal,large,x-large,xx-large}/*.png`); `minidesktop/changes/<pid>/` |
| `$XDG_DATA_HOME` / `~/.local/share` | `.desktop`/icon dirs; `aerogel/md-launch/usage.json`; `aerogel/samples/sample.zip`; `applications/chrome-*-Default.desktop` shortcut repair; Chromium profile `aerogel/daemon-browser` |
| `$XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`), `/usr/share/pixmaps` | Icon/app search dirs (themes: Papirus, Papirus-Dark, Adwaita, breeze, Yaru, hicolor) |
| `$XDG_RUNTIME_DIR` (usually `/run/user/$UID`) | Wayland display socket; `pulse/native`; `aerogel/{daemon.sock,layer.sock}`; `minidesktop/archives/*` + `minidesktop/cache/*`; single-instance `<id>.pid`; `md-chat-handoff.json`; `md-record.pid`; `wayland-md-N` + `.lock` |
| `/tmp` fallbacks | Archive runtime base `/tmp/minidesktop-<uid>`; handoff/PID fallbacks; headless test dirs |
| `/etc/pam.d/login` | PAM policy checked before starting lock auth worker |
| `/run/tailscale/tailscaled.sock` | Tailscale local API; parent dirs watched with inotify |
| `/sys/class/{backlight,leds,power_supply,hwmon,drm}`, `/sys/devices/system/cpu`, `/sys/devices/platform/asus-nb-wmi`, `/sys/class/leds/asus::kbd_backlight` | Sysinfo inputs / udev rule targets |
| `/proc/stat`, `/proc/meminfo`, `/proc/<pid>/*` | Sysinfo and record stop verification |
| `/dev/fuse`, `/dev/dri/*`, `/dev/udmabuf`, `/dev/nvidia*` | FUSE archive, wallpaper dmabuf, GPU info |
| `/usr/include/gbm.h`, `/usr/include/EGL/egl.h`, `/usr/include/GLES3/gl3.h` | Needed to build `md-wallpaper` |
| `$HOME/Videos` (or `xdg-user-dir VIDEOS`) | Recording output |

### Key environment variables

`HOME`, `PREFIX`, `BINDIR`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_DATA_HOME`, `XDG_DATA_DIRS`, `XDG_RUNTIME_DIR`, `XDG_CURRENT_DESKTOP`, `WAYLAND_DISPLAY`, `WAYLAND_SOCKET`, `NIRI_SOCKET`, `PATH`, `TERMINAL`, `PULSE_SERVER`, `LC_ALL`/`LC_CTYPE`/`LANG`, `TMPDIR`, `DBUS_SESSION_BUS_ADDRESS`, `DBUS_SYSTEM_BUS_ADDRESS`, `AEROGEL_DAEMON`, `AEROGEL_LAYER_PROXY`, `MD_BAR_PROXY`, `AEROGEL_DEV_URL`, `NVIDIA_API_KEY`, `PRODUCTION`, `ZIG`, `OPTIMIZE`, `AEROGEL_OPTIMIZE`, `SKIP_AEROGEL_BUILD`, `RAR`, `PYTHON`, `CHROMIUM`.
