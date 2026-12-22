Task: add two generic hooks to aerogel so an external tool (md-layer-proxy) can attach to it. Work ONLY in the worktree /home/david/Projects/aerogel-browser-hooks (branch browser-hooks). Read its CLAUDE.md, docs/daemon.md and docs/platform.md first, and follow .agents/wlproxy-common.md (in /home/david/Projects/minidesktop).

aerogel must stay platform independent and must know nothing about Wayland, niri, layer shell or minidesktop. Don't use those words in code or docs.

Hook 1: browser wrapper
- A command the browser is run through: `<wrapper argv...> <browser path> <browser args...>`. Set by AEROGEL_BROWSER_WRAPPER, and by `aerogel daemon --browser-wrapper`. The flag wins. It is argv, never passed to a shell; define a simple splitting or list format and document it. Don't let an app's own config file set it: that would let an app run commands outside its sandbox.
- Applies everywhere a browser is spawned: the daemon, standalone mode, and the headless PWA install run only if that makes sense (justify the choice).
- A launcher that starts the daemon must pass it on. If a daemon is already running without the same wrapper, it can't be applied: report that clearly rather than ignoring it, and don't restart a daemon that is in use. Expose the active wrapper in the ping/list reply.
- The remote-debugging pipe descriptors must still reach the browser. A missing wrapper gives a clear error.

Hook 2: window identity
- The daemon's launch reply (and the client API) includes the window-system identity Chromium will use for that window when it is known (`chrome-<id>-Default` for PWA launches; absent for others), so a tool can match the window. Derive it from what Chromium reports or from the installed app ID, not from guesswork. If PWA.launch fell back to a plain window, the field must be absent.
- Keep the control protocol backward compatible.

Tests: unit tests for parsing and precedence; an integration check using a stub wrapper script that logs its argv and then execs the browser, in the daemon and standalone modes, with temporary HOME, XDG_DATA_HOME and XDG_RUNTIME_DIR so the user's own daemon is never touched. Run the full `zig build test` and the four cross-builds named in CLAUDE.md. Update docs/daemon.md.
