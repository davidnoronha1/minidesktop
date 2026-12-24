# Notes

## Blob expiry

Expired blobs are swept only when a page connects (`aerogel/src-zig/bridge/blobs.zig`), so a
long-running page that never fetches some keeps them in memory past the 5 minutes. A sweep on each
new blob would fix it.
