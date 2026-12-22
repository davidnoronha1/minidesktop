# Paused agents (2026-12-21, ~20:00)

All agents were stopped mid-work. Code may be half-edited and might not build; each resume prompt says to re-check state first.

Resume with (run each from the directory shown, in the background, appending to its log):

```
opencode run --auto -m opencode/deepseek-v4.1-flash-free -s <session> \
  "Resuming after a pause. Re-check the current state of the files first (some edits may be half-done), then continue. The full spec is your first message in this session."
```

| Task | Directory | opencode session | Brief | Log |
|---|---|---|---|---|
| md-archive (7-Zip lib + pure Zig FUSE) | minidesktop/archive | ses_d670e891cffeIPp5xSULjAzJU9 | archive-resume.md | logs/archive-oc.log |
| md-dialog (core/UI split + web frontend) | minidesktop/dialog | ses_d670e8907ffev9lkFMm5sEzCHc | dialog-resume.md | logs/dialog-oc.log |
| aerogel daemon fixes (threads, memory, /tmp check) | aerogel-daemon (branch daemon-mode) | ses_d670e8900ffey19r4Yv1fG45ne | daemon-fixes.md | logs/daemon-fixes-oc.log |
| aerogel file capability + md-pdf range streaming | aerogel (branch file-capability) | ses_d6703b71cffet5Zv1q0J7T36kw | aerogel-files.md | logs/aerogel-files-oc.log |

Queued, not started:
- md-dialog floating fix, `dialog-floating.md`: run after the md-dialog task finishes (same session).
- Later: rebase daemon-mode onto file-capability; per-window file grants in the daemon (broker).

Agent order: agy first (quota was out until ~22:00), then opencode (DeepSeek), then Claude's own subagents.
Nothing is committed (no git identity configured).

## Update 2026-12-22: resumed on agy
agy's quota was back, so each task was resumed in its ORIGINAL agy conversation (keeping its context), with the prompt files run-*.md (header: "opencode continued after you, re-check state" + the spec):

| Task | Directory | agy conversation | Prompt | Log |
|---|---|---|---|---|
| md-archive | minidesktop/archive | ff982b7c-cb41-40cd-90d7-7942c5cee560 | run-archive.md | logs/archive-agy2.log |
| md-dialog (+ floating fix) | minidesktop/dialog | 3c3d608d-ca96-4fc2-9398-707ed7c7abbe | run-dialog.md | logs/dialog-agy2.log |
| daemon fixes | aerogel-daemon | b2e5457c-0050-4eca-9211-9299ba3992d1 | run-daemon.md | logs/daemon-fixes-agy.log |
| file capability + md-pdf | aerogel (file-capability) | c96ff5ce-9449-4418-8561-48d32218ea1f | run-files.md | logs/aerogel-files-agy.log |

Resume an agy one with: `agy -r <conversation> -p "<prompt>" --mode auto --effort high --add-dir ...`
The opencode sessions above are still there as a fallback.

## Update 2026-12-22 (later): submodules
- aerogel: .gitmodules uses relative URLs (../diskspace.git, ../gsnode.git); submodules initialized (commit b0e9dc9 on file-capability).
- minidesktop: aerogel is a submodule at aerogel/ (pinned b0e9dc9, branch file-capability, remote `local` = ~/Projects/aerogel; not on GitHub until pushed). md-pdf and md-dialog use .path = "../aerogel".
- minidesktop: 7-Zip is a submodule at archive/vendor/7zip (ip7z/7zip tag 26.06), replacing the vendored copy.
- minidesktop is a MONOREPO: every tool (archive, dialog, pdf, wallpaper, ...) is a plain folder in it, never its own repo or submodule. Only external dependencies (aerogel, 7-Zip) are submodules.
- When the md-wallpaper agent finishes: change wallpaper/build.zig.zon `../../aerogel` -> `../aerogel` (and README mentions), verify build + tests, then commit wallpaper/ in minidesktop.

## Status 2026-12-22
- Daemon fix (agy) verified live and committed in aerogel `file-capability`:
  e926c9f, b987faf, e7474ff, 105c7d8. daemon-mode branch and the
  aerogel-daemon worktree are removed. Native file-grant callbacks are per app.
  Still open (docs/daemon.md, Known Limitations): daemon-hosted apps get no
  FileGrants registry, and HTTP is handled synchronously on the loop thread.
- md-wallpaper committed (31f7878), with an e2e race fix and a preview layout fix.
- minidesktop's aerogel submodule is at 105c7d8 (0806647). The submodule URL
  is GitHub; `local` (~/Projects/aerogel) is only a faster fetch remote. A fresh
  clone needs file-capability pushed to GitHub first; the user hasn't approved that.

## Update 2026-12-22 (pushed, new agents)
- Pushed: aerogel `file-capability` to origin. Created a private GitHub repo,
  davidnoronha1/minidesktop, and pushed master. A fresh recursive clone works.
- agy agent: daemon file grants + non-blocking HTTP. Resumed conversation
  b2e5457c-0050-4eca-9211-9299ba3992d1, brief daemon-files.md,
  log logs/daemon-files-agy.log, working in ~/Projects/aerogel (uncommitted).
- agy agent: md-wallpaper on any Wayland compositor + X11 (new
  conversation), brief wallpaper-portable.md, log logs/wallpaper-portable-agy.log.

## Update 2026-12-22 (agy quota out again; on opencode)
- agy hit its 429 quota limit (reset about 4 h later); both agents moved to opencode DeepSeek.
- Daemon Task 1 (file grants): opencode session ses_d636869e0ffeePqoIhr1qw6QKW,
  log logs/daemon-files-oc.log. When it finishes: check it, then continue the SAME
  session with daemon-transfer.md (Task 2, the design the user approved: portable
  platform layer, non-blocking sliced transfers, one save worker on demand, and
  fixing the older macOS/Windows build errors).
- md-wallpaper portable: opencode, log logs/wallpaper-portable-oc.log.
- User rule: ALL of aerogel (not just the daemon) must be easy to port: OS calls only in
  src-zig/platform/ (aerogel-wide, grown from util/platform.zig). minidesktop may stay Linux-only.
- Task 1 done (76/76 tests passed; live check good). Not committed yet: it granted every
  positional file argument, read-write when writable. The fix-up is running in the
  same session (daemon-files-fix.md, logs/daemon-files-fix-oc.log). Then:
  verify, commit Task 1, continue the session with daemon-transfer.md (A, then B),
  and commit A and B separately.
- Task 1 + the explicit-grant fix committed in aerogel as 0318773 and pushed. Step A is
  running in the same session (logs/platform-stepA-oc.log). After verifying and committing
  A, send step B (daemon-transfer.md, the Task 2 section). Then update the submodule pointer.
- opencode's free limit is reached too (2026-12-22), so both tasks moved to Claude's own
  subagents: step A (platform layer) and md-wallpaper portable, which continues opencode's
  partial work (session/wayland/x11.zig; test count dropped from 22 to 10, to fix).
- Step A verified and committed as aerogel ebce7e2 (94/94 tests passed, 4 cross-builds,
  grep clean). Submodule bumped (3d1ee84). md-wallpaper portable committed (0822334).
  Step B running on the same Claude subagent as step A.
- Known pre-existing bug (not fixed yet): in standalone mode the aerogel process keeps
  running after its Chromium exits (it logs "shutting down" but doesn't exit).
- Step B committed as aerogel 48bea54 (106/106 tests passed; live: a stalled client doesn't
  block others). Submodule bumped. Open follow-ups: no HTTP keep-alive in the daemon;
  upload chunk writes and the first gzip still run on the loop thread; Windows/macOS
  compile-only; standalone doesn't exit when its Chromium exits; md-pdf still runs
  standalone, not through the daemon.
- Follow-ups (followups.md): the single agent was stopped after items 1,2,3,5,7,8 (aerogel
  cbea674..7919dc7, NOT yet verified or pushed; submodule not bumped). Now Haiku agents, one per
  area (haiku-common.md + h-*.md): h-exit (aerogel), h-wallpaper, h-fuse. Then in order:
  item 6 built-in fs (aerogel) -> 4 md-pdf daemon (+8 in pdf) -> 11 md-dialog; item 9 notes;
  item 10 std cleanup of wallpaper after h-wallpaper.
