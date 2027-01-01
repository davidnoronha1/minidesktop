# md-lock

A native Zig lock screen for a single-seat niri session. It draws the clock,
date, Caps Lock warning and password field over [procedural contours](draw.zig). The
bar launches `md-lock -f` directly. Neither swaylock nor a browser is involved.

![md-lock, drawn off-screen by `make preview`.](../docs/screenshots/lock.png)
*md-lock, drawn off-screen by `make preview`.*

## Build and try it

Use Zig 0.17.1, a C compiler, Linux-PAM, libxkbcommon, Cairo and FreeType
with WOFF2 support. The build embeds the same Inter font as the other tools.
Make runs Bun to install workspace dependencies if the font is missing.
Tests also need Python 3 and XKB data. The default build is Debug.
Use `make -C lock build PRODUCTION=1` for ReleaseSafe.

Run `make -C lock preview` to render the idle, typing with Caps Lock, and error
states into `lock/dist/{preview,portrait,failed}.png` without opening a display
or starting an authentication worker.

From the repository root on an existing Wayland desktop, try a nested window first.

```sh
make -C lock build
niri -c /dev/null -- "$PWD/lock/zig-out/bin/md-lock"
```

Close the nested niri window when you finish testing. Then run the tests and install.

```sh
make -C lock test
make -C lock install     # ~/.local/bin/md-lock
make -C lock reload      # rebuild and install; the next lock uses the new build
make -C bar install      # if updating the bar too
```

The target is Void Linux with a readable /etc/pam.d/login and ordinary
password authentication. Check your policy first. Multi-prompt authentication,
passwordless accounts and input methods requiring an external IME are unsupported.
The program needs Linux close_range and enough locked memory for a password
buffer in each process.

**Try it in a disposable or nested Wayland session first.** A crashed or
incompatible locker can leave that session locked. Save work before testing.
Run `md-lock` in the foreground. Verify a wrong password leaves the session
locked, then verify the right password works. Check your keyboard layouts,
every display, hotplug and suspend/resume before enabling automatic locking.
A failed locker may require ending the session from another TTY, losing
unsaved work.

Type the password and press Enter. Each typed character adds a masked dot, up to 20 visible dots.
Backspace removes the last Unicode code point. Escape, Ctrl+U, loss of keyboard
focus or 15 seconds without input clears the buffer. Enter ignores empty input.
Inputs longer than 511 UTF-8 bytes are rejected. Failed attempts incur a
1.5-second pause in addition to the system authentication delay.

## Enable on niri

Ensure ~/.local/bin is on niri's PATH. Replace the existing binding inside
`binds` and the existing top-level swayidle startup line in ~/.config/niri/config.kdl.
Restart the updated bar and start a fresh session for the startup command.
Keep just one swayidle instance.

```kdl
binds {
    Super+Alt+L hotkey-overlay-title="Lock the Screen" { spawn "md-lock" "-f"; }
}
spawn-sh-at-startup "swayidle -w timeout 300 'md-lock -f' timeout 600 'niri msg action power-off-monitors' before-sleep 'md-lock -f'"
```

The bar's Suspend action relies on the running before-sleep hook. Keep
[`swayidle -w`](https://man.archlinux.org/man/swayidle.1.en) so it waits
for the command. Sleep inhibitors have time limits. A failed or late lock
cannot guarantee a protected resume. Restore the previous bindings, hook
and bar action before removing md-lock with `make -C lock uninstall`.

## Security boundaries

- [session_lock](session_lock.zig) uses Aerogel's `wayland` module.
  [ext-session-lock-v1](https://wayland.app/protocols/ext-session-lock-v1)
  makes the compositor responsible for hiding all other surfaces and isolating
  input. Each configured output gets an opaque XRGB buffer. There is no
  fullscreen fallback. The daemon parent reports success only after the
  compositor's locked event. Unlock requires a successful outstanding
  authentication request and a final compositor round trip.
- [Keyboard.zig](Keyboard.zig) uses the compositor's XKB keymap, modifiers
  and Compose sequences. [draw.zig](draw.zig) sees only display state.
  Passwords never enter command lines, the bar, files or the desktop IPC API.
- [auth](auth.zig) forks a worker before opening the Wayland connection.
  It drops inherited descriptors, derives the account from the real UID,
  and calls [Linux-PAM](https://man7.org/linux/man-pages/man3/pam_authenticate.3.html)
  with the login service, the auth stack used by Void's swaylock policy.
  The [conversation](https://man7.org/linux/man-pages/man3/pam_conv.3.html)
  accepts one hidden prompt. This reauthenticates an existing session and
  does not start a login session. Do not install setuid or run with sudo.
- A private SOCK_SEQPACKET pair carries fixed-size password records and
  single-byte replies. Both processes disable dumpability and lock and
  erase their own password buffers. PAM owns its copies. The processes run
  under the same UID and assume a trusted compositor, account and PAM stack.
  Worker failure or disconnect never authorizes an unlock.
- [test.py](test.py) runs a private Wayland server. Production tests cover
  missing protocol support, readiness, refusal, resizing and output hotplug.
  Only the separate test binary linked to [mock PAM](tests/pam.c) receives test
  keystrokes. The tests verify rejection, worker failure and authenticated
  unlock. They cannot verify the machine's credentials or physical displays.
