#include "fuse_shim.h"

#include <string.h>

int md_open_flags(const struct fuse_file_info *fi) { return fi->flags; }

int md_reply_create(fuse_req_t req, const struct fuse_entry_param *entry) {
    struct fuse_file_info fi;
    memset(&fi, 0, sizeof fi);
    fi.keep_cache = 1;
    return fuse_reply_create(req, entry, &fi);
}

int md_reply_open(fuse_req_t req, uint64_t fh, int keep_cache, int direct_io, int cache_readdir) {
    struct fuse_file_info fi;
    memset(&fi, 0, sizeof fi);
    fi.fh = fh;
    fi.keep_cache = keep_cache != 0;
    fi.direct_io = direct_io != 0;
    fi.cache_readdir = cache_readdir != 0;
    return fuse_reply_open(req, &fi);
}
