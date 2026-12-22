Review of your Task 1 work: build and tests are good (76/76), and so is the live check. One design problem must be fixed before it can be committed. Do ONLY this fix now. Steps A/B (platform layer, non-blocking transfers) come in a later message. Same ground rules: work in /home/david/Projects/aerogel; no commits, pushes or git config; no sudo.

## Problem: implicit, over-privileged launch grants
`collectLaunchFiles` turns EVERY non-flag argv entry that names an existing regular file into a grant, and makes it read-write whenever the launcher can write the file (`.write = probe.can_write`). So an argument that isn't meant as a document (`--output notes.txt`, a config path, a positional parameter) silently gives the page write access to that file. Grants must be explicit and least-privilege.

## Required fix
1. Nothing is granted implicitly from argv. argv is passed through to the page unchanged, as launchArgs.argv.
2. **Zig client API**: `LaunchOptions` gets an explicit `files: []const LaunchFileRequest` with `{ path, access: enum { read, read_write } }`, defaulting to empty. The client still resolves each path against its own cwd and credentials (realpath, O_NOFOLLOW, regular file). If read_write is requested and the launcher can't write the file, it becomes read-only (report that in the result) rather than failing.
3. **CLI**: `aerogel launch --config X --file PATH` (read) and `--file-rw PATH` (read-write), both repeatable. Bare positional arguments are never granted.
4. **Optional app-level opt-in**, only if it's simple: an aerogel.cfg.json field (e.g. `"launch": { "grantArgFiles": "none" | "read" | "read_write" }`, default "none") letting an app's config say positional file arguments should be granted, at most at that access level. If you add it, document it, and test that the default is none.
5. The daemon side is unchanged: it re-stats and re-opens, rejects non-regular files, and scopes grants to the window.
6. Update tests: the argv-only case grants nothing; `--file` gives read; `--file-rw` gives write only when writable; dedup still works. Update docs/daemon.md and docs/files.md.

## Verify
`zig build`; `zig build test --summary all` (report the count); a quick live check that `--file` reaches launchArgs.files with read-only access, and that a bare positional file isn't granted.

## Report back
Concise: the API and CLI changes, files touched, test output.
