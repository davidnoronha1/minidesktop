#ifndef MD7Z_SHIM_H
#define MD7Z_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Md7zArchive Md7zArchive;

/* Status / error codes */
enum {
    MD7Z_OK = 0,
    MD7Z_ERR_IO = -1,
    MD7Z_ERR_NOT_ARCHIVE = -2,
    MD7Z_ERR_OPEN_FAILED = -3,
    MD7Z_ERR_WRONG_PASSWORD = -4,
    MD7Z_ERR_CANCELLED = -5,
    MD7Z_ERR_MISSING_VOLUME = -6,
    MD7Z_ERR_INVALID_ARG = -7,
    MD7Z_ERR_UNSUPPORTED = -8,
    MD7Z_ERR_EXTRACT_FAILED = -9,
    MD7Z_ERR_CREATE_FAILED = -10
};

/* Operation result values (matching NArchive::NExtract::NOperationResult) */
enum {
    MD7Z_OP_OK = 0,
    MD7Z_OP_DATA_ERROR = 2,
    MD7Z_OP_CRC_ERROR = 3,
    MD7Z_OP_WRONG_PASSWORD = 9
};

/*
 * Password callback:
 *   Writes UTF-8 NUL-terminated password into buf (max buf_cap bytes).
 *   Returns:
 *     1  = password provided
 *     0  = user cancelled
 *    -1  = no password provider / error
 */
typedef int (*md7z_password_cb)(void *ctx, char *buf, size_t buf_cap);

/*
 * Streaming extract callbacks:
 *   on_data returns 0 to continue, non-zero to abort (E_ABORT).
 *   on_item_done returns 0 to continue, non-zero to abort.
 */
typedef int (*md7z_data_cb)(void *ctx, uint32_t item_index, const uint8_t *data, size_t len);
typedef int (*md7z_item_done_cb)(void *ctx, uint32_t item_index, int32_t op_res);
typedef int (*md7z_progress_cb)(void *ctx, uint64_t completed, uint64_t total);

typedef struct Md7zEntry {
    const char *path;
    size_t path_len;
    const char *symlink_target;
    size_t symlink_len;
    uint64_t size;
    int64_t mtime_sec;
    uint32_t mtime_nsec;
    uint32_t posix_mode;
    uint32_t block_index;
    uint8_t has_size;
    uint8_t has_mtime;
    uint8_t has_posix_mode;
    uint8_t is_dir;
    uint8_t is_encrypted;
    uint8_t is_symlink;
    uint8_t is_solid;
} Md7zEntry;

typedef struct Md7zCreateItem {
    const char *fs_path;
    const char *arc_path;
    uint64_t size;
    int64_t mtime_sec;
    uint32_t mtime_nsec;
    uint32_t posix_mode;
    uint8_t is_dir;
    uint8_t is_symlink;
    const char *symlink_target;
    /* For md7z_update: the entry whose data to keep, or -1 for new data. */
    int32_t src_index;
    /* Whether such an entry gets this path, time and mode, or keeps its own. */
    uint8_t new_props;
} Md7zCreateItem;

/* Library init & format introspection */
int md7z_init(void);
uint32_t md7z_format_count(void);
const char *md7z_format_name(uint32_t index);
const char *md7z_format_exts(uint32_t index);

/* Open / inspect / close */
int md7z_open(
    const char *path,
    md7z_password_cb pw_cb,
    void *pw_ctx,
    Md7zArchive **out_handle,
    char *err_buf,
    size_t err_cap
);

void md7z_close(Md7zArchive *handle);

uint32_t md7z_entry_count(const Md7zArchive *handle);
int md7z_get_entry(const Md7zArchive *handle, uint32_t index, Md7zEntry *out_entry);

/*
 * Check if a file path is a chained compressed tar (e.g. .tar.gz) where
 * all items are decoded sequentially in a single stream.
 */
int md7z_archive_is_chained_tar(const Md7zArchive *handle);

/* Whether md7z_update can write this archive's format and this archive in particular. */
int md7z_can_update(const Md7zArchive *handle);

/* Whether the file names are encrypted too (7z). */
int md7z_has_encrypted_names(const Md7zArchive *handle);

/*
 * Extract selected indices (or all if indices == NULL && count == 0).
 * Streams chunks to on_data as soon as 7-Zip decodes them.
 * Not thread-safe on the same handle; open multiple handles for parallel reads.
 */
int md7z_extract(
    Md7zArchive *handle,
    const uint32_t *indices,
    uint32_t count,
    md7z_password_cb pw_cb,
    void *pw_ctx,
    md7z_data_cb on_data,
    md7z_item_done_cb on_item_done,
    void *user_ctx,
    volatile int32_t *cancel_flag,
    char *err_buf,
    size_t err_cap
);

/*
 * Create a new archive.
 * Supported formats: "zip", "7z", "tar", "tar.gz", "tar.xz", "tar.bz2", "gz", "xz", "bz2".
 * password may be NULL (supported for "zip" and "7z").
 * level: 0..9 (-1 for default).
 */
int md7z_create(
    const char *out_path,
    const char *format,
    const Md7zCreateItem *items,
    uint32_t item_count,
    const char *password,
    int encrypt_headers,
    int level,
    md7z_progress_cb on_progress,
    void *user_ctx,
    volatile int32_t *cancel_flag,
    char *err_buf,
    size_t err_cap
);

/*
 * Write a changed copy of an archive to out_path: exactly the given items, in this order.
 * Entries that are kept are copied without being compressed again, except in a compressed tar,
 * which is first unpacked to scratch_path (and removed again).
 */
int md7z_update(
    Md7zArchive *handle,
    const char *out_path,
    const char *scratch_path,
    const Md7zCreateItem *items,
    uint32_t item_count,
    const char *password,
    md7z_progress_cb on_progress,
    void *user_ctx,
    volatile int32_t *cancel_flag,
    char *err_buf,
    size_t err_cap
);

#ifdef __cplusplus
}
#endif

#endif /* MD7Z_SHIM_H */
