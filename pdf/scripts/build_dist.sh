#!/bin/sh
# Assemble the files the daemon serves: vendored pdf.js and the UI.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VENDOR="$ROOT/vendor/pdfjs"
UI="$ROOT/../ui/pdf"
DIST_UI="$ROOT/dist-ui"
DIST="$ROOT/dist"

die() { echo "md-pdf: build: $*" >&2; exit 1; }

# replace_text FILE OLD NEW [first]: literal replacement (no regex, no escapes) of every occurrence
# of OLD, or only the first with "first". Writes the result to stdout; fails if OLD is not there.
replace_text() {
  OLD="$2" NEW="$3" MODE="${4:-all}" awk '
    BEGIN { RS = "\001"; old = ENVIRON["OLD"]; new = ENVIRON["NEW"]; first = (ENVIRON["MODE"] == "first") }
    {
      text = $0; out = ""; n = 0
      while ((i = index(text, old)) > 0) {
        out = out substr(text, 1, i - 1) new
        text = substr(text, i + length(old))
        n++
        if (first) break
      }
      if (n == 0) { print "build_dist: not found: " old > "/dev/stderr"; exit 1 }
      printf "%s", out text
    }' "$1"
}

[ -d "$VENDOR" ] || die "missing vendored pdf.js at $VENDOR"

# The CSP that pdf.js ships, and the one md-pdf needs for inline styles and local requests. The build refuses to run if pdf.js's CSP has changed.
OLD_CSP="default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self'; img-src 'self' blob: data:; media-src blob:; font-src 'self' data:; connect-src * blob: data:; base-uri 'none'; form-action 'none';"
NEW_CSP="default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; media-src blob:; font-src 'self' data:; manifest-src 'self'; connect-src 'self' blob: data:; frame-src https: http:; base-uri 'none'; form-action 'none';"
VIEWER_MARKER='<script src="viewer.mjs" type="module"></script>'
HEAD_INJECT='    <link rel="icon" href="/icon.svg" type="image/svg+xml" />
    <link rel="manifest" href="/manifest.json" />
    <meta name="theme-color" content="" />
    <link rel="stylesheet" href="/md-pdf.css" />
    <script src="/md-pdf.js" type="module"></script>
'

TMP=$(mktemp -d "${TMPDIR:-/tmp}/md-pdf-build.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

rm -rf "$DIST"
mkdir -p "$DIST/build"

# pdf.js web/ files, minus the ones md-pdf does not use, and without source maps.
for item in "$VENDOR/web"/*; do
  name=$(basename "$item")
  case "$name" in
    viewer.html|compressed.tracemonkey-pldi-09.pdf|debugger.css|debugger.mjs|*.map) continue ;;
  esac
  cp -Rp "$item" "$DIST/$name"
  if [ -d "$DIST/$name" ]; then
    find "$DIST/$name" -type f -name '*.map' -exec rm -f {} +
  fi
done

for item in "$VENDOR/build"/*; do
  case "$item" in
    *.map) continue ;;
  esac
  cp -p "$item" "$DIST/build/"
done

# Extracting a copy must not clear the original document's unsaved-change state.
replace_text "$DIST/build/pdf.mjs" 'return this.messageHandler.sendWithPromise("ExtractPages", params, transfer).finally(() => {
      this.annotationStorage.resetModified();
    });' 'return this.messageHandler.sendWithPromise("ExtractPages", params, transfer);' first > "$TMP/pdf.mjs"
mv "$TMP/pdf.mjs" "$DIST/build/pdf.mjs"

(cd "$ROOT" && bun run build)

cp -p "$UI/icon.svg" "$ROOT/aerogel.cfg.json" "$ROOT/manifest.json" "$DIST/"
for name in md-pdf.js md-pdf.css; do
  cp -p "$DIST_UI/$name" "$DIST/$name"
done
cp -p "$VENDOR/LICENSE" "$DIST/PDFJS_LICENSE"

# index.html: pdf.js's viewer with md-pdf's CSP, title and head entries.
replace_text "$VENDOR/web/viewer.html" "../build/pdf.mjs" "./build/pdf.mjs" > "$TMP/index.1" || die "viewer.html changed"
replace_text "$TMP/index.1" "$OLD_CSP" "$NEW_CSP" > "$TMP/index.2" || die "pdf.js viewer.html CSP changed; update OLD_CSP"
replace_text "$TMP/index.2" "<title>PDF.js viewer</title>" "<title>md-pdf</title>" first > "$TMP/index.3" || die "pdf.js viewer.html title changed"
# md-pdf.js must register its hooks before viewer.mjs fires webviewerloaded.
replace_text "$TMP/index.3" "$VIEWER_MARKER" "$HEAD_INJECT    $VIEWER_MARKER" first > "$DIST/index.html" \
  || die "marker not found in viewer.html: $VIEWER_MARKER"

echo "Assembled $DIST"
