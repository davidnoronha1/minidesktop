# Task: tests for the front-end md-pdf, and prove saving works (only minidesktop/pdf/)
md-pdf is now an installed web app (commit b5ee4a0); its old tests were removed. Add a headless
e2e test (`make test`): install into a temporary HOME with `make install AEROGEL=<path>` (build
aerogel in your own `git clone` of /home/david/Projects/aerogel under the scratchpad; do not
build in that repo), open a PDF, add annotations, save with Ctrl+S, and check the file on disk
has them (/Annots), keeps its mode, and survives reopening. Also: changed-on-disk warning, a
symlink and a path with spaces/quotes, a 200 MB PDF (memory and time). Headless may not grant
write permission or deliver launch files: use CDP (Browser.grantPermissions or an injected OPFS
handle) and say exactly what the test fakes. Fix real bugs you find. Also make
scripts/make_sample_pdf.py stop mentioning aerogel and native functions. Two untracked leftovers
(scripts/cdp.py, scripts/install_app.py) are the user's to delete: do not delete, edit or
commit them; give your test helper a different filename.
