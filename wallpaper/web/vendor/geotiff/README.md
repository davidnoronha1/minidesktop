# Vendored geotiff.js

- Package: `geotiff` 3.0.5 (MIT), file `dist-browser/geotiff.js` from the npm registry tarball
- Integrity: `sha512-OWcL9S9+yDZ6iAlXMt32T1iwUApJM8UiD47xbm6ZP1h33d10fqkPs14EG/ttT5EnefpZSx3G15iDFC5FxUNUwA==`
- Only edit: the source map comment is removed.

It reads TIFF and BigTIFF through `File.slice()`, block by block. Its decoders do not include
CCITT fax compression (Group 3 and 4). The bundle includes pako, zstddec and lerc.
