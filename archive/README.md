# md-archive

FUSE archive mounter and streaming extractor for **minidesktop**.
Double-clicking an archive (or choosing **Open With > md-archive**) mounts it under `$XDG_RUNTIME_DIR/minidesktop/archives/` and opens Thunar at the mount point — no xarchiver GUI, no browser, no 7z CLI. Files can be added, changed, renamed and deleted there like in any folder.

## Changing archives

| Format | Mounted |
|---|---|
| `zip`, `7z`, `tar` | writable; unchanged entries are copied as they are |
| `tar.gz`, `tar.xz`, `tar.bz2` | writable; every save compresses the whole archive again, which is slow for big ones |
| `rar`, `tar.zst`, single `.gz`/`.xz`/`.bz2`/`.zst`, split archives | read-only (`EROFS`) |

Archives that are damaged, or that contain hard links, duplicate paths or unsafe paths, are read-only too, as are those whose file or folder you can't write to.

- **When it saves**: about 1.5 s after the last change, once no file is open for writing, and again when unmounting. `md-archive umount` returns after the save.
- **How it saves**: the new archive is written next to the old one and then renamed over it, so an interrupted save leaves the old one intact. This needs free space for a second copy.
- **Where unsaved changes are**: `~/.cache/minidesktop/changes/<pid>/`. If anything in the archive is encrypted, they are kept in memory (`$XDG_RUNTIME_DIR`) instead.
- **If another program changed the archive meanwhile**: that file is left alone, the saved version gets a free name such as `a.zip.1`, and a dialog says so.
- **If the last save fails**: the changed files are kept in `changes/<pid>/unsaved/` and a dialog says where.
- **Encrypted archives**: the first change asks for the password, and new files are encrypted with it.
- **Not supported**: creating links, and changing the permissions of folders. `.Trash` folders are refused, so file managers offer to delete for good.

## Architecture

- **Single backend: vendored 7-Zip 26.06 (`Format7zF`)** compiled statically with Zig's C/C++ compiler (`zig-out/lib/lib7z.a`). See `vendor/README` for source URL, version, and SHA-256.
  - Pure C fallback build (no external assembler required).
  - Pass `-Drar=false` to `zig build` (or `make RAR=false`) to omit all RAR codecs, crypto, and handlers.
- **C++ COM-to-C shim (`src/shim.h`, `src/shim.cpp`)**
  - `CFdInStream` over `pread()` for safe multi-handle concurrent reads.
  - Signature-first format detection with extension fallback.
  - Archive chaining: `.tar.gz`/`.tar.xz`/`.tar.bz2`/`.tar.zst` stream through `IArchiveOpenSeq` (`TarHandler`) via a bounded 256 KiB ring buffer (`CSeqPipe`) without writing the intermediate tar to disk; `.7z.001`/`.zip.001` chain through `SplitHandler`.
  - Streaming extraction via `ISequentialOutStream::Write` forwarding chunks directly to Zig as decoded, with `E_ABORT` cancellation.
  - Password callback via `ICryptoGetTextPassword(2)` with temporary buffers securely zeroed.
  - Archive creation via `IOutArchive` for `zip`, `7z`, `tar`, `tar.gz`, `tar.xz`, `tar.bz2`, `gz`, `xz`, `bz2` (7-Zip 26.06 includes only a zstd *decoder*, so `.zst`/`.tar.zst` is read/stream only).
- **Commands (`src/main.zig`, `src/cmd/`, `src/cli.zig`)**
  - `main.zig` holds the usage text and the command table; each command is one file in `src/cmd/`: `open`, `mount`, `umount`, `list`, `extract`, `create`.
  - `cli.zig` holds what they share: argument splitting, error messages, and opening an archive with a password prompt.
- **Zig core (`src/sevenzip.zig`, `src/cache.zig`, `src/safety.zig`, `src/volume.zig`, `src/dialog.zig`)**
  - **Streaming cache & solid blocks**: background decoder workers stream decoded bytes into `$XDG_RUNTIME_DIR/minidesktop/cache/` (tmpfs) with a configurable size cap (default 512 MiB) and LRU eviction. Readers wait only until their requested offset is decoded, never blocking other requests. Backward seeks are served from cache (restarting transparently if evicted).
  - **Solid-block handling**: solid `.7z` blocks and chained `.tar.*` streams run one extraction pass per block and cache decoded neighbours (helpful when Thunar thumbnails adjacent files). Non-solid archives open dedicated handles per worker for parallel reads.
  - **Passwords**: resolved at runtime via `md-dialog` on `PATH` (fallback: `zenity`, then stderr). Kept strictly in memory (zeroed on exit), never in argv, env, logs, or files.
  - **Multivolume**: redirects non-first volumes (`.002`, `.part02.rar`, `.z01`, `.r00`) to the first volume, deduplicates multi-volume selections, and detects missing first or middle volumes with clear error messages naming the expected file.
  - **Safety**: rejects/neutralizes `..`, absolute paths, Windows drive prefixes, and NUL bytes; extracts with `openat2(RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS)` (with component-wise `openat(O_NOFOLLOW)` fallback); bomb size sanity checks.
- **FUSE server via libfuse3 (`src/fuse_fs.zig`, `src/fuse_mount.zig`, `src/fuse_shim.{h,c}`)**
  - Uses libfuse's low-level API (`fuse3` headers and library, found with `pkg-config --cflags fuse3`). libfuse handles the kernel protocol, the unprivileged mount through `fusermount3`, and the worker threads; this code provides the archive tree and the per-operation replies.
  - `src/fuse_shim.c` is a small C shim for `fuse_file_info` (bitfields that Zig's C translation cannot represent).
  - `src/fuse_write.zig` has the operations that change the tree and the saving; `src/Changes.zig` keeps the changed contents and replaces the archive file. `listxattr` returns an empty list, `getxattr` returns `ENODATA`.
  - Worker threads (8 by default) serve requests concurrently. Reads are cancelled through libfuse interrupts.
  - Reuses existing live mounts, cleans up stale `ENOTCONN` mounts, and auto-unmounts (lazy) after an idle timeout with no file open (default 300s, configurable via `--idle-timeout`).

## Dependencies

- **Build**: Zig 0.17.1 (`~/.local/bin/zig`), `make`, `pkg-config`, libfuse3 development files (`fuse3-devel` on Fedora/RHEL, `libfuse3-dev` on Debian/Ubuntu; the build checks `pkg-config --cflags fuse3`)
- **Runtime**: `fusermount3` (fuse3), `/dev/fuse`, `thunar` (or `xdg-open` fallback)
- **Optional**: `md-dialog` (or `zenity`) for GUI password/forms/progress/error dialogs; `python3` for integration tests

## Build, Install, Test

```sh
make              # Build release binary (with RAR support)
make RAR=false    # Build without RAR codecs/handlers
make test         # Run Zig unit tests + Python integration tests
make watch        # Compile errors as you save; does not update zig-out
make run          # Build, then mount an archive as double-clicking it would (FILE=path; a sample zip if empty)
make install      # Install for this user and register with Thunar (see below)
make uninstall    # Undo that
```

### Trying it from the checkout (`make run`)

`make run FILE=/path/to/archive.7z` mounts that archive and opens Thunar on it, the same as `md-archive open`. With no `FILE`, a small sample zip is written to `${XDG_DATA_HOME:-~/.local/share}/aerogel/samples/sample.zip` and mounted. Nothing is installed and nothing is written into the repo.

To unmount, close Thunar and run:

```sh
./zig-out/bin/md-archive umount /path/to/archive.7z   # or the mountpoint under $XDG_RUNTIME_DIR/minidesktop/archives/
```

The mount also unmounts itself after an idle timeout (see `--idle-timeout`).

### Thunar

`make install` puts `md-archive` in `~/.local/bin`, its desktop file in `~/.local/share/applications`, and registers it:

- It becomes the default application for the archive types in `md-archive.desktop`, so double-clicking an archive opens it as a folder. thunar-archive-plugin also uses the default application for its **Create Archive** and **Extract** entries.
- The plugin only looks for its wrappers in `/usr/libexec/thunar-archive-plugin`, so `md-archive.tap` is copied there with `sudo`, only when it is new or has changed. If that is refused, the rest is still installed. `TAPDIR=` and `SUDO=` override the folder and the command.

`make uninstall` removes all of it, and the archive types go back to the next application that handles them. A different default set by hand before installing is not remembered.

## Known Limitations

- **RAR creation & test fixtures**: 7-Zip does not include a RAR encoder, and `rar` is not installed on this machine, so RAR reading/listing is compiled in (unless `-Drar=false`) but untested with real `.rar` fixtures.
- **Zstd creation**: 7-Zip 26.06 ships `ZstdDec` only (no encoder). `.zst` and `.tar.zst` can be listed, mounted, streamed, and extracted; creating archives supports `zip`, `7z`, `tar`, `tar.gz`, `tar.xz`, `tar.bz2`, `gz`, `xz`, `bz2`.
- **Standalone `.bz2` size**: The bzip2 format header does not store uncompressed file size, so single-file `.bz2` entries without size metadata may report size 0 in FUSE (chained `.tar.bz2` has exact sizes from tar headers).
- **`--forms` default name**: The `md-dialog` `--forms` subset has no `--add-entry-text` flag, so leaving the Name field blank uses the source stem automatically.

## License Notes

- `md-archive` glue code is part of `minidesktop`.
- Vendored **7-Zip 26.06** (`vendor/7zip/`):
  - Core code: **GNU LGPL v2.1 or later** (`vendor/7zip/DOC/License.txt`).
  - `CPP/7zip/Compress/Rar*`: **GNU LGPL + unRAR license restriction** (`vendor/7zip/DOC/unRarLicense.txt`) — must not be used to develop a RAR/WinRAR-compatible compressor.
  - `C/ZstdDec.c`, `CPP/7zip/Compress/LzfseDecoder.cpp`: **BSD 3-clause**.
  - `C/Xxh64.c`: **BSD 2-clause**.
- **Static linking & LGPL relinking**: `build.zig` also builds and installs `zig-out/lib/lib7z.a`. To rebuild or relink without RAR code or with a modified 7-Zip source tree, replace `vendor/7zip/`, adjust `sevenzip_sources.zig` if source files changed, and run:
  ```sh
  zig build -Doptimize=ReleaseFast          # default (with RAR)
  zig build -Doptimize=ReleaseFast -Drar=false  # pure LGPL/BSD (no unRAR code)
  ```
