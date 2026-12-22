Ground rules (both agents)
- Read /home/david/Projects/minidesktop/WL_PROXY_DESIGN.md in full first. It is the spec. If the code or a test proves it wrong, say so in your report; don't silently diverge.
- Other sessions are working in these repos. Touch only the files your task names. Never run git stash, reset, checkout, clean or rebase.
- Don't commit or push, and don't touch git config. The lead verifies and commits.
- No sudo, no system package installs.
- This is the user's live niri desktop. Never edit ~/.config, never restart or signal niri, waybar, or any browser or aerogel daemon you didn't start. Kill only PIDs you started, by PID; never pkill/killall.
- Test Chromium only with a throwaway --user-data-dir in a mktemp directory. Never use the user's profiles or $XDG_DATA_HOME/aerogel.
- Zig is 0.17.1; its std differs from older versions, so read the std source in `zig env`'s std_dir instead of guessing.
- Final report: files changed, exact commands run with their real output, what failed, what is untested. Don't claim anything you didn't run.
