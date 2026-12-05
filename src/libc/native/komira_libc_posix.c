// Non-variadic C wrappers over the POSIX file, directory, lock and
// memory-map calls the libc package makes.
//
// Why wrappers: `open`, `openat` and `fcntl` are variadic in C, and a Mojo
// `external_call` cannot pass arguments through a C variadic ABI safely; each
// wrapper here has a fixed arity. The remaining wrappers fix the integer
// widths at the boundary (`off_t`, `size_t`, `mode_t` differ by platform) so
// the Mojo side always passes `Int64`/`UInt64`/`Int32`.
//
// Every function takes plain integers or caller-owned buffers, and no
// pointer argument is kept past the call; the memory-map calls return the
// mapping, which the caller owns and unmaps (komira_munmap for a file
// mapping, komira_libc_munmap_anon for an anonymous one). The memory-map
// counters are process-resident statics updated with relaxed atomics: they
// carry no happens-before guarantee and are only read as totals.
//
// This file is the only definition of these symbols. A package that needs one
// of them depends on libc rather than defining its own copy.

#if defined(__APPLE__)
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#endif
// fallocate(2) and its FALLOC_FL_* modes are GNU extensions of glibc.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

// ---------------------------------------------------------------------------
// File descriptors.
// ---------------------------------------------------------------------------

// Set O_NONBLOCK; -1 if the current flags cannot be read.
int komira_fcntl_set_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

int komira_openat_creat(int dirfd, const char *path, int oflag, int mode) {
    return openat(dirfd, path, oflag, (mode_t)mode);
}

int komira_open_ro(const char *path) {
    return openat(AT_FDCWD, path, O_RDONLY);
}

long long komira_write_bytes(int fd, const void *buf, unsigned long count) {
    return (long long)write(fd, buf, (size_t)count);
}

long long komira_writev_iov(int fd, const struct iovec *iov, int iovcnt) {
    return (long long)writev(fd, iov, iovcnt);
}

long long komira_pwrite(int fd, const void *buf, unsigned long count,
                        long long offset) {
    return (long long)pwrite(fd, buf, (size_t)count, (off_t)offset);
}

int komira_ftruncate(int fd, long long length) {
    return ftruncate(fd, (off_t)length);
}

int komira_fsync(int fd) {
    return fsync(fd);
}

long long komira_lseek_end(int fd) {
    return (long long)lseek(fd, (off_t)0, SEEK_END);
}

// File size in bytes, or -1 if fstat fails.
long long komira_fstat_size(int fd) {
    struct stat st;
    if (fstat(fd, &st) != 0) {
        return -1;
    }
    return (long long)st.st_size;
}

// ---------------------------------------------------------------------------
// Memory maps.
// ---------------------------------------------------------------------------

static _Atomic long long _mmap_ro_calls = 0;

// Map the first `length` bytes of `fd` read-only and private; NULL on failure.
void *komira_mmap_ro(int fd, long long length) {
    void *p = mmap(NULL, (size_t)length, PROT_READ, MAP_PRIVATE, fd, (off_t)0);
    if (p == MAP_FAILED) {
        return NULL;
    }
    atomic_fetch_add_explicit(&_mmap_ro_calls, 1, memory_order_relaxed);
    return p;
}

// Number of successful komira_mmap_ro calls in this process.
long long komira_mmap_ro_count(void) {
    return atomic_load_explicit(&_mmap_ro_calls, memory_order_relaxed);
}

int komira_munmap(void *addr, unsigned long length) {
    return munmap(addr, (size_t)length);
}

static _Atomic long long _madvise_willneed_bytes_total = 0;

// Total bytes passed to MADV_WILLNEED by the two calls below.
long long komira_madvise_willneed_bytes(void) {
    return atomic_load_explicit(&_madvise_willneed_bytes_total,
                                memory_order_relaxed);
}

int komira_madvise_willneed(void *addr, unsigned long length) {
    atomic_fetch_add_explicit(&_madvise_willneed_bytes_total,
                              (long long)length, memory_order_relaxed);
    return madvise(addr, (size_t)length, MADV_WILLNEED);
}

// MADV_WILLNEED over [offset, offset + length) of a mapping of `region_len`
// bytes at `base`. The start is rounded down to a page boundary and the span
// rounded up to whole pages, but never past the end of the mapping (advising
// an address range outside the mapping fails with ENOMEM). Returns -1 for an
// empty or out-of-range request.
int komira_madvise_willneed_range(void *base,
                                  unsigned long long region_len,
                                  unsigned long long offset,
                                  unsigned long long length) {
    if (base == NULL || region_len == 0 || length == 0) {
        return -1;
    }
    if (offset >= region_len) {
        return -1;
    }
    unsigned long long end = offset + length;
    if (end < offset) {  // overflow
        return -1;
    }
    if (end > region_len) {
        end = region_len;
    }
    long ps_signed = sysconf(_SC_PAGESIZE);
    unsigned long long ps =
        (ps_signed > 0) ? (unsigned long long)ps_signed : 4096ULL;
    unsigned long long start = offset - (offset % ps);
    unsigned long long span = end - start;
    unsigned long long rem = span % ps;
    if (rem != 0) {
        unsigned long long pad = ps - rem;
        if (start + span + pad <= region_len) {
            span += pad;
        } else {
            span = region_len - start;
        }
    }
    atomic_fetch_add_explicit(&_madvise_willneed_bytes_total,
                              (long long)span, memory_order_relaxed);
    return madvise((char *)base + start, (size_t)span, MADV_WILLNEED);
}

// ---------------------------------------------------------------------------
// Paths.
// ---------------------------------------------------------------------------

// Fill out5 with {size, mtime_ns, inode, device, age_ns} for `path`, where
// age_ns is the wall-clock time since the last modification. -1 if stat fails.
int komira_stat_identity(const char *path, long long *out5) {
    struct stat st;
    if (stat(path, &st) != 0) {
        return -1;
    }
    long long mtime_ns;
#if defined(__APPLE__)
    mtime_ns = (long long)st.st_mtimespec.tv_sec * 1000000000LL +
               (long long)st.st_mtimespec.tv_nsec;
#else
    mtime_ns = (long long)st.st_mtim.tv_sec * 1000000000LL +
               (long long)st.st_mtim.tv_nsec;
#endif
    struct timespec now;
    long long now_ns;
    if (clock_gettime(CLOCK_REALTIME, &now) != 0) {
        now_ns = mtime_ns;
    } else {
        now_ns = (long long)now.tv_sec * 1000000000LL + (long long)now.tv_nsec;
    }
    out5[0] = (long long)st.st_size;
    out5[1] = mtime_ns;
    out5[2] = (long long)st.st_ino;
    out5[3] = (long long)st.st_dev;
    out5[4] = now_ns - mtime_ns;
    return 0;
}

// Set both the access and modification time of `path` to `mtime_ns`.
int komira_set_mtime_ns(const char *path, long long mtime_ns) {
    struct timespec times[2];
    times[0].tv_sec = (time_t)(mtime_ns / 1000000000LL);
    times[0].tv_nsec = (long)(mtime_ns % 1000000000LL);
    times[1] = times[0];
    return utimensat(AT_FDCWD, path, times, 0);
}

// Read up to `max_bytes` of `path` (the whole file when max_bytes <= 0) and
// discard it, so a later read of the same range is served from the page
// cache. Returns -1 if the file cannot be opened; a short read is not an
// error, because the caller's own read is what guarantees correctness.
int komira_prefetch_file(const char *path, long long max_bytes) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        return -1;
    }
#if defined(__linux__) && defined(POSIX_FADV_WILLNEED)
    (void)posix_fadvise(fd, (off_t)0,
                        (max_bytes > 0 ? (off_t)max_bytes : (off_t)0),
                        POSIX_FADV_WILLNEED);
#endif
    char buf[65536];
    long long remaining = max_bytes;
    int bounded = (max_bytes > 0);
    while (1) {
        size_t want = sizeof(buf);
        if (bounded) {
            if (remaining <= 0) break;
            if ((long long)want > remaining) want = (size_t)remaining;
        }
        ssize_t n = read(fd, buf, want);
        if (n <= 0) break;
        if (bounded) remaining -= (long long)n;
    }
    close(fd);
    return 0;
}

// ---------------------------------------------------------------------------
// Calls that answer with errno.
//
// Each function below returns 0 on success or the POSITIVE errno of the
// failing call, read immediately after that call on the same thread, so no
// errno number is spelled in Mojo. A call interrupted by a signal (EINTR) is
// made again. Pointer arguments are caller-owned buffers, valid for the
// duration of the call only; none is kept.
// ---------------------------------------------------------------------------

// The symbolic name of errno `e` ("ENOENT", "EACCES", ...), written
// NUL-terminated into `buf` (capacity `cap`, truncated to fit). Returns the
// length written. An errno this table does not name is written as "E?".
// An if-chain, not a switch: EAGAIN and EWOULDBLOCK, and ENOTSUP and
// EOPNOTSUPP, are one value on Linux, and the first name listed wins.
long long komira_libc_errno_name(int e, char *buf, long long cap) {
    const char *name = "E?";
#define KOMIRA_LIBC_ERRNO(x) else if (e == (x)) name = #x;
    if (0) {
    }
    KOMIRA_LIBC_ERRNO(EACCES)
    KOMIRA_LIBC_ERRNO(EAGAIN)
    KOMIRA_LIBC_ERRNO(EBADF)
    KOMIRA_LIBC_ERRNO(EBUSY)
    KOMIRA_LIBC_ERRNO(EDQUOT)
    KOMIRA_LIBC_ERRNO(EEXIST)
    KOMIRA_LIBC_ERRNO(EFAULT)
    KOMIRA_LIBC_ERRNO(EFBIG)
    KOMIRA_LIBC_ERRNO(EILSEQ)
    KOMIRA_LIBC_ERRNO(EINTR)
    KOMIRA_LIBC_ERRNO(EINVAL)
    KOMIRA_LIBC_ERRNO(EIO)
    KOMIRA_LIBC_ERRNO(EISDIR)
    KOMIRA_LIBC_ERRNO(ELOOP)
    KOMIRA_LIBC_ERRNO(EMFILE)
    KOMIRA_LIBC_ERRNO(EMLINK)
    KOMIRA_LIBC_ERRNO(ENAMETOOLONG)
    KOMIRA_LIBC_ERRNO(ENFILE)
    KOMIRA_LIBC_ERRNO(ENODEV)
    KOMIRA_LIBC_ERRNO(ENOENT)
    KOMIRA_LIBC_ERRNO(ENOLCK)
    KOMIRA_LIBC_ERRNO(ENOMEM)
    KOMIRA_LIBC_ERRNO(ENOSPC)
    KOMIRA_LIBC_ERRNO(ENOSYS)
    KOMIRA_LIBC_ERRNO(ENOTDIR)
    KOMIRA_LIBC_ERRNO(ENOTSUP)
    KOMIRA_LIBC_ERRNO(EOPNOTSUPP)
    KOMIRA_LIBC_ERRNO(EOVERFLOW)
    KOMIRA_LIBC_ERRNO(EPERM)
    KOMIRA_LIBC_ERRNO(ERANGE)
    KOMIRA_LIBC_ERRNO(EROFS)
    KOMIRA_LIBC_ERRNO(ESPIPE)
    KOMIRA_LIBC_ERRNO(ETXTBSY)
    KOMIRA_LIBC_ERRNO(EWOULDBLOCK)
    KOMIRA_LIBC_ERRNO(EXDEV)
#undef KOMIRA_LIBC_ERRNO
    if (buf == NULL || cap <= 0) {
        return 0;
    }
    size_t len = strlen(name);
    if ((long long)len > cap - 1) {
        len = (size_t)(cap - 1);
    }
    memcpy(buf, name, len);
    buf[len] = '\0';
    return (long long)len;
}

// The platform's ENOENT and EEXIST, the two errnos the Mojo side answers
// with a value rather than an error (a missing path, a taken name).
int komira_libc_enoent(void) { return ENOENT; }

int komira_libc_eexist(void) { return EEXIST; }

// fdatasync(2): the file's data, and the metadata needed to read it back,
// reach the device. macOS declares no fdatasync, so it gets fsync(2), which
// does at least as much.
int komira_libc_fdatasync(int fd) {
    int rc;
    do {
#if defined(__APPLE__)
        rc = fsync(fd);
#else
        rc = fdatasync(fd);
#endif
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// Allocate the blocks of [offset, offset + length) without changing the
// file's size (Linux: fallocate with FALLOC_FL_KEEP_SIZE). macOS: F_PREALLOCATE
// counts from the physical end of the file (the allocated blocks), so the
// request is the part of offset + length past it; space already allocated
// is enough. ENOTSUP where neither call exists.
int komira_libc_fallocate_keep_size(int fd, long long offset,
                                    long long length) {
#if defined(__linux__)
    int rc;
    do {
        rc = fallocate(fd, FALLOC_FL_KEEP_SIZE, (off_t)offset, (off_t)length);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
#elif defined(__APPLE__) && defined(F_PREALLOCATE)
    struct stat st;
    if (fstat(fd, &st) != 0) {
        return errno;
    }
    if (length > LLONG_MAX - offset) {
        return EFBIG;  // offset + length does not fit an off_t
    }
    long long physical_end = (long long)st.st_blocks * 512LL;
    long long want_end = offset + length;
    if (want_end <= physical_end) {
        return 0;
    }
    fstore_t store;
    memset(&store, 0, sizeof(store));
    store.fst_flags = F_ALLOCATEALL;
    store.fst_posmode = F_PEOFPOSMODE;
    store.fst_offset = 0;
    store.fst_length = (off_t)(want_end - physical_end);
    int rc;
    do {
        rc = fcntl(fd, F_PREALLOCATE, &store);
    } while (rc == -1 && errno == EINTR);
    return rc == -1 ? errno : 0;
#else
    (void)fd;
    (void)offset;
    (void)length;
    return ENOTSUP;
#endif
}

// Free the blocks of [offset, offset + length): the range reads as zeros
// and the file keeps its size (Linux: fallocate with FALLOC_FL_PUNCH_HOLE |
// FALLOC_FL_KEEP_SIZE; macOS: F_PUNCHHOLE). ENOTSUP where neither exists, or
// where the file system cannot punch holes.
int komira_libc_punch_hole(int fd, long long offset, long long length) {
#if defined(__linux__)
    int rc;
    do {
        rc = fallocate(fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE,
                       (off_t)offset, (off_t)length);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
#elif defined(__APPLE__) && defined(F_PUNCHHOLE)
    fpunchhole_t hole;
    memset(&hole, 0, sizeof(hole));
    hole.fp_offset = (off_t)offset;
    hole.fp_length = (off_t)length;
    int rc;
    do {
        rc = fcntl(fd, F_PUNCHHOLE, &hole);
    } while (rc == -1 && errno == EINTR);
    return rc == -1 ? errno : 0;
#else
    (void)fd;
    (void)offset;
    (void)length;
    return ENOTSUP;
#endif
}

// flock(2) without waiting: 0 when the lock is taken, -1 when another open
// file description holds a lock that conflicts (EWOULDBLOCK), else the errno.
int komira_libc_flock_try(int fd, int exclusive) {
    int op = (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB;
    int rc;
    do {
        rc = flock(fd, op);
    } while (rc != 0 && errno == EINTR);
    if (rc == 0) {
        return 0;
    }
    int e = errno;
    if (e == EWOULDBLOCK || e == EAGAIN) {
        return -1;
    }
    return e;
}

// flock(fd, LOCK_UN).
int komira_libc_flock_unlock(int fd) {
    int rc;
    do {
        rc = flock(fd, LOCK_UN);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// statvfs(3) of the file system holding `path`. out6: {fragment size, total
// bytes, free bytes, bytes available to an unprivileged user, total inodes,
// free inodes}. Byte counts are block counts times the fragment size.
int komira_libc_statvfs(const char *path, long long *out6) {
    struct statvfs s;
    int rc;
    do {
        rc = statvfs(path, &s);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    unsigned long long unit =
        (s.f_frsize != 0) ? (unsigned long long)s.f_frsize
                          : (unsigned long long)s.f_bsize;
    out6[0] = (long long)unit;
    out6[1] = (long long)((unsigned long long)s.f_blocks * unit);
    out6[2] = (long long)((unsigned long long)s.f_bfree * unit);
    out6[3] = (long long)((unsigned long long)s.f_bavail * unit);
    out6[4] = (long long)s.f_files;
    out6[5] = (long long)s.f_ffree;
    return 0;
}

// A second name `new_path` for the file `existing` (linkat with no flags,
// so a symbolic link `existing` is not followed). link never replaces a
// name: an existing `new_path` answers EEXIST.
int komira_libc_link(const char *existing, const char *new_path) {
    int rc;
    do {
        rc = linkat(AT_FDCWD, existing, AT_FDCWD, new_path, 0);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// The kinds the stat facts report (`FileKind` in path_calls.mojo).
#define KOMIRA_LIBC_KIND_REGULAR 1
#define KOMIRA_LIBC_KIND_DIRECTORY 2
#define KOMIRA_LIBC_KIND_SYMLINK 3
#define KOMIRA_LIBC_KIND_OTHER 4

// The stat facts, in the order the Mojo side reads them: {kind, permission
// bits (st_mode & 07777), size, mtime in ns, inode, device, link count}.
#define KOMIRA_LIBC_STAT_FACTS 7

static void _fill_stat_facts(const struct stat *st, long long *out) {
    long long kind = KOMIRA_LIBC_KIND_OTHER;
    if (S_ISREG(st->st_mode)) {
        kind = KOMIRA_LIBC_KIND_REGULAR;
    } else if (S_ISDIR(st->st_mode)) {
        kind = KOMIRA_LIBC_KIND_DIRECTORY;
    } else if (S_ISLNK(st->st_mode)) {
        kind = KOMIRA_LIBC_KIND_SYMLINK;
    }
    long long mtime_ns;
#if defined(__APPLE__)
    mtime_ns = (long long)st->st_mtimespec.tv_sec * 1000000000LL +
               (long long)st->st_mtimespec.tv_nsec;
#else
    mtime_ns = (long long)st->st_mtim.tv_sec * 1000000000LL +
               (long long)st->st_mtim.tv_nsec;
#endif
    out[0] = kind;
    out[1] = (long long)(st->st_mode & 07777);
    out[2] = (long long)st->st_size;
    out[3] = mtime_ns;
    out[4] = (long long)st->st_ino;
    out[5] = (long long)st->st_dev;
    out[6] = (long long)st->st_nlink;
}

// lstat(2) of `path` (a symbolic link is described, not followed), as the
// seven stat facts in `out7`.
int komira_libc_lstat(const char *path, long long *out7) {
    struct stat st;
    int rc;
    do {
        rc = fstatat(AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    _fill_stat_facts(&st, out7);
    return 0;
}

// readlink(2) of `path` into `buf` (capacity `cap`, no NUL added). A target
// that fills the whole buffer may have been cut, so it answers ENAMETOOLONG.
int komira_libc_readlink(const char *path, char *buf, long long cap,
                         long long *out_len) {
    *out_len = 0;
    ssize_t n;
    do {
        n = readlink(path, buf, (size_t)cap);
    } while (n < 0 && errno == EINTR);
    if (n < 0) {
        return errno;
    }
    if ((long long)n >= cap) {
        return ENAMETOOLONG;
    }
    *out_len = (long long)n;
    return 0;
}

// One level of the directory `path`: every entry but "." and "..", each
// described with fstatat(AT_SYMLINK_NOFOLLOW) relative to the directory, so
// no symbolic link is followed. Each entry is one record in `buf`:
//   4 bytes   the name's length in bytes (host order)
//   n bytes   the name
//   56 bytes  the seven stat facts, 8 bytes each (host order)
// Records are written while they fit in `cap`; `*out_needed` is the size all
// of them take and `*out_count` their number. Answers ERANGE when they did
// not all fit (the caller grows its buffer and asks again). An entry removed
// between readdir and fstatat (ENOENT) is skipped: it is gone. Any other
// failure fails the listing.
int komira_libc_list_dir(const char *path, unsigned char *buf, long long cap,
                         long long *out_needed, long long *out_count) {
    *out_needed = 0;
    *out_count = 0;
    int dfd;
    do {
        dfd = openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    } while (dfd < 0 && errno == EINTR);
    if (dfd < 0) {
        return errno;
    }
    DIR *dp = fdopendir(dfd);
    if (dp == NULL) {
        int e = errno;
        close(dfd);
        return e;
    }
    long long used = 0;
    long long count = 0;
    int rc = 0;
    for (;;) {
        errno = 0;
        struct dirent *ent = readdir(dp);
        if (ent == NULL) {
            if (errno != 0) {
                rc = errno;
            }
            break;
        }
        const char *name = ent->d_name;
        if (name[0] == '.' &&
            (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) {
            continue;
        }
        struct stat st;
        int src;
        do {
            src = fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW);
        } while (src != 0 && errno == EINTR);
        if (src != 0) {
            int e = errno;
            if (e == ENOENT) {
                continue;
            }
            rc = e;
            break;
        }
        uint32_t name_len = (uint32_t)strlen(name);
        long long record = 4LL + (long long)name_len +
                           8LL * KOMIRA_LIBC_STAT_FACTS;
        if (used + record <= cap) {
            long long facts[KOMIRA_LIBC_STAT_FACTS];
            _fill_stat_facts(&st, facts);
            memcpy(buf + used, &name_len, 4);
            memcpy(buf + used + 4, name, name_len);
            memcpy(buf + used + 4 + name_len, facts, sizeof(facts));
        }
        used += record;
        count += 1;
    }
    closedir(dp);  // closes dfd too
    if (rc != 0) {
        return rc;
    }
    *out_needed = used;
    *out_count = count;
    return used > cap ? ERANGE : 0;
}

// The bytes of the anonymous mappings komira_libc_mmap_anon made and
// komira_libc_munmap_anon has not yet removed, in this process (relaxed
// atomics, read only as a total).
static _Atomic long long _anon_mapped_bytes = 0;

// An anonymous, private, read-write mapping of `length` bytes, zero-filled.
// Returns NULL on failure and writes the errno to `*out_errno` (0 on
// success). The caller removes it with komira_libc_munmap_anon.
void *komira_libc_mmap_anon(long long length, int *out_errno) {
    *out_errno = 0;
    void *p = mmap(NULL, (size_t)length, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANON, -1, (off_t)0);
    if (p == MAP_FAILED) {
        *out_errno = errno;
        return NULL;
    }
    atomic_fetch_add_explicit(&_anon_mapped_bytes, length,
                              memory_order_relaxed);
    return p;
}

// munmap of a mapping komira_libc_mmap_anon made, with the length it was
// made with. Returns 0 or the errno; the mapped-bytes total drops by
// `length` only when munmap succeeds.
int komira_libc_munmap_anon(void *addr, long long length) {
    if (munmap(addr, (size_t)length) != 0) {
        return errno;
    }
    atomic_fetch_sub_explicit(&_anon_mapped_bytes, length,
                              memory_order_relaxed);
    return 0;
}

// The bytes of anonymous mappings alive now (see _anon_mapped_bytes).
long long komira_libc_anon_mapped_bytes(void) {
    return atomic_load_explicit(&_anon_mapped_bytes, memory_order_relaxed);
}
