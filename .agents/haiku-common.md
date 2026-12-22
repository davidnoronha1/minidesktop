# Rules for every agent
- Zig is 0.17.1 (~/.local/bin/zig). Its std library differs a lot from older Zig: when unsure,
  READ the source (`zig env` shows std_dir). Do not guess APIs.
- Do only your task. Edit only the directory named in your task; other agents are working in
  other directories of the same repos.
- Commit your verified work with the global git identity, listing your paths explicitly
  (`git commit <paths>`; `git add` new files by name; never `git add -A`, `commit -a`, stash,
  reset or checkout of others' files). End the message with
  "Co-Authored-By: Claude Haiku 5.5 <noreply@anthropic.com>". DO NOT PUSH.
- No sudo, no package installs, no xdg-mime default, no writes to the real $HOME config.
- Kill only processes you started. Unmount only what you mounted. Prefer headless tests.
- If you cannot make something work, leave the tree building, and say exactly what failed.
  Never weaken or delete a test to make it pass.
- Final report: commits, commands run with their results, and what you did NOT verify.
- Another session owns wlproxy/, WL_PROXY_DESIGN.md, .agents/wlproxy-* and the
  aerogel-browser-hooks worktree/branch: do not touch any of them.
- Never write to the real ~/.local or ~/.config: use temporary HOME and XDG_* for installs and
  tests. No windows on the user's screen (headless; unset WAYLAND_DISPLAY and DISPLAY).
