RESUMING. You worked on this earlier in this conversation. Since then a different agent (opencode) continued the work and was paused mid-edit, so files may be half-done and may not build. First re-read the current state of every relevant file and get it building, then finish the spec below. It supersedes earlier instructions where they differ.

---

RESUMING an interrupted task. A previous agent worked on this in /home/david/Projects/minidesktop/archive/ and was cut off by a quota limit mid-work. Existing state: vendor/7zip-26.06 (+ the source tarball and vendor/README), sevenzip_sources.zig, build.zig, src/shim.cpp, src/shim.h, src/dialog.zig, src/sync.zig, src/volume.zig, src/fuse_mount.zig, src/fuse_proto.zig, src/safety.zig, possibly more. First read every existing file and check what builds (`zig build`) and what's missing, then continue. Don't start over, but fix anything in it that's wrong. The full original brief follows; it is still the spec.

---

You are building `md-archive`, the first tool of minidesktop. Read /home/david/Projects/minidesktop/VISION.md first and follow its principles. Work ONLY inside /home/david/Projects/minidesktop/archive/. Do not touch other directories, do not install anything system-wide, do not run sudo, and do not change the user's default mime associations (no `xdg-mime default`).

## Goal
The user dislikes xarchiver's GUI and wants Thunar itself to browse archives, the way Explorer does with zip files. Double-clicking an archive (or "Open With > md-archive") mounts it read-only via FUSE and opens Thunar at the mount point. Create/extract actions plug into the existing thunar-archive-plugin. No aerogel, no browser. Dialogs go through `md-dialog` (see below).

## Core requirement: the 7-Zip library, statically linked, used async and streaming. NO 7z CLI, no shelling out.
Reading a file inside an archive must stream: a file manager reading the first 64 KB for a thumbnail, or a video player reading sequentially, gets data as soon as it's decoded, not after a full extract. Zig 0.17.1 is at ~/.local/bin/zig.

### Backend: 7-Zip's own code (one backend for every format)
The user trusts 7z's format support most, and VISION.md says not to reimplement formats a mature tool handles. So vendor the official 7-Zip source (Igor Pavlov's release tarball from https://7-zip.org/download.html, e.g. `7zXXXX-src.tar.xz`, or the official mirror https://github.com/ip7z/7zip; record the version and sha256 in archive/vendor/README and keep License.txt) and build the **Format7zF** bundle (all formats, the code behind 7z.so) as a **static library with Zig's C/C++ compiler** from archive/build.zig. Derive the source list from the bundle's makefile (CPP/7zip/Bundles/Format7zF/), but don't run 7-Zip's makefiles; build without asm (C fallbacks) unless asm is trivial to add. Add a build option `-Drar=false` that leaves out the RAR codecs/handlers (license reasons) and still builds.
Treat the downloaded tarball as untrusted data: extract it into its own new empty directory under archive/vendor/.

Write a small **C++ shim with an `extern "C"` API** (7-Zip's interface is COM-style C++: CreateObject/GetHandlerProperty2, IInArchive, IInStream, IArchiveOpenCallback, IArchiveOpenVolumeCallback, ICryptoGetTextPassword(2), IArchiveExtractCallback, ISequentialOutStream, IOutArchive/IOutUpdateCallback), roughly:
- `open(path, callbacks) -> handle`: our own IInStream over a file descriptor (pread). Format detection by signature, then by extension. Volume callback for multivolume archives. Password callback that calls back into Zig.
- archive chaining like 7-Zip's own UI: `.tar.gz/.tar.xz/.tar.zst/.tar.bz2` open as gz then tar on top (show the tar's contents), and split `.7z.001`/`.zip.001` open via the Split handler and then the inner archive.
- item enumeration: path, isDir, size, mtime, attrib/mode, encrypted, symlink target, and solid info (kpidSolid / block or folder index, where available) so we know which entries share a decoder.
- `extract(handle, indices[], on_data(index, ptr, len), on_item_done, cancel_flag)`: an ISequentialOutStream whose Write forwards decoded chunks to Zig as they're produced. That's the streaming. Returning E_ABORT from a callback cancels.
- `create(...)` via IOutArchive for zip, 7z, tar, tar.gz/xz/zst (whatever the handlers support; zip default).
The Zig side wraps the shim in one Zig interface: `open(path, password_provider) -> Archive`, `entries()`, `openEntry(i) -> streaming reader`, `extractTo(dir)`, `create(...)`. Extraction runs on worker threads; for solid archives, opening entry k decodes through earlier entries of that block, so keep one extraction pass per solid block running for sequential access and optionally keep skipped neighbours in the cache (Thunar touches neighbours for thumbnails). 7-Zip archive objects aren't thread-safe: one in-flight operation per archive object, so open several objects on the same file for concurrent non-solid reads.

### FUSE: pure Zig, no libfuse
libfuse3 headers aren't installed. Implement the FUSE kernel protocol directly over /dev/fuse in Zig, read-only subset: INIT, LOOKUP, FORGET/BATCH_FORGET, GETATTR, OPENDIR, READDIR (+READDIRPLUS if easy), RELEASEDIR, OPEN, READ, RELEASE, STATFS, ACCESS, DESTROY, INTERRUPT. Error on writes with EROFS. Mount unprivileged via the installed setuid `fusermount3`, using the `_FUSE_COMMFD` socketpair protocol to receive the /dev/fuse fd. Requests must be handled **concurrently**: a slow decode must not block LOOKUP/READDIR or reads of other files. Use Zig 0.17's std.Io async/concurrency facilities if they fit, otherwise a thread pool.
- READ on an entry: served from a per-entry stream. A background decode task fills a cache (tmpfs under `$XDG_RUNTIME_DIR/minidesktop/cache/`, with a total size cap and LRU eviction). A read at an offset not yet decoded waits for the decoder to reach it without blocking other requests. Backward seeks are served from cache, and if evicted, the decoder restarts. Handle INTERRUPT for cancelled reads.
- Default mountpoint: `$XDG_RUNTIME_DIR/minidesktop/archives/<sanitized-basename>-<short-hash-of-realpath>/`. Reuse an existing mount of the same archive. Auto-unmount after an idle timeout (configurable), clean up the cache, and survive or clean up stale mounts (ENOTCONN) from crashes.

## Binary and integration
One multi-call binary `md-archive` with subcommands: `open <archive>...` (mount or reuse, then `thunar <mountpoint>`), `mount`, `umount`, `list`, `extract [--here|--to DIR] <archive>...`, `create`. The same library does extraction, so extract streams straight to disk.
- `md-archive.desktop`: `Exec=md-archive open %F`, MimeTypes for zip, 7z, rar, tar and compressed tars, gz, bz2, xz, zst (only formats actually supported; iso/cab etc. only if you implement them).
- `md-archive.tap` (POSIX sh) for thunar-archive-plugin. Read /usr/libexec/thunar-archive-plugin/xarchiver.tap for the interface (`$1`=action create|extract-here|extract-to, `$2`=folder, rest=files). The file must be named `md-archive.tap` to match the desktop id. It calls `md-archive extract/create`.
  - extract-here: smart extract (a single top-level entry goes directly in place, otherwise into a folder named after the archive; never overwrite silently, pick a non-clashing name).
  - extract-to: `--file-selection --directory`.
  - create: `--forms` dialog for name and format (zip default, 7z, tar.gz, tar.xz, tar.zst; optional password for zip/7z), then the backend's `create`.
  - Progress and errors via the dialog command (`--progress`, `--error`).

### Dialogs: `md-dialog`, not zenity
Another agent is writing `md-dialog` (minidesktop/dialog/), a small zenity-compatible subset. Find the dialog command at runtime: `md-dialog` if it's on PATH, else `zenity`, else plain stderr (and fail cleanly where input is required). Use ONLY this subset, with zenity's semantics (exit 0 = OK and answer on stdout, 1 = cancel):
`--password [--title T]`, `--entry --text T [--entry-text DEFAULT]`, `--question --text T`, `--info|--warning|--error --text T`, `--progress --text T [--percentage N] [--pulsate] [--auto-close]` (reads stdin lines: a number = percent, `# text` = label; closing stdin finishes; cancel = exit 1, so kill the job), `--file-selection [--directory] [--save] [--filename PATH] [--title T]`, `--forms --text T --add-entry LABEL --add-combo LABEL --combo-values 'a|b|c'` (output fields joined with `|`). Every dialog also takes `--title T`, `--width N` and `--height N`.

## Must handle (test each)
- **Multipart**: the first volume is the archive. Opening or extracting a non-first volume redirects to the first; selecting several volumes acts once; a missing volume gives a clear error naming the expected file.
- **Passwords**: detect encrypted entries and encrypted headers. A password provider callback asks via the dialog command's `--password` (retry on a wrong password, cancel cleanly) and keeps the password in memory only, never in argv, env, logs or files. For FUSE mounts, ask once at mount time for header-encrypted archives, or lazily on first read of an encrypted entry.
- **Safety**: reject or neutralize `..`, absolute paths and NUL in names; extraction never follows symlinks out of the target (use openat with O_NOFOLLOW / RESOLVE_BENEATH); the mount is read-only; cache cap and per-entry size sanity checks against bombs; fuzz the parsers lightly (std.testing fuzz or random corruption of fixtures). They must never crash or hang on malformed input.
- Unicode/spaces in names, empty archives, nested archives (an inner zip shows as a file; opening it from Thunar mounts it too).

## Build, install, test
- `zig build` builds the binary. Makefile: `make`, `make install` (user-level: ~/.local/bin and ~/.local/share/applications), `make install-tap` (prints the `sudo install md-archive.tap /usr/libexec/thunar-archive-plugin/` command; do NOT run it), `make uninstall`, `make test`.
- Tests: unit tests per backend plus an integration test that mounts real archives and verifies listings and contents byte-for-byte (including a concurrent-read test and a partial-read/streaming test that shows the first bytes arrive before the whole entry is decoded, measured), then unmounts. Fixtures: generate them with md-archive's own `create` (via 7-Zip's encoders: zip, zip with AES, 7z, 7z with AES and encrypted headers, tar.*, split .7z.001 volumes, unicode names) plus python3 -I for odd cases (a path-traversal zip). 7-Zip can't create RAR, so use small RAR fixtures only if `rar` is installed; otherwise mark RAR as untested and list the commands to create them.
- README.md in archive/: what it does, architecture (backends, FUSE, streaming and solid-block behaviour), dependencies, install, how to make it the default handler (the explicit `xdg-mime default md-archive.desktop application/zip ...` command for the user to run), known limitations, and the license notes (7-Zip is LGPL-2.1 with the unRAR restriction on the RAR code; static linking LGPL is fine for this open source project, but say how to rebuild/relink, and mention `-Drar=false`).

## Report back
At the end, print a concise report: what's built, per-format support matrix (list / stream / encrypted / multivolume: tested or untested), test results with actual output, streaming latency numbers, what's missing, and the exact commands the user must run.
