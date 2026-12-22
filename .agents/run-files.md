RESUMING. You worked on this earlier in this conversation. Since then a different agent (opencode) continued the work and was paused mid-edit, so files may be half-done and may not build. First re-read the current state of every relevant file and get it building, then finish the spec below. It supersedes earlier instructions where they differ.

---

Add a generic **file capability** to aerogel itself, then switch md-pdf to it.

Where to work:
- aerogel: /home/david/Projects/aerogel on branch `file-capability` (already checked out; it branches from `refactor/bridge-middleware`). Don't commit (git has no identity) and never push.
- md-pdf: /home/david/Projects/minidesktop/pdf/ (builds against ../../aerogel).
- Do NOT touch /home/david/Projects/aerogel-daemon (another agent is changing http_server.zig there on branch `daemon-mode`). Keep your aerogel change self-contained: new files plus small, clearly marked hooks in existing ones, so it rebases onto daemon-mode easily. The daemon will use the same feature for per-window file access.
- No sudo, no system installs.

Read first: aerogel CLAUDE.md, docs/bridge.md, docs/library.md, src-zig/server/http_server.zig, src-zig/bridge/http_mount.zig, src-zig/bridge/bridge.zig (blob endpoint), runtime/aerogel.js, runtime/aerogel.zig, src-zig/security/sandbox.zig; md-pdf README.md, AEROGEL_NOTES.md, src/main.zig, native/src/main.zig, web/md-pdf.js, scripts/e2e_test.py.

## Problem
md-pdf loads the whole PDF up front (native open_file reads it all into one blob, JS fetches one ArrayBuffer, and pdf.js gets `data`), so large PDFs are slow and memory-hungry. Saving sends the whole file in one WebSocket frame. aerogel's HTTP server has no Range support. The same need comes up for any future tool (video player, image viewer, editor), so it belongs in aerogel.

## 1. aerogel: file grants + `/_aerogel/file/<token>`
- **Grants**: a host-side registry mapping random 128-bit CSPRNG tokens to one canonical file path plus rights (`read`, `write`). URLs never carry paths; unknown or revoked token → 404. Grants can be created by:
  (a) the host/launcher for files named on the command line (Zig API, e.g. `app.files.grant(path, .{ .write = true })`);
  (b) native code via a new optional host API function (e.g. `ag_file_grant(path, flags) -> token`, `ag_file_revoke(token)`) added to the `aerogel_host_api` table, backwards compatibly (older libs that don't know it still load), with a pure-Zig SDK wrapper in runtime/aerogel.zig. Page JS can't mint grants. Revoke on window close and when the app replaces the document. Expose a JS helper in runtime/aerogel.js: `fileUrl(token)` (absolute URL, like blobUrl).
- **GET/HEAD**: `Range: bytes=a-b | a- | -n` → 206 + `Content-Range`; 416 when unsatisfiable; multi-range either a 200 full response or only the first range (document which). Send `Accept-Ranges: bytes`, an exact `Content-Length`, Content-Type from the extension, an `ETag` from (dev, inode, size, mtime ns), `Cache-Control: no-store`; honour `If-Range` and `If-None-Match`. **Never compress this endpoint.** Stream with pread in bounded chunks (256 KiB); never buffer a whole file or range in memory.
- **External change**: if the file's identity/ETag changed since the grant (or since If-Match), 412 instead of mixed bytes.
- **PUT (write grants only), atomic save**: stream the request body to a temp file in the same directory (O_EXCL, fsync), keep mode, fsync, rename, fsync the dir. Require `If-Match: <etag>` unless an explicit force header is sent; mismatch → 412 with the current ETag. Reply with the new ETag, size and mtime. Bounded memory: never buffer the whole body.
- **Append-style save** (for incremental formats like PDF): e.g. `PUT` with `X-Aerogel-Base-Length: N` and `X-Aerogel-Base-Sha256: <hex>`. The body is only the bytes after offset N. The host verifies the file's first N bytes hash to that value (and If-Match), then builds the temp file as copy_file_range(original, N) + body, fsync, rename. Hash mismatch → 409, and the client falls back to a full PUT.
- **Security**: the HTTP thread isn't the Landlock-sandboxed native worker, so token-to-one-file is the whole security boundary. Test that nothing else is reachable (`..`, symlink swaps after grant: re-validate the inode on every request and open with O_NOFOLLOW where it applies). Strict Origin check, plus CORS only for the app's own origin when the bridge is cross-origin (fileServer:false). Also fix the mime.zig gaps md-pdf hit (`.mjs`, `.wasm`, `.ftl`, `.webmanifest`, `.ttf`, `.icc`; `.js` as `text/javascript`).
- **Tests**: Zig unit tests for range parsing, ETag/If-Range/If-Match logic, the token registry and append verification; an integration test with real HTTP requests (zig or python3 -I) for 200/206/416/412/409/404, a PUT round trip, append round trip, and bounded memory with a 1 GiB sparse file. `zig build` and `zig build test` must pass. The one pre-existing failure (`config.test ... demo/aerogel.cfg.json`, stale `demo/` path) can be fixed too.
- **Docs**: docs/files.md (design, API, security model) plus short updates to CLAUDE.md and docs/library.md.

## 2. md-pdf: use it
- The launcher grants the argv file (read+write). The native `open_file` for paths opened in-app grants via the host API. Opening returns metadata + token, no blob.
- pdf.js loads by range: `getDocument({ url: fileUrl(token), length: size, rangeChunkSize: 262144 (tune), disableAutoFetch: true, disableStream: true })` or the equivalent through PDFViewerApplication.open. Check server-side (debug log) that it really issues Range requests and doesn't fall back to a full download.
- Files from the in-app picker or drag-and-drop (File objects): `PDFDataRangeTransport` backed by `file.slice().arrayBuffer()`, so they aren't read whole either (and save as copy only, as now).
- Save: `saveDocument()` (pdf.js fetches the remaining ranges, which is fine), then try the append-style PUT (pdf.js writes incremental updates, so the output normally starts with the original bytes: compute SHA-256 of the prefix with crypto.subtle), falling back to a full PUT. Keep the dirty state, conflict UI ("file changed on disk, reload or overwrite?") and Save As. Remove the old blob/save_file WebSocket path, or keep it only as a fallback, and say which.
- Remove the md-pdf mime middleware workaround if the aerogel mime fix makes it unnecessary.
- **Measure** with generated large PDFs (python3, no network; 300–500 MB image-heavy, and ~2000 text pages; gitignored testdata/large/). Old vs. new: time to first rendered page, bytes fetched until first render, Chromium renderer + GPU RSS after first render, jump to last page. The existing e2e test must still pass, plus new cases (range loading in use, picker range transport, append save byte-identical to a full save, 412 on external modification). Update README.md and AEROGEL_NOTES.md (strike gaps you fixed).

## Report back
Concise: the aerogel API (paste the Zig and JS signatures), what changed in each repo, test output (actual), the old vs. new table, and anything left undone.
