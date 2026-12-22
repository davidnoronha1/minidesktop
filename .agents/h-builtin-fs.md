# Task: optional built-in filesystem capability in aerogel (repo /home/david/Projects/aerogel)
Read section 6 of .agents/followups.md (in minidesktop) and do it, in aerogel ONLY: do not edit
minidesktop (porting md-pdf is a later task). Read first: docs/files.md, docs/daemon.md,
docs/platform.md, CLAUDE.md, src-zig/files/grants.zig, pdf/native/src/main.zig (in minidesktop,
read only; it is what this replaces), how bridge.zig dispatches native functions and how the
daemon sandboxes its per-app worker.
This is security sensitive. Required, each with a test that tries to break it:
- off unless the app's config opts in; each function still needs to be in permissions.functions
- every path is resolved and must be inside the configured roots: `..`, absolute paths outside,
  symlinks pointing outside (also as a middle component), a path swapped after the check
  (open with no-follow, then verify what you opened), non-regular files
- read-only roots cannot be written; Save As never overwrites unless asked, and writes are atomic
- works standalone and in the daemon; OS calls only in src-zig/platform/
Document the function names, arguments, results and config in docs, with a small JS example.
Then: zig build test; cross-compile the four targets; say what you did not verify.
