// shim.cpp - Minimal C ABI wrapper around 7-Zip's Format7zF COM interfaces.

#include "shim.h"

#include "StdAfx.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "../../../Common/MyCom.h"
#include "../../../Common/MyString.h"
#include "../../../Common/StringConvert.h"
#include "../../../Common/UTFConvert.h"
#include "../../../Windows/PropVariant.h"
#include "../../../Windows/TimeUtils.h"
#include "../../Archive/IArchive.h"
#include "../../Common/StreamObjects.h"
#include "../../IPassword.h"
#include "../../IStream.h"
#include "../../PropID.h"

using namespace NWindows;

// Exported by ArchiveExports.cpp / DllExports2.cpp
STDAPI GetNumberOfFormats(UINT32 *numFormats);
STDAPI GetHandlerProperty2(UInt32 formatIndex, PROPID propID, PROPVARIANT *value);
STDAPI GetIsArc(UInt32 formatIndex, Func_IsArc *isArc);
STDAPI CreateObject(const GUID *clsid, const GUID *iid, void **outObject);
STDAPI SetCaseSensitive(Int32 caseSensitive);

// ---------------- Utility helpers ----------------

static void set_err(char *buf, size_t cap, const char *msg) {
    if (!buf || cap == 0) return;
    if (!msg) {
        buf[0] = '\0';
        return;
    }
    size_t n = strlen(msg);
    if (n >= cap) n = cap - 1;
    memcpy(buf, msg, n);
    buf[n] = '\0';
}

static void secure_zero(void *p, size_t n) {
    volatile unsigned char *vp = (volatile unsigned char *)p;
    while (n--) *vp++ = 0;
}

static std::string ustring_to_utf8(const UString &us) {
    AString out;
    ConvertUnicodeToUTF8(us, out);
    return std::string((const char *)out, out.Len());
}

static UString utf8_to_ustring(const char *s, size_t len) {
    AString as;
    as.SetFrom(s, (unsigned)len);
    UString us;
    ConvertUTF8ToUnicode(as, us);
    return us;
}

static UString utf8_to_ustring(const std::string &s) {
    return utf8_to_ustring(s.c_str(), s.size());
}

static std::string bstr_to_utf8(BSTR b) {
    if (!b) return "";
    UString us(b);
    return ustring_to_utf8(us);
}

static std::string lower_ascii(std::string s) {
    for (char &c : s) {
        if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
    }
    return s;
}

static std::string path_dirname(const std::string &p) {
    size_t slash = p.rfind('/');
    if (slash == std::string::npos) return ".";
    if (slash == 0) return "/";
    return p.substr(0, slash);
}

static std::string path_basename(const std::string &p) {
    size_t slash = p.rfind('/');
    if (slash == std::string::npos) return p;
    return p.substr(slash + 1);
}

static std::string path_ext_lower(const std::string &p) {
    std::string base = path_basename(p);
    size_t dot = base.rfind('.');
    if (dot == std::string::npos || dot + 1 >= base.size()) return "";
    return lower_ascii(base.substr(dot + 1));
}

static std::string strip_last_ext(const std::string &p) {
    std::string base = path_basename(p);
    size_t dot = base.rfind('.');
    if (dot == std::string::npos) return base;
    return base.substr(0, dot);
}

static bool has_tar_double_ext(const std::string &name) {
    std::string l = lower_ascii(path_basename(name));
    static const char *exts[] = {
        ".tar.gz", ".tgz", ".tar.xz", ".txz", ".tar.bz2", ".tbz2", ".tbz",
        ".tar.zst", ".tzst", ".tar.lzma", ".tlz", ".tar.z", ".taz"
    };
    for (const char *e : exts) {
        size_t el = strlen(e);
        if (l.size() > el && l.compare(l.size() - el, el, e) == 0) return true;
    }
    return false;
}

static bool is_tar_header_block(const uint8_t *buf, size_t len) {
    if (len < 512) return false;
    // Check ustar magic at offset 257
    if (memcmp(buf + 257, "ustar", 5) == 0) return true;
    // Verify checksum for V7 tar headers (non-empty name + valid octal checksum)
    if (buf[0] == 0) return false;
    uint32_t stored = 0;
    bool any_digit = false;
    for (int i = 148; i < 156; i++) {
        char c = (char)buf[i];
        if (c == ' ' || c == '\0') {
            if (any_digit) break;
            continue;
        }
        if (c < '0' || c > '7') return false;
        any_digit = true;
        stored = (stored << 3) | (uint32_t)(c - '0');
    }
    if (!any_digit) return false;
    uint32_t sum_u = 0;
    int32_t sum_s = 0;
    for (int i = 0; i < 512; i++) {
        uint8_t b = (i >= 148 && i < 156) ? (uint8_t)' ' : buf[i];
        sum_u += b;
        sum_s += (int8_t)b;
    }
    return stored == sum_u || (int32_t)stored == sum_s;
}

static bool filetime_to_unix(const PROPVARIANT &prop, int64_t *sec, uint32_t *nsec) {
    if (prop.vt != VT_FILETIME) return false;
    uint64_t ft = ((uint64_t)prop.filetime.dwHighDateTime << 32) | (uint64_t)prop.filetime.dwLowDateTime;
    if (ft == 0) return false;
    static const uint64_t EPOCH_DIFF = 116444736000000000ULL;
    int64_t diff = (int64_t)ft - (int64_t)EPOCH_DIFF;
    int64_t s = diff / 10000000LL;
    int64_t rem = diff % 10000000LL;
    if (rem < 0) {
        s -= 1;
        rem += 10000000LL;
    }
    uint32_t ns = (uint32_t)(rem * 100);
    if (prop.wReserved1 >= 24 && prop.wReserved1 <= 25 && prop.wReserved2 < 100) {
        ns += prop.wReserved2;
    }
    *sec = s;
    *nsec = ns;
    return true;
}

static PROPVARIANT unix_to_filetime_prop(int64_t sec, uint32_t nsec) {
    PROPVARIANT prop;
    memset(&prop, 0, sizeof(prop));
    static const uint64_t EPOCH_DIFF = 116444736000000000ULL;
    uint64_t ticks = EPOCH_DIFF + (uint64_t)sec * 10000000ULL + (uint64_t)(nsec / 100);
    prop.vt = VT_FILETIME;
    prop.filetime.dwLowDateTime = (DWORD)(ticks & 0xFFFFFFFFULL);
    prop.filetime.dwHighDateTime = (DWORD)(ticks >> 32);
    return prop;
}

// ---------------- Format Registry Cache ----------------

struct FormatInfo {
    UInt32 index;
    GUID clsid;
    std::string name;
    std::string name_lower;
    std::string exts_raw;
    std::vector<std::string> exts;
    std::vector<std::string> add_exts;
    UInt32 flags;
    UInt32 sig_offset;
    std::vector<std::vector<Byte>> signatures;
    Func_IsArc is_arc;
    bool can_update;
    bool is_hash;
};

static std::once_flag g_init_once;
static std::vector<FormatInfo> g_formats;
static int g_init_status = MD7Z_OK;

static std::vector<std::string> split_spaces(const std::string &s) {
    std::vector<std::string> out;
    size_t i = 0;
    while (i < s.size()) {
        while (i < s.size() && s[i] == ' ') i++;
        if (i >= s.size()) break;
        size_t j = i;
        while (j < s.size() && s[j] != ' ') j++;
        out.push_back(lower_ascii(s.substr(i, j - i)));
        i = j;
    }
    return out;
}

static void init_formats_impl() {
    SetCaseSensitive(1);
    UINT32 num = 0;
    if (GetNumberOfFormats(&num) != S_OK || num == 0) {
        g_init_status = MD7Z_ERR_OPEN_FAILED;
        return;
    }
    g_formats.reserve(num);
    for (UInt32 i = 0; i < num; i++) {
        FormatInfo fi{};
        fi.index = i;
        NCOM::CPropVariant p;

        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kName, &p) == S_OK && p.vt == VT_BSTR) {
            fi.name = bstr_to_utf8(p.bstrVal);
            fi.name_lower = lower_ascii(fi.name);
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kClassID, &p) == S_OK && p.vt == VT_BSTR &&
            SysStringByteLen(p.bstrVal) == sizeof(GUID)) {
            memcpy(&fi.clsid, p.bstrVal, sizeof(GUID));
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kExtension, &p) == S_OK && p.vt == VT_BSTR) {
            fi.exts_raw = bstr_to_utf8(p.bstrVal);
            fi.exts = split_spaces(fi.exts_raw);
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kAddExtension, &p) == S_OK && p.vt == VT_BSTR) {
            fi.add_exts = split_spaces(bstr_to_utf8(p.bstrVal));
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kFlags, &p) == S_OK && p.vt == VT_UI4) {
            fi.flags = p.ulVal;
            fi.is_hash = (fi.flags & NArcInfoFlags::kHashHandler) != 0;
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kSignatureOffset, &p) == S_OK && p.vt == VT_UI4) {
            fi.sig_offset = p.ulVal;
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kUpdate, &p) == S_OK && p.vt == VT_BOOL) {
            fi.can_update = (p.boolVal != VARIANT_FALSE);
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kSignature, &p) == S_OK && p.vt == VT_BSTR) {
            UINT bl = SysStringByteLen(p.bstrVal);
            if (bl > 0) {
                const Byte *ptr = (const Byte *)p.bstrVal;
                fi.signatures.emplace_back(ptr, ptr + bl);
            }
        }
        p.Clear();
        if (GetHandlerProperty2(i, NArchive::NHandlerPropID::kMultiSignature, &p) == S_OK && p.vt == VT_BSTR) {
            UINT bl = SysStringByteLen(p.bstrVal);
            const Byte *ptr = (const Byte *)p.bstrVal;
            UINT pos = 0;
            while (pos < bl) {
                UINT slen = ptr[pos++];
                if (pos + slen > bl) break;
                if (slen > 0) fi.signatures.emplace_back(ptr + pos, ptr + pos + slen);
                pos += slen;
            }
        }
        GetIsArc(i, &fi.is_arc);
        g_formats.push_back(std::move(fi));
    }
}

static const FormatInfo *find_format_by_name(const char *name) {
    if (!name) return nullptr;
    std::string l = lower_ascii(name);
    for (const auto &fi : g_formats) {
        if (fi.name_lower == l) return &fi;
    }
    // Common aliases
    if (l == "gz") return find_format_by_name("gzip");
    if (l == "bz2" || l == "bz") return find_format_by_name("bzip2");
    if (l == "zst") return find_format_by_name("zstd");
    return nullptr;
}

static bool is_wrapper_format(const std::string &name_lower) {
    return name_lower == "gzip" || name_lower == "bzip2" || name_lower == "xz" ||
           name_lower == "zstd" || name_lower == "zstd2" || name_lower == "lzma" ||
           name_lower == "lzma86" || name_lower == "z" || name_lower == "ppmd";
}

// Executable/binary container handlers we do not want to auto-detect as "archives"
// unless explicitly requested (so opening a random ELF/PE doesn't misbehave).
static bool is_skipped_auto_format(const FormatInfo &fi) {
    if (fi.is_hash) return true;
    const std::string &n = fi.name_lower;
    return n == "elf" || n == "pe" || n == "macho" || n == "coff" || n == "te" ||
           n == "uefif" || n == "uefis" || n == "ihex" || n == "base64" || n == "flv" ||
           n == "swf" || n == "swfc" || n == "mub";
}

static bool format_matches_ext(const FormatInfo &fi, const std::string &ext) {
    if (ext.empty()) return false;
    for (const auto &e : fi.exts) {
        if (e == ext) return true;
    }
    return false;
}

// ---------------- FD-backed IInStream (pread) ----------------

class CFdInStream Z7_final :
    public IInStream,
    public CMyUnknownImp
{
    int _fd;
    bool _own_fd;
    UInt64 _pos;
    UInt64 _size;
    std::string _path;

public:
    Z7_COM_UNKNOWN_IMP_1(IInStream)
public:

    CFdInStream(int fd, bool own_fd, const std::string &path, UInt64 size)
        : _fd(fd), _own_fd(own_fd), _pos(0), _size(size), _path(path) {}

    ~CFdInStream() {
        if (_own_fd && _fd >= 0) close(_fd);
    }

    static CFdInStream *OpenPath(const std::string &path, int *out_errno) {
        int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
        if (fd < 0) {
            if (out_errno) *out_errno = errno;
            return nullptr;
        }
        struct stat st;
        if (fstat(fd, &st) != 0) {
            int e = errno;
            close(fd);
            if (out_errno) *out_errno = e;
            return nullptr;
        }
        if (S_ISDIR(st.st_mode)) {
            close(fd);
            if (out_errno) *out_errno = EISDIR;
            return nullptr;
        }
        if (out_errno) *out_errno = 0;
        return new CFdInStream(fd, true, path, (UInt64)st.st_size);
    }

    Z7_COM7F_IMF(Read(void *data, UInt32 size, UInt32 *processedSize)) {
        if (processedSize) *processedSize = 0;
        if (size == 0) return S_OK;
        ssize_t r;
        do {
            r = pread(_fd, data, size, (off_t)_pos);
        } while (r < 0 && errno == EINTR);
        if (r < 0) return E_FAIL;
        _pos += (UInt64)r;
        if (processedSize) *processedSize = (UInt32)r;
        return S_OK;
    }

    Z7_COM7F_IMF(Seek(Int64 offset, UInt32 seekOrigin, UInt64 *newPosition)) {
        Int64 base = 0;
        switch (seekOrigin) {
            case STREAM_SEEK_SET: base = 0; break;
            case STREAM_SEEK_CUR: base = (Int64)_pos; break;
            case STREAM_SEEK_END: base = (Int64)_size; break;
            default: return STG_E_INVALIDFUNCTION;
        }
        if (offset < 0 && base < -offset) return STG_E_INVALIDFUNCTION;
        Int64 np = base + offset;
        _pos = (UInt64)np;
        if (newPosition) *newPosition = _pos;
        return S_OK;
    }
};

// ---------------- File-backed ISequentialOutStream ----------------

class CFdOutStream Z7_final :
    public IOutStream,
    public CMyUnknownImp
{
    int _fd;
    UInt64 _pos;
    UInt64 _size;
    volatile int32_t *_cancel;

public:
    Z7_COM_UNKNOWN_IMP_1(IOutStream)
public:

    CFdOutStream(int fd, volatile int32_t *cancel)
        : _fd(fd), _pos(0), _size(0), _cancel(cancel) {}

    ~CFdOutStream() {
        if (_fd >= 0) close(_fd);
    }

    Z7_COM7F_IMF(Write(const void *data, UInt32 size, UInt32 *processedSize)) {
        if (processedSize) *processedSize = 0;
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) return E_ABORT;
        const Byte *p = (const Byte *)data;
        UInt32 rem = size;
        while (rem > 0) {
            ssize_t w;
            do {
                w = pwrite(_fd, p, rem, (off_t)_pos);
            } while (w < 0 && errno == EINTR);
            if (w <= 0) return E_FAIL;
            p += w;
            rem -= (UInt32)w;
            _pos += (UInt64)w;
            if (_pos > _size) _size = _pos;
        }
        if (processedSize) *processedSize = size;
        return S_OK;
    }

    Z7_COM7F_IMF(Seek(Int64 offset, UInt32 seekOrigin, UInt64 *newPosition)) {
        Int64 base = 0;
        switch (seekOrigin) {
            case STREAM_SEEK_SET: base = 0; break;
            case STREAM_SEEK_CUR: base = (Int64)_pos; break;
            case STREAM_SEEK_END: base = (Int64)_size; break;
            default: return STG_E_INVALIDFUNCTION;
        }
        if (offset < 0 && base < -offset) return STG_E_INVALIDFUNCTION;
        _pos = (UInt64)(base + offset);
        if (newPosition) *newPosition = _pos;
        return S_OK;
    }

    Z7_COM7F_IMF(SetSize(UInt64 newSize)) {
        if (ftruncate(_fd, (off_t)newSize) != 0) return E_FAIL;
        _size = newSize;
        return S_OK;
    }
};

// ---------------- Bounded Thread-Safe Sequential Pipe ----------------

class CSeqPipe {
    std::mutex _mu;
    std::condition_variable _cv_not_empty;
    std::condition_variable _cv_not_full;
    std::vector<Byte> _buf;
    size_t _head = 0;
    size_t _tail = 0;
    size_t _count = 0;
    bool _eof = false;
    bool _aborted = false;
    HRESULT _writer_hr = S_OK;

public:
    explicit CSeqPipe(size_t cap = 256 * 1024) : _buf(cap) {}

    HRESULT Write(const void *data, UInt32 size, UInt32 *processed) {
        if (processed) *processed = 0;
        const Byte *src = (const Byte *)data;
        UInt32 written = 0;
        std::unique_lock<std::mutex> lk(_mu);
        while (written < size) {
            _cv_not_full.wait(lk, [&] { return _count < _buf.size() || _aborted; });
            if (_aborted) {
                if (processed) *processed = written;
                return E_ABORT;
            }
            size_t space = _buf.size() - _count;
            size_t chunk = std::min((size_t)(size - written), space);
            size_t first = std::min(chunk, _buf.size() - _tail);
            memcpy(_buf.data() + _tail, src + written, first);
            if (chunk > first) {
                memcpy(_buf.data(), src + written + first, chunk - first);
            }
            _tail = (_tail + chunk) % _buf.size();
            _count += chunk;
            written += (UInt32)chunk;
            _cv_not_empty.notify_one();
        }
        if (processed) *processed = written;
        return S_OK;
    }

    HRESULT Read(void *data, UInt32 size, UInt32 *processed) {
        if (processed) *processed = 0;
        if (size == 0) return S_OK;
        std::unique_lock<std::mutex> lk(_mu);
        _cv_not_empty.wait(lk, [&] { return _count > 0 || _eof || _aborted; });
        if (_count == 0) {
            if (_aborted) return E_ABORT;
            if (_writer_hr != S_OK) return _writer_hr;
            return S_OK; // EOF
        }
        size_t chunk = std::min((size_t)size, _count);
        size_t first = std::min(chunk, _buf.size() - _head);
        memcpy(data, _buf.data() + _head, first);
        if (chunk > first) {
            memcpy((Byte *)data + first, _buf.data(), chunk - first);
        }
        _head = (_head + chunk) % _buf.size();
        _count -= chunk;
        _cv_not_full.notify_one();
        if (processed) *processed = (UInt32)chunk;
        return S_OK;
    }

    void CloseWrite(HRESULT hr = S_OK) {
        std::lock_guard<std::mutex> lk(_mu);
        _eof = true;
        _writer_hr = hr;
        _cv_not_empty.notify_all();
    }

    void Abort() {
        std::lock_guard<std::mutex> lk(_mu);
        _aborted = true;
        _cv_not_empty.notify_all();
        _cv_not_full.notify_all();
    }
};

class CPipeOutStream Z7_final :
    public ISequentialOutStream,
    public CMyUnknownImp
{
    std::shared_ptr<CSeqPipe> _pipe;
public:
    Z7_COM_UNKNOWN_IMP_1(ISequentialOutStream)
public:
    explicit CPipeOutStream(std::shared_ptr<CSeqPipe> p) : _pipe(std::move(p)) {}
    Z7_COM7F_IMF(Write(const void *data, UInt32 size, UInt32 *processedSize)) {
        return _pipe->Write(data, size, processedSize);
    }
};

class CPipeInStream Z7_final :
    public ISequentialInStream,
    public CMyUnknownImp
{
    std::shared_ptr<CSeqPipe> _pipe;
public:
    Z7_COM_UNKNOWN_IMP_1(ISequentialInStream)
public:
    explicit CPipeInStream(std::shared_ptr<CSeqPipe> p) : _pipe(std::move(p)) {}
    Z7_COM7F_IMF(Read(void *data, UInt32 size, UInt32 *processedSize)) {
        return _pipe->Read(data, size, processedSize);
    }
};

// ---------------- Callbacks ----------------

static HRESULT ask_password_bstr(md7z_password_cb cb, void *ctx, BSTR *out, bool *was_asked, bool *cancelled) {
    *out = nullptr;
    if (was_asked) *was_asked = true;
    if (!cb) {
        if (cancelled) *cancelled = false;
        return E_ABORT;
    }
    char buf[1024];
    memset(buf, 0, sizeof(buf));
    int rc = cb(ctx, buf, sizeof(buf));
    if (rc <= 0) {
        secure_zero(buf, sizeof(buf));
        if (cancelled) *cancelled = (rc == 0);
        return E_ABORT;
    }
    size_t len = strnlen(buf, sizeof(buf));
    UString us = utf8_to_ustring(buf, len);
    secure_zero(buf, sizeof(buf));
    *out = SysAllocString((const wchar_t *)us);
    // Clear UString's buffer
    if (us.Len() > 0) secure_zero(us.GetBuf(), us.Len() * sizeof(wchar_t));
    if (!*out) return E_OUTOFMEMORY;
    return S_OK;
}

class COpenCallback Z7_final :
    public IArchiveOpenCallback,
    public IArchiveOpenVolumeCallback,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    std::string _dir;
    std::string _base_name;
    UInt64 _first_size;
    md7z_password_cb _pw_cb;
    void *_pw_ctx;

public:
    bool pw_asked = false;
    bool pw_cancelled = false;
    std::string missing_volume;
    uint32_t volume_count = 1;

    Z7_COM_UNKNOWN_IMP_3(IArchiveOpenCallback, IArchiveOpenVolumeCallback, ICryptoGetTextPassword)
public:

    COpenCallback(const std::string &full_path, UInt64 first_size, md7z_password_cb pw_cb, void *pw_ctx)
        : _dir(path_dirname(full_path)),
          _base_name(path_basename(full_path)),
          _first_size(first_size),
          _pw_cb(pw_cb),
          _pw_ctx(pw_ctx) {}

    Z7_COM7F_IMF(SetTotal(const UInt64 *, const UInt64 *)) { return S_OK; }
    Z7_COM7F_IMF(SetCompleted(const UInt64 *, const UInt64 *)) { return S_OK; }

    Z7_COM7F_IMF(GetProperty(PROPID propID, PROPVARIANT *value)) {
        NCOM::CPropVariant prop;
        if (propID == kpidName) {
            prop = utf8_to_ustring(_base_name);
        } else if (propID == kpidIsDir) {
            prop = false;
        } else if (propID == kpidSize) {
            prop = _first_size;
        }
        return prop.Detach(value);
    }

    Z7_COM7F_IMF(GetStream(const wchar_t *name, IInStream **inStream)) {
        *inStream = nullptr;
        if (!name) return S_FALSE;
        std::string vol_name = ustring_to_utf8(UString(name));
        std::string vol_path = (_dir == "/") ? ("/" + vol_name) : (_dir + "/" + vol_name);
        int err = 0;
        CFdInStream *st = CFdInStream::OpenPath(vol_path, &err);
        if (!st) {
            if (err == ENOENT) {
                missing_volume = vol_name;
            }
            return S_FALSE;
        }
        volume_count++;
        CMyComPtr<IInStream> ptr = st;
        *inStream = ptr.Detach();
        return S_OK;
    }

    Z7_COM7F_IMF(CryptoGetTextPassword(BSTR *password)) {
        return ask_password_bstr(_pw_cb, _pw_ctx, password, &pw_asked, &pw_cancelled);
    }
};

class CCallbackOutStream Z7_final :
    public ISequentialOutStream,
    public CMyUnknownImp
{
    uint32_t _index;
    md7z_data_cb _on_data;
    void *_ctx;
    volatile int32_t *_cancel;

public:
    bool aborted_by_cb = false;
    Z7_COM_UNKNOWN_IMP_1(ISequentialOutStream)
public:

    CCallbackOutStream(uint32_t index, md7z_data_cb on_data, void *ctx, volatile int32_t *cancel)
        : _index(index), _on_data(on_data), _ctx(ctx), _cancel(cancel) {}

    Z7_COM7F_IMF(Write(const void *data, UInt32 size, UInt32 *processedSize)) {
        if (processedSize) *processedSize = 0;
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) {
            aborted_by_cb = true;
            return E_ABORT;
        }
        if (size > 0 && _on_data) {
            int rc = _on_data(_ctx, _index, (const uint8_t *)data, (size_t)size);
            if (rc != 0) {
                aborted_by_cb = true;
                return E_ABORT;
            }
        }
        if (processedSize) *processedSize = size;
        return S_OK;
    }
};

class CExtractCallback Z7_final :
    public IArchiveExtractCallback,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    md7z_password_cb _pw_cb;
    void *_pw_ctx;
    md7z_data_cb _on_data;
    md7z_item_done_cb _on_done;
    void *_user_ctx;
    volatile int32_t *_cancel;
    const std::vector<UInt32> *_filter = nullptr;
    uint32_t _cur_index = 0;
    bool _cur_has_stream = false;

public:
    bool pw_asked = false;
    bool pw_cancelled = false;
    bool aborted = false;
    bool done_early = false;
    int32_t last_op_res = MD7Z_OP_OK;

    Z7_COM_UNKNOWN_IMP_2(IArchiveExtractCallback, ICryptoGetTextPassword)
public:

    CExtractCallback(md7z_password_cb pw_cb, void *pw_ctx,
                     md7z_data_cb on_data, md7z_item_done_cb on_done,
                     void *user_ctx, volatile int32_t *cancel,
                     const std::vector<UInt32> *filter = nullptr)
        : _pw_cb(pw_cb), _pw_ctx(pw_ctx), _on_data(on_data),
          _on_done(on_done), _user_ctx(user_ctx), _cancel(cancel), _filter(filter) {}

    Z7_COM7F_IMF(SetTotal(UInt64)) { return S_OK; }

    Z7_COM7F_IMF(SetCompleted(const UInt64 *)) {
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) {
            aborted = true;
            return E_ABORT;
        }
        return S_OK;
    }

    Z7_COM7F_IMF(GetStream(UInt32 index, ISequentialOutStream **outStream, Int32 askExtractMode)) {
        *outStream = nullptr;
        _cur_index = index;
        _cur_has_stream = false;
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) {
            aborted = true;
            return E_ABORT;
        }
        if (askExtractMode != NArchive::NExtract::NAskMode::kExtract) {
            return S_OK;
        }
        if (_filter && !_filter->empty()) {
            if (index > _filter->back()) {
                done_early = true;
                return E_ABORT;
            }
            if (!std::binary_search(_filter->begin(), _filter->end(), index)) {
                return S_OK; // skip entry in seqMode
            }
        }
        CMyComPtr<ISequentialOutStream> st = new CCallbackOutStream(index, _on_data, _user_ctx, _cancel);
        *outStream = st.Detach();
        _cur_has_stream = true;
        return S_OK;
    }

    Z7_COM7F_IMF(PrepareOperation(Int32)) { return S_OK; }

    Z7_COM7F_IMF(SetOperationResult(Int32 opRes)) {
        if (opRes != MD7Z_OP_OK && last_op_res == MD7Z_OP_OK) {
            last_op_res = opRes;
        }
        if (_on_done && (_cur_has_stream || opRes != MD7Z_OP_OK)) {
            int rc = _on_done(_user_ctx, _cur_index, opRes);
            if (rc != 0) {
                aborted = true;
                return E_ABORT;
            }
        }
        return S_OK;
    }

    Z7_COM7F_IMF(CryptoGetTextPassword(BSTR *password)) {
        return ask_password_bstr(_pw_cb, _pw_ctx, password, &pw_asked, &pw_cancelled);
    }
};

// ---------------- Entry metadata storage ----------------

struct EntryData {
    std::string path;
    std::string symlink_target;
    uint64_t size = 0;
    uint64_t pack_size = 0;
    int64_t mtime_sec = 0;
    uint32_t mtime_nsec = 0;
    uint32_t posix_mode = 0;
    uint32_t win_attrib = 0;
    uint32_t block_index = 0;
    bool has_size = false;
    bool has_mtime = false;
    bool has_posix_mode = false;
    bool has_win_attrib = false;
    bool has_block = false;
    bool is_dir = false;
    bool is_encrypted = false;
    bool is_symlink = false;
    bool is_solid = false;
};

static EntryData read_entry_props(IInArchive *arc, UInt32 idx, const std::string &fallback_name,
                                  bool force_solid, uint32_t *prev_block, uint32_t *next_block) {
    EntryData e;
    NCOM::CPropVariant p;

    if (arc->GetProperty(idx, kpidPath, &p) == S_OK && p.vt == VT_BSTR) {
        e.path = bstr_to_utf8(p.bstrVal);
    }
    if (e.path.empty()) e.path = fallback_name;
    p.Clear();

    if (arc->GetProperty(idx, kpidSymLink, &p) == S_OK && p.vt == VT_BSTR) {
        e.symlink_target = bstr_to_utf8(p.bstrVal);
        if (!e.symlink_target.empty()) e.is_symlink = true;
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidIsDir, &p) == S_OK && p.vt == VT_BOOL) {
        e.is_dir = (p.boolVal != VARIANT_FALSE);
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidSize, &p) == S_OK) {
        if (p.vt == VT_UI8) { e.size = p.uhVal.QuadPart; e.has_size = true; }
        else if (p.vt == VT_UI4) { e.size = p.ulVal; e.has_size = true; }
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidPackSize, &p) == S_OK) {
        if (p.vt == VT_UI8) e.pack_size = p.uhVal.QuadPart;
        else if (p.vt == VT_UI4) e.pack_size = p.ulVal;
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidMTime, &p) == S_OK) {
        e.has_mtime = filetime_to_unix(p, &e.mtime_sec, &e.mtime_nsec);
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidPosixAttrib, &p) == S_OK && p.vt == VT_UI4) {
        e.posix_mode = p.ulVal;
        e.has_posix_mode = true;
        if (S_ISLNK(e.posix_mode)) e.is_symlink = true;
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidAttrib, &p) == S_OK && p.vt == VT_UI4) {
        e.win_attrib = p.ulVal;
        e.has_win_attrib = true;
    }
    p.Clear();

    if (arc->GetProperty(idx, kpidEncrypted, &p) == S_OK && p.vt == VT_BOOL) {
        e.is_encrypted = (p.boolVal != VARIANT_FALSE);
    }
    p.Clear();

    if (force_solid) {
        e.is_solid = true;
        e.has_block = true;
        e.block_index = 0;
    } else {
        bool has_blk = false;
        if (arc->GetProperty(idx, kpidBlock, &p) == S_OK) {
            if (p.vt == VT_UI4) { e.block_index = p.ulVal; has_blk = true; }
            else if (p.vt == VT_I4 && p.lVal >= 0) { e.block_index = (uint32_t)p.lVal; has_blk = true; }
            else if (p.vt == VT_UI8) { e.block_index = (uint32_t)p.uhVal.QuadPart; has_blk = true; }
        }
        p.Clear();

        bool item_solid = false;
        if (arc->GetProperty(idx, kpidSolid, &p) == S_OK && p.vt == VT_BOOL) {
            item_solid = (p.boolVal != VARIANT_FALSE);
        }
        p.Clear();

        if (has_blk) {
            e.has_block = true;
            e.is_solid = item_solid;
        } else if (item_solid && prev_block && next_block) {
            e.is_solid = true;
            e.has_block = true;
            e.block_index = *prev_block;
        } else if (next_block) {
            uint32_t b = (*next_block)++;
            if (prev_block) *prev_block = b;
            e.block_index = b;
            e.has_block = false;
        }
    }
    return e;
}

class CTarListCallback Z7_final :
    public IArchiveExtractCallback,
    public CMyUnknownImp
{
    IInArchive *_tar;
    std::vector<EntryData> *_entries;
public:
    Z7_COM_UNKNOWN_IMP_1(IArchiveExtractCallback)
public:
    CTarListCallback(IInArchive *tar, std::vector<EntryData> *entries)
        : _tar(tar), _entries(entries) {}

    Z7_COM7F_IMF(SetTotal(UInt64)) { return S_OK; }
    Z7_COM7F_IMF(SetCompleted(const UInt64 *)) { return S_OK; }
    Z7_COM7F_IMF(GetStream(UInt32 index, ISequentialOutStream **outStream, Int32)) {
        *outStream = nullptr;
        uint32_t prev = 0, next = 0;
        EntryData e = read_entry_props(_tar, index, "", true, &prev, &next);
        if (index >= _entries->size()) _entries->resize(index + 1);
        (*_entries)[index] = std::move(e);
        return S_OK;
    }
    Z7_COM7F_IMF(PrepareOperation(Int32)) { return S_OK; }
    Z7_COM7F_IMF(SetOperationResult(Int32)) { return S_OK; }
};

class CSinglePipeExtractCallback Z7_final :
    public IArchiveExtractCallback,
    public CMyUnknownImp
{
    std::shared_ptr<CSeqPipe> _pipe;
public:
    HRESULT op_hr = S_OK;
    Z7_COM_UNKNOWN_IMP_1(IArchiveExtractCallback)
public:
    explicit CSinglePipeExtractCallback(std::shared_ptr<CSeqPipe> p) : _pipe(std::move(p)) {}

    Z7_COM7F_IMF(SetTotal(UInt64)) { return S_OK; }
    Z7_COM7F_IMF(SetCompleted(const UInt64 *)) { return S_OK; }
    Z7_COM7F_IMF(GetStream(UInt32 index, ISequentialOutStream **outStream, Int32 askMode)) {
        *outStream = nullptr;
        if (index != 0 || askMode != NArchive::NExtract::NAskMode::kExtract) return S_OK;
        CMyComPtr<ISequentialOutStream> s = new CPipeOutStream(_pipe);
        *outStream = s.Detach();
        return S_OK;
    }
    Z7_COM7F_IMF(PrepareOperation(Int32)) { return S_OK; }
    Z7_COM7F_IMF(SetOperationResult(Int32 opRes)) {
        if (opRes != NArchive::NExtract::NOperationResult::kOK) op_hr = E_FAIL;
        return S_OK;
    }
};

// ---------------- Md7zArchive struct ----------------

struct Md7zArchive {
    std::string path;
    std::string format_name;
    CMyComPtr<IInArchive> outer_arc; // Split or compressed wrapper when chained
    const FormatInfo *outer_fmt = nullptr;
    CMyComPtr<IInArchive> arc;       // Main archive (null when is_chained_tar and idle)
    const FormatInfo *arc_fmt = nullptr;
    std::vector<EntryData> entries;
    bool is_chained_tar = false;
    bool is_solid_archive = false;
    bool is_multivolume = false;
    bool has_encrypted_headers = false;
    uint32_t volume_count = 1;
};

static bool try_open_with_format(
    const FormatInfo &fi,
    IInStream *stream,
    COpenCallback *open_cb,
    CMyComPtr<IInArchive> &out_arc,
    HRESULT *out_hr
) {
    out_arc.Release();
    CMyComPtr<IInArchive> arc;
    HRESULT hr = CreateObject(&fi.clsid, &IID_IInArchive, (void **)&arc);
    if (hr != S_OK || !arc) {
        if (out_hr) *out_hr = hr;
        return false;
    }
    stream->Seek(0, STREAM_SEEK_SET, nullptr);
    UInt64 max_check = (fi.flags & NArcInfoFlags::kPureStartOpen) ? 0 : (1ULL << 20);
    open_cb->pw_asked = false;
    open_cb->pw_cancelled = false;
    open_cb->missing_volume.clear();
    hr = arc->Open(stream, &max_check, open_cb);
    if (out_hr) *out_hr = hr;
    if (hr == S_OK) {
        out_arc = arc;
        return true;
    }
    return false;
}

static bool match_signature_at(const Byte *buf, size_t len, const FormatInfo &fi) {
    if (fi.signatures.empty()) return false;
    for (const auto &sig : fi.signatures) {
        if (sig.empty()) continue;
        if (fi.sig_offset + sig.size() > len) continue;
        if (memcmp(buf + fi.sig_offset, sig.data(), sig.size()) == 0) {
            if (fi.is_arc) {
                UInt32 r = fi.is_arc(buf, len);
                if (r == k_IsArc_Res_NO) continue;
            }
            return true;
        }
    }
    return false;
}

static const FormatInfo *detect_and_open(
    IInStream *stream,
    const std::string &name_hint,
    const char *forced_format,
    COpenCallback *open_cb,
    CMyComPtr<IInArchive> &out_arc,
    bool *out_pw_failed,
    bool *out_pw_cancelled,
    std::string *out_missing_vol
) {
    *out_pw_failed = false;
    *out_pw_cancelled = false;

    if (forced_format && forced_format[0] != '\0') {
        const FormatInfo *fi = find_format_by_name(forced_format);
        if (!fi) return nullptr;
        HRESULT hr = S_OK;
        if (try_open_with_format(*fi, stream, open_cb, out_arc, &hr)) return fi;
        if (!open_cb->missing_volume.empty() && out_missing_vol) *out_missing_vol = open_cb->missing_volume;
        if (open_cb->pw_cancelled) *out_pw_cancelled = true;
        else if (open_cb->pw_asked) *out_pw_failed = true;
        return nullptr;
    }

    // Read header buffer for signature detection (up to 64 KiB)
    std::vector<Byte> hdr(65536);
    UInt32 got = 0;
    stream->Seek(0, STREAM_SEEK_SET, nullptr);
    stream->Read(hdr.data(), (UInt32)hdr.size(), &got);
    hdr.resize(got);

    std::string ext = path_ext_lower(name_hint);

    // 1. Split volumes (.001) - must try Split handler first!
    if (ext == "001") {
        const FormatInfo *split = find_format_by_name("split");
        if (split) {
            HRESULT hr = S_OK;
            if (try_open_with_format(*split, stream, open_cb, out_arc, &hr)) {
                return split;
            }
            if (!open_cb->missing_volume.empty() && out_missing_vol) {
                *out_missing_vol = open_cb->missing_volume;
                return nullptr;
            }
        }
    }

    // Build prioritized candidate list:
    //  a) Signature matches (prefer matching extension if multiple hit)
    //  b) Extension matches
    std::vector<const FormatInfo *> sig_ext, sig_only, ext_only;
    for (const auto &fi : g_formats) {
        if (is_skipped_auto_format(fi)) continue;
        if (fi.name_lower == "split") continue;
        bool m_ext = format_matches_ext(fi, ext);
        bool m_sig = match_signature_at(hdr.data(), hdr.size(), fi);
        if (m_sig && m_ext) sig_ext.push_back(&fi);
        else if (m_sig) sig_only.push_back(&fi);
        else if (m_ext) ext_only.push_back(&fi);
    }

    // Also handle double extensions (.tgz -> gzip, .txz -> xz, etc.)
    if (ext == "tgz") {
        if (auto *f = find_format_by_name("gzip")) sig_ext.insert(sig_ext.begin(), f);
    } else if (ext == "txz") {
        if (auto *f = find_format_by_name("xz")) sig_ext.insert(sig_ext.begin(), f);
    } else if (ext == "tbz2" || ext == "tbz") {
        if (auto *f = find_format_by_name("bzip2")) sig_ext.insert(sig_ext.begin(), f);
    } else if (ext == "tzst") {
        if (auto *f = find_format_by_name("zstd")) sig_ext.insert(sig_ext.begin(), f);
    }

    auto try_list = [&](const std::vector<const FormatInfo *> &list) -> const FormatInfo * {
        for (const FormatInfo *fi : list) {
            HRESULT hr = S_OK;
            if (try_open_with_format(*fi, stream, open_cb, out_arc, &hr)) return fi;
            if (!open_cb->missing_volume.empty() && out_missing_vol) {
                *out_missing_vol = open_cb->missing_volume;
                return nullptr;
            }
            if (open_cb->pw_cancelled) {
                *out_pw_cancelled = true;
                return nullptr;
            }
            if (open_cb->pw_asked) {
                *out_pw_failed = true;
                return nullptr;
            }
        }
        return nullptr;
    };

    if (auto *r = try_list(sig_ext)) return r;
    if (*out_pw_failed || *out_pw_cancelled || (out_missing_vol && !out_missing_vol->empty())) return nullptr;
    if (auto *r = try_list(sig_only)) return r;
    if (*out_pw_failed || *out_pw_cancelled || (out_missing_vol && !out_missing_vol->empty())) return nullptr;
    if (auto *r = try_list(ext_only)) return r;
    return nullptr;
}

static bool probe_inner_is_tar(IInArchive *outer_arc) {
    // Extract up to 512 bytes from item 0 to check tar header
    struct ProbeCtx {
        uint8_t buf[512];
        size_t got = 0;
    } pctx;

    auto on_data = [](void *c, uint32_t, const uint8_t *data, size_t len) -> int {
        auto *pc = (ProbeCtx *)c;
        size_t take = std::min(len, sizeof(pc->buf) - pc->got);
        if (take > 0) {
            memcpy(pc->buf + pc->got, data, take);
            pc->got += take;
        }
        return (pc->got >= sizeof(pc->buf)) ? 1 : 0; // abort early once we have 512 bytes
    };

    CMyComPtr<IArchiveExtractCallback> cb = new CExtractCallback(nullptr, nullptr, on_data, nullptr, &pctx, nullptr);
    UInt32 idx = 0;
    outer_arc->Extract(&idx, 1, 0, cb);
    return is_tar_header_block(pctx.buf, pctx.got);
}

static int run_chained_tar_stream(
    const FormatInfo *outer_fmt,
    IInStream *raw_stream,
    const std::string &archive_path,
    UInt64 raw_size,
    bool is_split_outer,
    md7z_password_cb pw_cb,
    void *pw_ctx,
    const uint32_t *indices,
    uint32_t count,
    bool list_mode,
    std::vector<EntryData> *out_list_entries,
    md7z_data_cb on_data,
    md7z_item_done_cb on_done,
    void *user_ctx,
    volatile int32_t *cancel_flag,
    char *err_buf,
    size_t err_cap
) {
    const FormatInfo *tar_fmt = find_format_by_name("tar");
    if (!tar_fmt) {
        set_err(err_buf, err_cap, "tar handler not available");
        return MD7Z_ERR_UNSUPPORTED;
    }

    // Reopen fresh outer archive instance so we don't collide with other handles
    CMyComPtr<IInArchive> outer_arc;
    CMyComPtr<IInArchive> split_arc;
    auto *ocb = new COpenCallback(archive_path, raw_size, pw_cb, pw_ctx);
    CMyComPtr<IArchiveOpenCallback> ocb_keep = ocb;
    IInStream *outer_stream = raw_stream;
    CMyComPtr<IInStream> split_inner_stream;

    if (is_split_outer) {
        const FormatInfo *split_fmt = find_format_by_name("split");
        HRESULT hr = S_OK;
        if (!split_fmt || !try_open_with_format(*split_fmt, raw_stream, ocb, split_arc, &hr)) {
            set_err(err_buf, err_cap, "failed to reopen split volume");
            return MD7Z_ERR_OPEN_FAILED;
        }
        CMyComPtr<IInArchiveGetStream> gs;
        if (split_arc->QueryInterface(IID_IInArchiveGetStream, (void **)&gs) != S_OK || !gs) {
            set_err(err_buf, err_cap, "split handler lacks IInArchiveGetStream");
            return MD7Z_ERR_OPEN_FAILED;
        }
        CMyComPtr<ISequentialInStream> seq;
        if (gs->GetStream(0, &seq) != S_OK || !seq) {
            set_err(err_buf, err_cap, "failed to get split inner stream");
            return MD7Z_ERR_OPEN_FAILED;
        }
        if (seq->QueryInterface(IID_IInStream, (void **)&split_inner_stream) != S_OK || !split_inner_stream) {
            set_err(err_buf, err_cap, "split inner stream not seekable");
            return MD7Z_ERR_OPEN_FAILED;
        }
        outer_stream = split_inner_stream;
    }

    HRESULT ohr = S_OK;
    if (!try_open_with_format(*outer_fmt, outer_stream, ocb, outer_arc, &ohr)) {
        set_err(err_buf, err_cap, "failed to reopen outer compressed stream");
        return MD7Z_ERR_OPEN_FAILED;
    }

    auto pipe = std::make_shared<CSeqPipe>(256 * 1024);

    // Producer thread runs outer->Extract([0]) into pipe
    std::atomic<HRESULT> prod_hr{S_OK};
    std::thread producer([&]() {
        auto *pcb = new CSinglePipeExtractCallback(pipe);
        CMyComPtr<IArchiveExtractCallback> pcb_keep = pcb;
        UInt32 idx0 = 0;
        HRESULT hr = outer_arc->Extract(&idx0, 1, 0, pcb);
        HRESULT final_hr = (hr != S_OK) ? hr : pcb->op_hr;
        prod_hr.store(final_hr);
        pipe->CloseWrite(final_hr);
    });

    CMyComPtr<IInArchive> tar_arc;
    HRESULT thr = CreateObject(&tar_fmt->clsid, &IID_IInArchive, (void **)&tar_arc);
    int rc = MD7Z_OK;
    if (thr != S_OK || !tar_arc) {
        pipe->Abort();
        producer.join();
        set_err(err_buf, err_cap, "failed to create tar handler");
        return MD7Z_ERR_OPEN_FAILED;
    }

    CMyComPtr<IArchiveOpenSeq> open_seq;
    if (tar_arc->QueryInterface(IID_IArchiveOpenSeq, (void **)&open_seq) != S_OK || !open_seq) {
        pipe->Abort();
        producer.join();
        set_err(err_buf, err_cap, "tar handler lacks IArchiveOpenSeq");
        return MD7Z_ERR_OPEN_FAILED;
    }

    CMyComPtr<ISequentialInStream> pipe_in = new CPipeInStream(pipe);
    thr = open_seq->OpenSeq(pipe_in);
    if (thr != S_OK) {
        pipe->Abort();
        producer.join();
        set_err(err_buf, err_cap, "tar OpenSeq failed");
        return MD7Z_ERR_OPEN_FAILED;
    }

    if (list_mode) {
        auto *lcb = new CTarListCallback(tar_arc, out_list_entries);
        CMyComPtr<IArchiveExtractCallback> lcb_keep = lcb;
        thr = tar_arc->Extract(nullptr, (UInt32)(Int32)-1, 1, lcb);
        pipe->Abort();
        producer.join();
        if (thr != S_OK && out_list_entries->empty()) {
            set_err(err_buf, err_cap, "failed to list tar stream");
            return MD7Z_ERR_OPEN_FAILED;
        }
    } else {
        std::vector<UInt32> sorted;
        const std::vector<UInt32> *filter_ptr = nullptr;
        if (indices && count > 0) {
            sorted.assign(indices, indices + count);
            std::sort(sorted.begin(), sorted.end());
            filter_ptr = &sorted;
        }
        auto *ecb = new CExtractCallback(
            pw_cb, pw_ctx, on_data, on_done, user_ctx, cancel_flag, filter_ptr
        );
        CMyComPtr<IArchiveExtractCallback> ecb_keep = ecb;
        // Always pass allFilesMode to TarHandler in seqMode: TarHandler::Extract
        // indexes _items[indices[i]] even when _stream == NULL (upstream 7-Zip bug).
        thr = tar_arc->Extract(nullptr, (UInt32)(Int32)-1, 0, ecb);
        pipe->Abort();
        producer.join();
        if (ecb->done_early) {
            rc = MD7Z_OK;
        } else if (ecb->aborted || thr == E_ABORT) {
            rc = MD7Z_ERR_CANCELLED;
        } else if (thr != S_OK) {
            set_err(err_buf, err_cap, "tar stream extraction failed");
            rc = MD7Z_ERR_EXTRACT_FAILED;
        }
    }

    tar_arc->Close();
    outer_arc->Close();
    if (split_arc) split_arc->Close();
    return rc;
}

// ---------------- Exported C API ----------------

extern "C" int md7z_init(void) {
    std::call_once(g_init_once, init_formats_impl);
    return g_init_status;
}

extern "C" uint32_t md7z_format_count(void) {
    md7z_init();
    return (uint32_t)g_formats.size();
}

extern "C" const char *md7z_format_name(uint32_t index) {
    md7z_init();
    if (index >= g_formats.size()) return "";
    return g_formats[index].name.c_str();
}

extern "C" const char *md7z_format_exts(uint32_t index) {
    md7z_init();
    if (index >= g_formats.size()) return "";
    return g_formats[index].exts_raw.c_str();
}

extern "C" int md7z_has_rar(void) {
#ifdef DISABLE_RAR
    return 0;
#else
    md7z_init();
    return find_format_by_name("rar") != nullptr ? 1 : 0;
#endif
}

extern "C" int md7z_open(
    const char *path,
    const char *forced_format,
    md7z_password_cb pw_cb,
    void *pw_ctx,
    Md7zArchive **out_handle,
    char *err_buf,
    size_t err_cap
) {
    if (!path || !out_handle) {
        set_err(err_buf, err_cap, "invalid arguments");
        return MD7Z_ERR_INVALID_ARG;
    }
    *out_handle = nullptr;
    if (md7z_init() != MD7Z_OK) {
        set_err(err_buf, err_cap, "7-Zip format registry failed to initialize");
        return MD7Z_ERR_OPEN_FAILED;
    }

    int err = 0;
    struct stat st;
    if (stat(path, &st) != 0) {
        set_err(err_buf, err_cap, strerror(errno));
        return MD7Z_ERR_IO;
    }
    CFdInStream *raw_spec = CFdInStream::OpenPath(path, &err);
    if (!raw_spec) {
        set_err(err_buf, err_cap, strerror(err));
        return MD7Z_ERR_IO;
    }
    CMyComPtr<IInStream> raw_stream = raw_spec;
    auto *open_cb = new COpenCallback(path, (UInt64)st.st_size, pw_cb, pw_ctx);
    CMyComPtr<IArchiveOpenCallback> open_cb_keep = open_cb;

    CMyComPtr<IInArchive> outer_arc;
    bool pw_failed = false, pw_cancelled = false;
    std::string missing_vol;
    const FormatInfo *fmt = detect_and_open(
        raw_stream, path, forced_format, open_cb, outer_arc, &pw_failed, &pw_cancelled, &missing_vol
    );
    if (!fmt) {
        if (!missing_vol.empty()) {
            std::string msg = "missing volume: " + missing_vol;
            set_err(err_buf, err_cap, msg.c_str());
            return MD7Z_ERR_MISSING_VOLUME;
        }
        if (pw_cancelled) {
            set_err(err_buf, err_cap, "password cancelled");
            return MD7Z_ERR_CANCELLED;
        }
        if (pw_failed) {
            set_err(err_buf, err_cap, "wrong password or encrypted headers");
            return MD7Z_ERR_WRONG_PASSWORD;
        }
        set_err(err_buf, err_cap, "unrecognized or invalid archive format");
        return MD7Z_ERR_NOT_ARCHIVE;
    }

    std::unique_ptr<Md7zArchive> h(new Md7zArchive());
    h->path = path;
    h->is_multivolume = (open_cb->volume_count > 1);
    h->volume_count = open_cb->volume_count;

    bool is_split_outer = false;
    IInStream *stage_stream = raw_stream;
    CMyComPtr<IInStream> split_inner_stream;
    std::string stage_name = path;

    // Handle Split handler chaining (.7z.001, .zip.001, .tar.gz.001, etc.)
    if (fmt->name_lower == "split") {
        is_split_outer = true;
        h->is_multivolume = true;
        h->outer_arc = outer_arc;
        h->outer_fmt = fmt;

        // Check if Split found all expected volumes by inspecting kpidNumVolumes / Open
        CMyComPtr<IInArchiveGetStream> gs;
        if (outer_arc->QueryInterface(IID_IInArchiveGetStream, (void **)&gs) != S_OK || !gs) {
            set_err(err_buf, err_cap, "split handler does not expose combined stream");
            return MD7Z_ERR_OPEN_FAILED;
        }
        CMyComPtr<ISequentialInStream> seq;
        if (gs->GetStream(0, &seq) != S_OK || !seq) {
            set_err(err_buf, err_cap, "failed to obtain split volume stream");
            return MD7Z_ERR_OPEN_FAILED;
        }
        if (seq->QueryInterface(IID_IInStream, (void **)&split_inner_stream) != S_OK || !split_inner_stream) {
            set_err(err_buf, err_cap, "split volume stream is not seekable");
            return MD7Z_ERR_OPEN_FAILED;
        }
        stage_stream = split_inner_stream;
        stage_name = strip_last_ext(path); // drop .001

        CMyComPtr<IInArchive> inner_arc;
        const FormatInfo *inner_fmt = detect_and_open(
            stage_stream, stage_name, nullptr, open_cb, inner_arc, &pw_failed, &pw_cancelled, &missing_vol
        );
        if (!inner_fmt) {
            if (!missing_vol.empty()) {
                std::string msg = "missing volume: " + missing_vol;
                set_err(err_buf, err_cap, msg.c_str());
                return MD7Z_ERR_MISSING_VOLUME;
            }
            if (pw_cancelled) {
                set_err(err_buf, err_cap, "password cancelled");
                return MD7Z_ERR_CANCELLED;
            }
            if (pw_failed) {
                set_err(err_buf, err_cap, "wrong password");
                return MD7Z_ERR_WRONG_PASSWORD;
            }
            // Fall back to exposing raw split file if inner format unknown
            h->arc = outer_arc;
            h->arc_fmt = fmt;
            h->format_name = fmt->name;
            goto enumerate_direct;
        }
        outer_arc = inner_arc;
        fmt = inner_fmt;
    }

    // Check if wrapper format contains a tar archive (.tar.gz, .tar.xz, .tar.bz2, .tar.zst, etc.)
    if (is_wrapper_format(fmt->name_lower) && !forced_format) {
        UInt32 num_items = 0;
        outer_arc->GetNumberOfItems(&num_items);
        if (num_items == 1) {
            std::string inner_name = strip_last_ext(stage_name);
            NCOM::CPropVariant p;
            if (outer_arc->GetProperty(0, kpidPath, &p) == S_OK && p.vt == VT_BSTR) {
                std::string pn = bstr_to_utf8(p.bstrVal);
                if (!pn.empty()) inner_name = pn;
            }
            bool looks_tar = has_tar_double_ext(stage_name) ||
                             lower_ascii(path_ext_lower(inner_name)) == "tar";
            if (!looks_tar) {
                looks_tar = probe_inner_is_tar(outer_arc);
            }
            if (looks_tar) {
                h->is_chained_tar = true;
                h->is_solid_archive = true;
                h->outer_fmt = fmt;
                h->outer_arc = outer_arc;
                h->format_name = "tar+" + fmt->name_lower;
                int lrc = run_chained_tar_stream(
                    fmt, raw_stream, path, (UInt64)st.st_size, is_split_outer,
                    pw_cb, pw_ctx, nullptr, 0, true, &h->entries,
                    nullptr, nullptr, nullptr, nullptr, err_buf, err_cap
                );
                if (lrc == MD7Z_OK) {
                    *out_handle = h.release();
                    return MD7Z_OK;
                }
                // If tar probe failed, fall back to direct compressed file
                h->is_chained_tar = false;
                h->is_solid_archive = false;
                h->entries.clear();
            }
        }
    }

    h->arc = outer_arc;
    h->arc_fmt = fmt;
    h->format_name = is_split_outer ? ("split+" + fmt->name_lower) : fmt->name_lower;

enumerate_direct:
    {
        NCOM::CPropVariant ap;
        if (h->arc->GetArchiveProperty(kpidSolid, &ap) == S_OK && ap.vt == VT_BOOL) {
            h->is_solid_archive = (ap.boolVal != VARIANT_FALSE);
        }
        ap.Clear();
        if (h->arc->GetArchiveProperty(kpidNumVolumes, &ap) == S_OK) {
            if (ap.vt == VT_UI4 && ap.ulVal > 1) {
                h->is_multivolume = true;
                h->volume_count = ap.ulVal;
            }
        }
        ap.Clear();
        if (open_cb->pw_asked) {
            h->has_encrypted_headers = true;
        }
        // Check for missing start / unavailable volume error flags
        if (h->arc->GetArchiveProperty(kpidErrorFlags, &ap) == S_OK && ap.vt == VT_UI4) {
            if (ap.ulVal & kpv_ErrorFlags_EncryptedHeadersError) {
                h->has_encrypted_headers = true;
            }
        }

        UInt32 num = 0;
        if (h->arc->GetNumberOfItems(&num) != S_OK) {
            set_err(err_buf, err_cap, "failed to get item count");
            return MD7Z_ERR_OPEN_FAILED;
        }
        std::string fallback_inner = strip_last_ext(stage_name);
        h->entries.reserve(num);
        uint32_t prev_block = 0;
        uint32_t next_block = 0;
        for (UInt32 i = 0; i < num; i++) {
            EntryData e = read_entry_props(h->arc, i, (num == 1 ? fallback_inner : ""), false, &prev_block, &next_block);
            if (e.is_solid) h->is_solid_archive = true;
            h->entries.push_back(std::move(e));
        }
    }

    *out_handle = h.release();
    return MD7Z_OK;
}

extern "C" void md7z_close(Md7zArchive *handle) {
    if (!handle) return;
    if (handle->arc) {
        handle->arc->Close();
        handle->arc.Release();
    }
    if (handle->outer_arc) {
        handle->outer_arc->Close();
        handle->outer_arc.Release();
    }
    delete handle;
}

extern "C" const char *md7z_archive_format(const Md7zArchive *handle) {
    return handle ? handle->format_name.c_str() : "";
}

extern "C" int md7z_archive_is_solid(const Md7zArchive *handle) {
    return (handle && handle->is_solid_archive) ? 1 : 0;
}

extern "C" int md7z_archive_is_multivolume(const Md7zArchive *handle) {
    return (handle && handle->is_multivolume) ? 1 : 0;
}

extern "C" uint32_t md7z_archive_volume_count(const Md7zArchive *handle) {
    return handle ? handle->volume_count : 0;
}

extern "C" int md7z_archive_has_encrypted_headers(const Md7zArchive *handle) {
    return (handle && handle->has_encrypted_headers) ? 1 : 0;
}

extern "C" int md7z_archive_is_chained_tar(const Md7zArchive *handle) {
    return (handle && handle->is_chained_tar) ? 1 : 0;
}

extern "C" uint32_t md7z_entry_count(const Md7zArchive *handle) {
    return handle ? (uint32_t)handle->entries.size() : 0;
}

extern "C" int md7z_get_entry(const Md7zArchive *handle, uint32_t index, Md7zEntry *out) {
    if (!handle || !out || index >= handle->entries.size()) return MD7Z_ERR_INVALID_ARG;
    const EntryData &e = handle->entries[index];
    memset(out, 0, sizeof(*out));
    out->path = e.path.c_str();
    out->path_len = e.path.size();
    out->symlink_target = e.symlink_target.c_str();
    out->symlink_len = e.symlink_target.size();
    out->size = e.size;
    out->pack_size = e.pack_size;
    out->mtime_sec = e.mtime_sec;
    out->mtime_nsec = e.mtime_nsec;
    out->posix_mode = e.posix_mode;
    out->win_attrib = e.win_attrib;
    out->block_index = e.block_index;
    out->has_size = e.has_size ? 1 : 0;
    out->has_mtime = e.has_mtime ? 1 : 0;
    out->has_posix_mode = e.has_posix_mode ? 1 : 0;
    out->has_win_attrib = e.has_win_attrib ? 1 : 0;
    out->has_block = e.has_block ? 1 : 0;
    out->is_dir = e.is_dir ? 1 : 0;
    out->is_encrypted = e.is_encrypted ? 1 : 0;
    out->is_symlink = e.is_symlink ? 1 : 0;
    out->is_solid = e.is_solid ? 1 : 0;
    return MD7Z_OK;
}

extern "C" int md7z_extract(
    Md7zArchive *handle,
    const uint32_t *indices,
    uint32_t count,
    md7z_password_cb pw_cb,
    void *pw_ctx,
    md7z_data_cb on_data,
    md7z_item_done_cb on_done,
    void *user_ctx,
    volatile int32_t *cancel_flag,
    char *err_buf,
    size_t err_cap
) {
    if (!handle) {
        set_err(err_buf, err_cap, "null archive handle");
        return MD7Z_ERR_INVALID_ARG;
    }

    if (handle->is_chained_tar) {
        struct stat st;
        if (stat(handle->path.c_str(), &st) != 0) {
            set_err(err_buf, err_cap, strerror(errno));
            return MD7Z_ERR_IO;
        }
        int err = 0;
        CFdInStream *raw_spec = CFdInStream::OpenPath(handle->path, &err);
        if (!raw_spec) {
            set_err(err_buf, err_cap, strerror(err));
            return MD7Z_ERR_IO;
        }
        CMyComPtr<IInStream> raw_stream = raw_spec;
        bool is_split = (path_ext_lower(handle->path) == "001");
        return run_chained_tar_stream(
            handle->outer_fmt, raw_stream, handle->path, (UInt64)st.st_size, is_split,
            pw_cb, pw_ctx, indices, count, false, nullptr,
            on_data, on_done, user_ctx, cancel_flag, err_buf, err_cap
        );
    }

    if (!handle->arc) {
        set_err(err_buf, err_cap, "archive is not open");
        return MD7Z_ERR_INVALID_ARG;
    }

    auto *ecb = new CExtractCallback(
        pw_cb, pw_ctx, on_data, on_done, user_ctx, cancel_flag
    );
    CMyComPtr<IArchiveExtractCallback> ecb_keep = ecb;

    std::vector<UInt32> sorted;
    const UInt32 *idxs = nullptr;
    UInt32 num = (UInt32)(Int32)-1;
    if (indices && count > 0) {
        sorted.assign(indices, indices + count);
        std::sort(sorted.begin(), sorted.end());
        idxs = sorted.data();
        num = (UInt32)sorted.size();
    }

    HRESULT hr = handle->arc->Extract(idxs, num, 0, ecb);
    if (ecb->pw_cancelled) {
        set_err(err_buf, err_cap, "password cancelled");
        return MD7Z_ERR_CANCELLED;
    }
    if (ecb->last_op_res == MD7Z_OP_WRONG_PASSWORD ||
        (ecb->pw_asked && (ecb->last_op_res == MD7Z_OP_DATA_ERROR || ecb->last_op_res == MD7Z_OP_CRC_ERROR))) {
        set_err(err_buf, err_cap, "wrong password");
        return MD7Z_ERR_WRONG_PASSWORD;
    }
    if (ecb->aborted || hr == E_ABORT) {
        return MD7Z_ERR_CANCELLED;
    }
    if (ecb->last_op_res != MD7Z_OP_OK) {
        set_err(err_buf, err_cap, "extraction failed");
        return MD7Z_ERR_EXTRACT_FAILED;
    }
    if (hr != S_OK) {
        set_err(err_buf, err_cap, "extraction failed");
        return MD7Z_ERR_EXTRACT_FAILED;
    }
    return MD7Z_OK;
}

// ---------------- Create / Update ----------------

class CUpdateCallback Z7_final :
    public IArchiveUpdateCallback,
    public ICryptoGetTextPassword2,
    public CMyUnknownImp
{
    const Md7zCreateItem *_items;
    uint32_t _count;
    std::string _password;
    bool _has_password;
    md7z_progress_cb _progress;
    void *_ctx;
    volatile int32_t *_cancel;
    uint64_t _total = 0;

public:
    Z7_COM_UNKNOWN_IMP_2(IArchiveUpdateCallback, ICryptoGetTextPassword2)
public:

    CUpdateCallback(const Md7zCreateItem *items, uint32_t count, const char *pw,
                    md7z_progress_cb progress, void *ctx, volatile int32_t *cancel)
        : _items(items), _count(count), _has_password(pw && pw[0] != '\0'),
          _progress(progress), _ctx(ctx), _cancel(cancel) {
        if (_has_password) _password = pw;
        for (uint32_t i = 0; i < count; i++) {
            if (!items[i].is_dir && !items[i].is_symlink) _total += items[i].size;
        }
    }

    ~CUpdateCallback() {
        if (!_password.empty()) {
            secure_zero(&_password[0], _password.size());
        }
    }

    Z7_COM7F_IMF(SetTotal(UInt64 size)) {
        _total = size;
        return S_OK;
    }

    Z7_COM7F_IMF(SetCompleted(const UInt64 *completeValue)) {
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) return E_ABORT;
        if (_progress && completeValue) {
            if (_progress(_ctx, *completeValue, _total) != 0) return E_ABORT;
        }
        return S_OK;
    }

    Z7_COM7F_IMF(GetUpdateItemInfo(UInt32, Int32 *newData, Int32 *newProps, UInt32 *indexInArchive)) {
        if (newData) *newData = 1;
        if (newProps) *newProps = 1;
        if (indexInArchive) *indexInArchive = (UInt32)(Int32)-1;
        return S_OK;
    }

    Z7_COM7F_IMF(GetProperty(UInt32 index, PROPID propID, PROPVARIANT *value)) {
        NCOM::CPropVariant prop;
        if (index >= _count) return E_INVALIDARG;
        const Md7zCreateItem &it = _items[index];
        switch (propID) {
            case kpidPath:
                prop = utf8_to_ustring(it.arc_path ? it.arc_path : "");
                break;
            case kpidIsDir:
                prop = (bool)(it.is_dir != 0);
                break;
            case kpidSize:
                prop = (UInt64)((it.is_dir || it.is_symlink) ? 0 : it.size);
                break;
            case kpidIsAnti:
                prop = false;
                break;
            case kpidAttrib:
                prop = (UInt32)(it.is_dir ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL);
                break;
            case kpidPosixAttrib:
                if (it.posix_mode != 0) prop = (UInt32)it.posix_mode;
                break;
            case kpidMTime:
            case kpidCTime:
            case kpidATime:
                if (it.mtime_sec != 0) {
                    PROPVARIANT ft = unix_to_filetime_prop(it.mtime_sec, it.mtime_nsec);
                    *value = ft;
                    return S_OK;
                }
                break;
            case kpidSymLink:
                if (it.is_symlink && it.symlink_target) {
                    prop = utf8_to_ustring(it.symlink_target);
                }
                break;
        }
        return prop.Detach(value);
    }

    Z7_COM7F_IMF(GetStream(UInt32 index, ISequentialInStream **inStream)) {
        *inStream = nullptr;
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) return E_ABORT;
        if (index >= _count) return E_INVALIDARG;
        const Md7zCreateItem &it = _items[index];
        if (it.is_dir || it.is_symlink) return S_OK;
        int err = 0;
        CFdInStream *st = CFdInStream::OpenPath(it.fs_path, &err);
        if (!st) return S_FALSE;
        CMyComPtr<ISequentialInStream> ptr = st;
        *inStream = ptr.Detach();
        return S_OK;
    }

    Z7_COM7F_IMF(SetOperationResult(Int32)) { return S_OK; }

    Z7_COM7F_IMF(CryptoGetTextPassword2(Int32 *passwordIsDefined, BSTR *password)) {
        *password = nullptr;
        *passwordIsDefined = _has_password ? 1 : 0;
        if (_has_password) {
            UString us = utf8_to_ustring(_password);
            *password = SysAllocString((const wchar_t *)us);
            if (us.Len() > 0) secure_zero(us.GetBuf(), us.Len() * sizeof(wchar_t));
            if (!*password) return E_OUTOFMEMORY;
        }
        return S_OK;
    }
};

class CSinglePipeUpdateCallback Z7_final :
    public IArchiveUpdateCallback,
    public CMyUnknownImp
{
    std::string _inner_name;
    UInt64 _est_size;
    std::shared_ptr<CSeqPipe> _pipe;
    md7z_progress_cb _progress;
    void *_ctx;
    volatile int32_t *_cancel;

public:
    Z7_COM_UNKNOWN_IMP_1(IArchiveUpdateCallback)
public:

    CSinglePipeUpdateCallback(const std::string &inner_name, UInt64 est_size,
                              std::shared_ptr<CSeqPipe> pipe,
                              md7z_progress_cb progress, void *ctx, volatile int32_t *cancel)
        : _inner_name(inner_name), _est_size(est_size), _pipe(std::move(pipe)),
          _progress(progress), _ctx(ctx), _cancel(cancel) {}

    Z7_COM7F_IMF(SetTotal(UInt64)) { return S_OK; }
    Z7_COM7F_IMF(SetCompleted(const UInt64 *completeValue)) {
        if (_cancel && __atomic_load_n(_cancel, __ATOMIC_RELAXED) != 0) return E_ABORT;
        if (_progress && completeValue) {
            if (_progress(_ctx, *completeValue, _est_size) != 0) return E_ABORT;
        }
        return S_OK;
    }
    Z7_COM7F_IMF(GetUpdateItemInfo(UInt32, Int32 *newData, Int32 *newProps, UInt32 *indexInArchive)) {
        if (newData) *newData = 1;
        if (newProps) *newProps = 1;
        if (indexInArchive) *indexInArchive = (UInt32)(Int32)-1;
        return S_OK;
    }
    Z7_COM7F_IMF(GetProperty(UInt32, PROPID propID, PROPVARIANT *value)) {
        NCOM::CPropVariant prop;
        if (propID == kpidPath) prop = utf8_to_ustring(_inner_name);
        else if (propID == kpidIsDir) prop = false;
        else if (propID == kpidSize) prop = (UInt64)_est_size;
        return prop.Detach(value);
    }
    Z7_COM7F_IMF(GetStream(UInt32, ISequentialInStream **inStream)) {
        CMyComPtr<ISequentialInStream> s = new CPipeInStream(_pipe);
        *inStream = s.Detach();
        return S_OK;
    }
    Z7_COM7F_IMF(SetOperationResult(Int32)) { return S_OK; }
};

static void set_archive_props(IOutArchive *out_arc, const std::string &fmt_lower,
                              bool has_password, int encrypt_headers, int level) {
    CMyComPtr<ISetProperties> sp;
    if (out_arc->QueryInterface(IID_ISetProperties, (void **)&sp) != S_OK || !sp) return;

    std::vector<const wchar_t *> names;
    std::vector<PROPVARIANT> vals;

    auto add_u32 = [&](const wchar_t *k, UInt32 v) {
        PROPVARIANT p;
        memset(&p, 0, sizeof(p));
        p.vt = VT_UI4;
        p.ulVal = v;
        names.push_back(k);
        vals.push_back(p);
    };
    auto add_bool = [&](const wchar_t *k, bool v) {
        PROPVARIANT p;
        memset(&p, 0, sizeof(p));
        p.vt = VT_BOOL;
        p.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE;
        names.push_back(k);
        vals.push_back(p);
    };
    auto add_str = [&](const wchar_t *k, const wchar_t *v) {
        PROPVARIANT p;
        memset(&p, 0, sizeof(p));
        p.vt = VT_BSTR;
        p.bstrVal = SysAllocString(v);
        names.push_back(k);
        vals.push_back(p);
    };

    if (level >= 0 && level <= 9) {
        add_u32(L"x", (UInt32)level);
    }
    if (fmt_lower == "zip" && has_password) {
        add_str(L"em", L"AES256");
    }
    if (fmt_lower == "7z" && has_password && encrypt_headers) {
        add_bool(L"he", true);
    }

    if (!names.empty()) {
        sp->SetProperties(names.data(), vals.data(), (UInt32)names.size());
    }
    for (auto &p : vals) {
        if (p.vt == VT_BSTR && p.bstrVal) SysFreeString(p.bstrVal);
    }
}

extern "C" int md7z_can_create_format(const char *format) {
    if (!format) return 0;
    md7z_init();
    std::string l = lower_ascii(format);
    if (l == "zip" || l == "7z" || l == "tar" ||
        l == "tar.gz" || l == "tgz" ||
        l == "tar.xz" || l == "txz" ||
        l == "tar.bz2" || l == "tbz2" ||
        l == "gz" || l == "gzip" ||
        l == "xz" || l == "bz2" || l == "bzip2") {
        return 1;
    }
    return 0;
}

extern "C" int md7z_create(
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
) {
    if (!out_path || !format) {
        set_err(err_buf, err_cap, "invalid arguments");
        return MD7Z_ERR_INVALID_ARG;
    }
    if (md7z_init() != MD7Z_OK) {
        set_err(err_buf, err_cap, "7-Zip failed to initialize");
        return MD7Z_ERR_CREATE_FAILED;
    }

    std::string fl = lower_ascii(format);
    std::string outer_name;
    bool is_tar_chained = false;
    if (fl == "tar.gz" || fl == "tgz") { is_tar_chained = true; outer_name = "gzip"; }
    else if (fl == "tar.xz" || fl == "txz") { is_tar_chained = true; outer_name = "xz"; }
    else if (fl == "tar.bz2" || fl == "tbz2" || fl == "tbz") { is_tar_chained = true; outer_name = "bzip2"; }
    else if (fl == "gz") { outer_name = "gzip"; }
    else if (fl == "bz2") { outer_name = "bzip2"; }
    else if (fl == "tar.zst" || fl == "tzst" || fl == "zst" || fl == "zstd") {
        set_err(err_buf, err_cap, "zstd creation is not supported by vendored 7-Zip (read-only)");
        return MD7Z_ERR_UNSUPPORTED;
    } else {
        outer_name = fl;
    }

    const FormatInfo *out_fmt = find_format_by_name(outer_name.c_str());
    if (!out_fmt || !out_fmt->can_update) {
        std::string msg = "format not supported for creation: " + fl;
        set_err(err_buf, err_cap, msg.c_str());
        return MD7Z_ERR_UNSUPPORTED;
    }

    int fd = open(out_path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) {
        set_err(err_buf, err_cap, strerror(errno));
        return MD7Z_ERR_IO;
    }
    CMyComPtr<IOutStream> file_out = new CFdOutStream(fd, cancel_flag);

    if (is_tar_chained) {
        const FormatInfo *tar_fmt = find_format_by_name("tar");
        if (!tar_fmt || !tar_fmt->can_update) {
            set_err(err_buf, err_cap, "tar encoder unavailable");
            return MD7Z_ERR_UNSUPPORTED;
        }
        CMyComPtr<IOutArchive> tar_arc, outer_arc;
        if (CreateObject(&tar_fmt->clsid, &IID_IOutArchive, (void **)&tar_arc) != S_OK ||
            CreateObject(&out_fmt->clsid, &IID_IOutArchive, (void **)&outer_arc) != S_OK) {
            set_err(err_buf, err_cap, "failed to create tar/compressor handlers");
            return MD7Z_ERR_CREATE_FAILED;
        }
        set_archive_props(outer_arc, outer_name, false, 0, level);

        UInt64 est_tar_size = 1024;
        for (uint32_t i = 0; i < item_count; i++) {
            est_tar_size += 512;
            if (!items[i].is_dir && !items[i].is_symlink) {
                est_tar_size += ((items[i].size + 511) / 512) * 512;
            }
        }

        auto pipe = std::make_shared<CSeqPipe>(256 * 1024);
        std::atomic<HRESULT> tar_hr{S_OK};
        std::thread tar_thread([&]() {
            CMyComPtr<IOutStream> dummy_unused;
            CMyComPtr<ISequentialOutStream> p_out = new CPipeOutStream(pipe);
            auto *ucb = new CUpdateCallback(
                items, item_count, nullptr, nullptr, nullptr, cancel_flag
            );
            CMyComPtr<IArchiveUpdateCallback> ucb_keep = ucb;
            HRESULT hr = tar_arc->UpdateItems(p_out, item_count, ucb);
            tar_hr.store(hr);
            pipe->CloseWrite(hr);
        });

        std::string inner_tar_name = strip_last_ext(path_basename(out_path));
        if (lower_ascii(path_ext_lower(inner_tar_name)) != "tar") {
            inner_tar_name += ".tar";
        }
        auto *outer_cb = new CSinglePipeUpdateCallback(
            inner_tar_name, est_tar_size, pipe, on_progress, user_ctx, cancel_flag
        );
        CMyComPtr<IArchiveUpdateCallback> outer_cb_keep = outer_cb;
        HRESULT ohr = outer_arc->UpdateItems(file_out, 1, outer_cb);
        pipe->Abort();
        tar_thread.join();

        if (ohr == E_ABORT || tar_hr.load() == E_ABORT) {
            unlink(out_path);
            return MD7Z_ERR_CANCELLED;
        }
        if (ohr != S_OK || tar_hr.load() != S_OK) {
            unlink(out_path);
            set_err(err_buf, err_cap, "failed to create compressed tar archive");
            return MD7Z_ERR_CREATE_FAILED;
        }
        return MD7Z_OK;
    }

    CMyComPtr<IOutArchive> out_arc;
    if (CreateObject(&out_fmt->clsid, &IID_IOutArchive, (void **)&out_arc) != S_OK || !out_arc) {
        set_err(err_buf, err_cap, "failed to create output handler");
        return MD7Z_ERR_CREATE_FAILED;
    }
    bool has_pw = (password && password[0] != '\0');
    set_archive_props(out_arc, out_fmt->name_lower, has_pw, encrypt_headers, level);

    auto *ucb = new CUpdateCallback(
        items, item_count, password, on_progress, user_ctx, cancel_flag
    );
    CMyComPtr<IArchiveUpdateCallback> ucb_keep = ucb;
    HRESULT hr = out_arc->UpdateItems(file_out, item_count, ucb);
    if (hr == E_ABORT) {
        unlink(out_path);
        return MD7Z_ERR_CANCELLED;
    }
    if (hr != S_OK) {
        unlink(out_path);
        set_err(err_buf, err_cap, "archive creation failed");
        return MD7Z_ERR_CREATE_FAILED;
    }
    return MD7Z_OK;
}
