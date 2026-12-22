# Notes

## Launcher files: grants or FileSystemFileHandles? (2026-12-23, not decided)

Aerogel hands launcher files to pages as file grants (`/_aerogel/file/<token>`). They could be
real `FileSystemFileHandle`s on Chromium, which are lazy (slice reads, repeated reads, write back).

- Blobs don't fit: they are held in memory and read once.
- JS can't make a handle from a path. It comes from a picker, a drop, or `launchQueue` in an
  installed app. `aerogel app --file` already gets one through `launchQueue`.
- Limits: needs an installed app with `file_handlers`, launch-time files only, Chromium only, and
  the browser controls the permissions (no forced read-only).
- A handle-shaped JS object over grants works everywhere, but `getFile()` would have to download
  the whole file to return a real `File`.

**To try:** call CDP [`PWA.launchFilesInApp`](https://chromedevtools.github.io/devtools-protocol/tot/PWA)
from the daemon. Check that a handle reaches `launchQueue`, and what prompts appear on open and
save. Neither is tested. If there are no prompts, launcher files could drop grants on Chromium.

## Blob expiry

Expired blobs are swept only when a page connects (`aerogel/src-zig/bridge/blobs.zig`), so a
long-running page that never fetches some keeps them in memory past the 5 minutes. A sweep on each
new blob would fix it.
