// Tiny C shim for the parts of libfuse3 that translate-c cannot express.
// struct fuse_file_info uses bitfields (direct_io, keep_cache, cache_readdir), so it
// translates as opaque and is accessed here instead of from Zig.
#ifndef MD_ARCHIVE_FUSE_SHIM_H
#define MD_ARCHIVE_FUSE_SHIM_H

#define FUSE_USE_VERSION 318
#include <stdint.h>
#include <fuse_lowlevel.h>

// The open(2) flags the file was opened with.
int md_open_flags(const struct fuse_file_info *fi);

// Replies to CREATE.
int md_reply_create(fuse_req_t req, const struct fuse_entry_param *entry);

// Replies to OPEN / OPENDIR with a file handle and the requested FOPEN-style behaviour.
int md_reply_open(fuse_req_t req, uint64_t fh, int keep_cache, int direct_io, int cache_readdir);

#endif
