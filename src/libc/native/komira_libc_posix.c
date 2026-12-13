// Non-variadic C wrappers over the POSIX file and memory-map calls the
// libc package makes.
//
// Why wrappers: `open`, `openat` and `fcntl` are variadic in C, and a Mojo
// `external_call` cannot pass arguments through a C variadic ABI safely; each
// wrapper here has a fixed arity. The remaining wrappers fix the integer
// widths at the boundary (`off_t`, `size_t`, `mode_t` differ by platform) so
// the Mojo side always passes `Int64`/`UInt64`/`Int32`.
//
// Every function takes and returns plain integers or a caller-owned buffer;
// no pointer is retained past the call. The two memory-map counters are
// process-resident statics updated with relaxed atomics: they carry no
// happens-before guarantee and are only read as totals.
//
// The socket, pipe and splice wrappers return the result, or -errno on
// failure, so the Mojo side names the error without reading errno itself. Two
// of them pack a pair of descriptors into one 64-bit result (the first in the
// high 32 bits), so no pointer crosses the boundary for them.
//
// This file is the only definition of these symbols. A package that needs one
// of them depends on libc rather than defining its own copy.

#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1  // splice, pipe2, accept4, F_SETPIPE_SZ, MSG_CMSG_CLOEXEC
#endif
#endif
#if defined(__APPLE__)
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/un.h>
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
// Unix sockets and descriptor passing.
//
// Every socket made here is close-on-exec. A send never raises SIGPIPE: Linux
// passes MSG_NOSIGNAL on each send; macOS has no such flag, so SO_NOSIGPIPE is
// set on every socket this file makes, and FD_CLOEXEC is set at once.
// ---------------------------------------------------------------------------

#if defined(__APPLE__)
#define KOMIRA_SEND_FLAGS 0
#define KOMIRA_RECV_FLAGS 0
#else
#define KOMIRA_SEND_FLAGS MSG_NOSIGNAL
#define KOMIRA_RECV_FLAGS MSG_CMSG_CLOEXEC
#endif

// Close `fd`, keeping the errno of the failure that made the caller give up.
static void close_keep_errno(int fd) {
    int e = errno;
    close(fd);
    errno = e;
}

#if defined(__APPLE__)
// FD_CLOEXEC, and SO_NOSIGPIPE when `is_socket`; 0, or -1 with errno.
static int apple_fd_flags(int fd, int is_socket) {
    int one = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) return -1;
    if (is_socket &&
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) != 0)
        return -1;
    return 0;
}
#endif

// Both descriptors of a pair in one result: the first in the high 32 bits.
static long long pack_pair(int first, int second) {
    return ((long long)first << 32) | (long long)(unsigned int)second;
}

// A connected AF_UNIX pair: SOCK_STREAM, or SOCK_DGRAM when `datagram` is
// non-zero. The two descriptors packed, or -errno.
long long komira_unix_socketpair(int datagram) {
    int sv[2];
    int type = datagram ? SOCK_DGRAM : SOCK_STREAM;
#if defined(__APPLE__)
    if (socketpair(AF_UNIX, type, 0, sv) != 0) return -(long long)errno;
    if (apple_fd_flags(sv[0], 1) != 0 || apple_fd_flags(sv[1], 1) != 0) {
        int e = errno;
        close(sv[0]);
        close(sv[1]);
        return -(long long)e;
    }
#else
    if (socketpair(AF_UNIX, type | SOCK_CLOEXEC, 0, sv) != 0)
        return -(long long)errno;
#endif
    return pack_pair(sv[0], sv[1]);
}

// Fill `addr` for `path`; 0, or -ENAMETOOLONG when the path and its NUL do
// not fit `sun_path`, or -EINVAL for an empty path (Linux would bind an
// automatic abstract name for it; macOS refuses it).
static int unix_address(const char *path, struct sockaddr_un *addr,
                        socklen_t *len) {
    size_t n = strlen(path);
    if (n == 0) return -EINVAL;
    if (n >= sizeof(addr->sun_path)) return -ENAMETOOLONG;
    memset(addr, 0, sizeof(*addr));
    addr->sun_family = AF_UNIX;
    memcpy(addr->sun_path, path, n);
    *len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + n + 1);
#if defined(__APPLE__)
    addr->sun_len = (unsigned char)*len;
#endif
    return 0;
}

// A new AF_UNIX stream socket; the descriptor, or -1 with errno.
static int unix_stream_socket(void) {
#if defined(__APPLE__)
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (apple_fd_flags(fd, 1) != 0) {
        close_keep_errno(fd);
        return -1;
    }
    return fd;
#else
    return socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
#endif
}

// A stream socket bound to `path` and listening; the descriptor, or -errno.
// An existing file at `path` is refused (-EADDRINUSE), never removed.
int komira_unix_listen(const char *path, int backlog) {
    struct sockaddr_un addr;
    socklen_t len;
    int rc = unix_address(path, &addr, &len);
    if (rc != 0) return rc;
    int fd = unix_stream_socket();
    if (fd < 0) return -errno;
    if (bind(fd, (struct sockaddr *)&addr, len) != 0 || listen(fd, backlog) != 0) {
        int e = errno;
        close(fd);
        return -e;
    }
    return fd;
}

// A stream socket connected to the listener at `path`; the descriptor, or
// -errno.
int komira_unix_connect(const char *path) {
    struct sockaddr_un addr;
    socklen_t len;
    int rc = unix_address(path, &addr, &len);
    if (rc != 0) return rc;
    int fd = unix_stream_socket();
    if (fd < 0) return -errno;
    while (connect(fd, (struct sockaddr *)&addr, len) != 0) {
        if (errno == EINTR) continue;
        int e = errno;
        close(fd);
        return -e;
    }
    return fd;
}

// The next connection of a listening socket; the descriptor, or -errno.
int komira_unix_accept(int listener) {
    for (;;) {
#if defined(__APPLE__)
        int fd = accept(listener, NULL, NULL);
        if (fd >= 0 && apple_fd_flags(fd, 1) != 0) {
            int e = errno;
            close(fd);
            return -e;
        }
#else
        int fd = accept4(listener, NULL, NULL, SOCK_CLOEXEC);
#endif
        if (fd >= 0) return fd;
        if (errno != EINTR) return -errno;
    }
}

// One sendmsg of `len` bytes, with `fd` as an SCM_RIGHTS descriptor when
// `fd >= 0`. The bytes sent (on a stream socket possibly fewer than `len`;
// the descriptor travels with the first of them), or -errno.
long long komira_send_with_fd(int sock, const void *buf, unsigned long len,
                              int fd) {
    union {
        char buf[CMSG_SPACE(sizeof(int))];
        struct cmsghdr align;
    } ctl;
    struct iovec v;
    struct msghdr h;
    memset(&h, 0, sizeof(h));
    v.iov_base = (void *)buf;
    v.iov_len = (size_t)len;
    h.msg_iov = &v;
    h.msg_iovlen = 1;
    if (fd >= 0) {
        memset(&ctl, 0, sizeof(ctl));
        h.msg_control = ctl.buf;
        h.msg_controllen = sizeof(ctl.buf);
        struct cmsghdr *c = CMSG_FIRSTHDR(&h);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(c), &fd, sizeof(int));
    }
    for (;;) {
        ssize_t k = sendmsg(sock, &h, KOMIRA_SEND_FLAGS);
        if (k >= 0) return (long long)k;
        if (errno != EINTR) return -(long long)errno;
    }
}

// The most descriptors one receive takes in: more than one is refused, and
// room for a few more lets the receive see (and close) every descriptor of a
// frame that carried too many, instead of the kernel dropping them unseen.
#define KOMIRA_RECV_FD_ROOM 8

// One recvmsg into `buf` (at most `len` bytes, and at most INT_MAX). The
// result packs the descriptor that came with the bytes, plus one, in the high
// 32 bits (0: none) and the byte count in the low 32 bits; 0 is end of
// stream. -errno on failure; -ETOOMANYREFS when the frame carried more than
// one descriptor or more than the room for them, after closing every one
// that arrived. A received descriptor is close-on-exec.
long long komira_recv_with_fd(int sock, void *buf, unsigned long len) {
    union {
        char buf[CMSG_SPACE(sizeof(int) * KOMIRA_RECV_FD_ROOM)];
        struct cmsghdr align;
    } ctl;
    struct iovec v;
    struct msghdr h;
    if (len > 0x7fffffffUL) len = 0x7fffffffUL;
    v.iov_base = buf;
    v.iov_len = (size_t)len;
    ssize_t k;
    for (;;) {
        memset(&h, 0, sizeof(h));
        h.msg_iov = &v;
        h.msg_iovlen = 1;
        h.msg_control = ctl.buf;
        h.msg_controllen = sizeof(ctl.buf);
        k = recvmsg(sock, &h, KOMIRA_RECV_FLAGS);
        if (k >= 0) break;
        if (errno != EINTR) return -(long long)errno;
    }
    int got = -1;
    int count = 0;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&h); c != NULL;
         c = CMSG_NXTHDR(&h, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        size_t n = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
        for (size_t i = 0; i < n; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(int));
            if (count == 0) {
                got = fd;
            } else {
                close(fd);
            }
            count++;
        }
    }
    if (count > 1 || (h.msg_flags & MSG_CTRUNC) != 0) {
        if (got >= 0) close(got);
        return -(long long)ETOOMANYREFS;
    }
#if defined(__APPLE__)
    if (got >= 0) (void)fcntl(got, F_SETFD, FD_CLOEXEC);
#endif
    return ((long long)(got + 1) << 32) | (long long)k;
}

// ---------------------------------------------------------------------------
// Pipes and splice.
// ---------------------------------------------------------------------------

// A close-on-exec pipe: the read end packed first, then the write end; or
// -errno.
long long komira_pipe_cloexec(void) {
    int p[2];
#if defined(__APPLE__)
    if (pipe(p) != 0) return -(long long)errno;
    if (apple_fd_flags(p[0], 0) != 0 || apple_fd_flags(p[1], 0) != 0) {
        int e = errno;
        close(p[0]);
        close(p[1]);
        return -(long long)e;
    }
#else
    if (pipe2(p, O_CLOEXEC) != 0) return -(long long)errno;
#endif
    return pack_pair(p[0], p[1]);
}

// The capacity of the pipe `fd` in bytes (F_GETPIPE_SZ), or -errno; -ENOSYS
// where the platform has no such call (macOS).
int komira_pipe_capacity(int fd) {
#if defined(__linux__)
    int n = fcntl(fd, F_GETPIPE_SZ);
    return n < 0 ? -errno : n;
#else
    (void)fd;
    return -ENOSYS;
#endif
}

// Set the capacity of the pipe `fd` to at least `bytes` (F_SETPIPE_SZ; the
// kernel rounds up to a power-of-two number of pages). The capacity it set,
// or -errno; -ENOSYS where the platform has no such call (macOS).
int komira_set_pipe_capacity(int fd, int bytes) {
#if defined(__linux__)
    int n = fcntl(fd, F_SETPIPE_SZ, bytes);
    return n < 0 ? -errno : n;
#else
    (void)fd;
    (void)bytes;
    return -ENOSYS;
#endif
}

// splice(2) of at most `len` bytes from `fd_in` to `fd_out` (one of them a
// pipe) with SPLICE_F_MOVE. An offset below zero means "the descriptor's own
// offset"; an offset at or above zero is read from or written at and leaves
// the descriptor's offset alone. The bytes moved (0: end of input), or
// -errno; -ENOSYS where the platform has no splice (macOS).
long long komira_splice(int fd_in, long long off_in, int fd_out,
                        long long off_out, unsigned long len) {
#if defined(__linux__)
    loff_t in_at = (loff_t)off_in;
    loff_t out_at = (loff_t)off_out;
    for (;;) {
        ssize_t k = splice(fd_in, off_in >= 0 ? &in_at : NULL, fd_out,
                           off_out >= 0 ? &out_at : NULL, (size_t)len,
                           SPLICE_F_MOVE);
        if (k >= 0) return (long long)k;
        if (errno != EINTR) return -(long long)errno;
    }
#else
    (void)fd_in;
    (void)off_in;
    (void)fd_out;
    (void)off_out;
    (void)len;
    return -ENOSYS;
#endif
}
