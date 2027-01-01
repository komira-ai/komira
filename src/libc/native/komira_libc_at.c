// Fixed-arity C wrappers over the calls relative to a directory descriptor
// (the *at family and openat2) and over the calls on an open file and its
// file system (fstat, fchown, fchmod, statfs, fstatfs), which the libc
// package's at_calls.mojo and file_calls.mojo make; over getxattr
// (xattr_calls.mojo) and ioctl (ioctl_calls.mojo); and the map from a
// platform's errno to the kind every platform shares (sys_error.mojo).
//
// Why wrappers: openat and ioctl are variadic in C, and a Mojo
// `external_call` cannot pass arguments through a C variadic ABI safely.
// The open flags, the resolve scopes and the errno kinds are this package's
// own numbers, mapped here to the platform's, so no platform constant is
// spelled in Mojo.
//
// Each call returns 0 or the positive errno, read right after the call; a
// call that opens returns the descriptor or -errno. A call interrupted by a
// signal is made again. No pointer argument is kept past the call. A path or
// a name is a NUL-terminated string the caller owns; the Mojo side refuses
// one that holds a NUL before it gets here.
//
// This file is the only definition of these symbols. It belongs to the same
// native library as komira_libc_posix.c (`[native.komira_libc_posix]` of
// mopm.toml), whose komira_libc_stat_facts it calls.

#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1  // O_PATH, syscall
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

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__linux__)
#include <linux/ethtool.h>
#include <linux/ioctl.h>
#include <linux/magic.h>
#include <linux/openat2.h>
#include <linux/sockios.h>
#include <net/if.h>
#include <sys/statfs.h>
#include <sys/syscall.h>
#else
#include <sys/mount.h>
#include <sys/param.h>
// getxattr(2) and the one option this file passes, as macOS's sys/xattr.h
// declares them. Declared here because zig's macOS headers, which every
// darwin-arm64 C compile uses, carry no sys/xattr.h; the symbol is
// libSystem's.
#ifndef XATTR_NOFOLLOW
#define XATTR_NOFOLLOW 0x0001
#endif
ssize_t getxattr(const char *path, const char *name, void *value, size_t size,
                 uint32_t position, int options);
#endif

// komira_libc_posix.c: the stat facts of `st` into `out`, in the order the
// Mojo side reads them (path_calls.mojo, `_stat_from_facts`).
void komira_libc_stat_facts(const struct stat *st, long long *out);

// ---------------------------------------------------------------------------
// Errno kinds.
// ---------------------------------------------------------------------------

// The kinds of `Errno` in sys_error.mojo: one number per errno a caller
// tells apart, the same on every platform; 0 is any other errno.
int komira_libc_errno_kind(int e) {
    switch (e) {
        case EACCES: return 1;
        case EAGAIN: return 2;
        case EBADF: return 3;
        case EEXIST: return 4;
        case EINVAL: return 5;
        case EIO: return 6;
        case ELOOP: return 7;
        case ENOENT: return 8;
        case ENOSYS: return 9;
        case ENOTBLK: return 10;
        case ENOTCONN: return 11;
        case ENOTDIR: return 12;
        case ENOTTY: return 13;
        case EPERM: return 14;
        case ESRCH: return 15;
        case ESTALE: return 16;
        case EXDEV: return 17;
        case ENOSPC: return 18;
        case EDQUOT: return 19;
        default: return 0;
    }
}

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
    KOMIRA_LIBC_ERRNO(EADDRINUSE)
    KOMIRA_LIBC_ERRNO(EAGAIN)
    KOMIRA_LIBC_ERRNO(EBADF)
    KOMIRA_LIBC_ERRNO(EBUSY)
    KOMIRA_LIBC_ERRNO(ECONNREFUSED)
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
    KOMIRA_LIBC_ERRNO(ENOTBLK)
    KOMIRA_LIBC_ERRNO(ENOTCONN)
    KOMIRA_LIBC_ERRNO(ENOTDIR)
    KOMIRA_LIBC_ERRNO(ENOTEMPTY)
    KOMIRA_LIBC_ERRNO(ENOTSOCK)
    KOMIRA_LIBC_ERRNO(ENOTSUP)
    KOMIRA_LIBC_ERRNO(ENOTTY)
    KOMIRA_LIBC_ERRNO(EOPNOTSUPP)
    KOMIRA_LIBC_ERRNO(EOVERFLOW)
    KOMIRA_LIBC_ERRNO(EPERM)
    KOMIRA_LIBC_ERRNO(ERANGE)
    KOMIRA_LIBC_ERRNO(EROFS)
    KOMIRA_LIBC_ERRNO(ESPIPE)
    KOMIRA_LIBC_ERRNO(ESRCH)
    KOMIRA_LIBC_ERRNO(ESTALE)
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

// The errno of an argument the Mojo side refuses before any call.
int komira_libc_einval(void) { return EINVAL; }

// The errno of a descriptor the Mojo side knows is closed, refused before
// any call.
int komira_libc_ebadf(void) { return EBADF; }

// The errno the Mojo side gives a write that made no progress and set no
// errno (a write that returned 0, a writev that wrote part of its bytes).
int komira_libc_eio(void) { return EIO; }

// The directory descriptor that names the current directory.
int komira_libc_at_fdcwd(void) { return AT_FDCWD; }

// ---------------------------------------------------------------------------
// Open flags.
// ---------------------------------------------------------------------------

// The bits of `OpenFlags` in at_calls.mojo. Read-only is none of the first
// two.
#define KOMIRA_OPEN_WRITE_ONLY 0x001
#define KOMIRA_OPEN_READ_WRITE 0x002
#define KOMIRA_OPEN_CREATE 0x004
#define KOMIRA_OPEN_EXCLUSIVE 0x008
#define KOMIRA_OPEN_TRUNCATE 0x010
#define KOMIRA_OPEN_APPEND 0x020
#define KOMIRA_OPEN_NO_FOLLOW 0x040
#define KOMIRA_OPEN_DIRECTORY 0x080
#define KOMIRA_OPEN_PATH 0x100
#define KOMIRA_OPEN_NONBLOCK 0x200
#define KOMIRA_OPEN_KNOWN 0x3FF

// The platform's open flags for `ours` into `*out`, always with O_CLOEXEC.
// EINVAL for a bit this file does not know, or for write-only and
// read-write together; ENOSYS for PATH where the platform has no O_PATH.
static int open_flags(int ours, int *out) {
    if ((ours & ~KOMIRA_OPEN_KNOWN) != 0) {
        return EINVAL;
    }
    if ((ours & KOMIRA_OPEN_WRITE_ONLY) && (ours & KOMIRA_OPEN_READ_WRITE)) {
        return EINVAL;
    }
    int f = O_CLOEXEC;
    if (ours & KOMIRA_OPEN_WRITE_ONLY) {
        f |= O_WRONLY;
    } else if (ours & KOMIRA_OPEN_READ_WRITE) {
        f |= O_RDWR;
    } else {
        f |= O_RDONLY;
    }
    if (ours & KOMIRA_OPEN_CREATE) f |= O_CREAT;
    if (ours & KOMIRA_OPEN_EXCLUSIVE) f |= O_EXCL;
    if (ours & KOMIRA_OPEN_TRUNCATE) f |= O_TRUNC;
    if (ours & KOMIRA_OPEN_APPEND) f |= O_APPEND;
    if (ours & KOMIRA_OPEN_NO_FOLLOW) f |= O_NOFOLLOW;
    if (ours & KOMIRA_OPEN_DIRECTORY) f |= O_DIRECTORY;
    if (ours & KOMIRA_OPEN_NONBLOCK) f |= O_NONBLOCK;
    if (ours & KOMIRA_OPEN_PATH) {
#if defined(O_PATH)
        f |= O_PATH;
#else
        return ENOSYS;
#endif
    }
    *out = f;
    return 0;
}

// ---------------------------------------------------------------------------
// The *at family.
// ---------------------------------------------------------------------------

// openat(2) of `path` relative to `dir` with the flags `ours` and, when they
// create, the permission bits `mode`: the descriptor, or -errno.
int komira_libc_openat(int dir, const char *path, int ours, int mode) {
    int flags;
    int e = open_flags(ours, &flags);
    if (e != 0) {
        return -e;
    }
    int fd;
    do {
        fd = openat(dir, path, flags, (mode_t)mode);
    } while (fd < 0 && errno == EINTR);
    return fd < 0 ? -errno : fd;
}

// The scopes of `Resolve` in at_calls.mojo.
#define KOMIRA_RESOLVE_BENEATH 1
#define KOMIRA_RESOLVE_IN_ROOT 2

// How many times komira_libc_openat2 asks while the kernel answers EAGAIN (a
// rename or a mount elsewhere on the host raced the resolution of a `..`),
// with no wait between: each is a fresh resolution.
#define KOMIRA_OPENAT2_ATTEMPTS 16

// openat2(2) of `path` relative to `dir`, with the flags `ours` and the
// scope `scope`, links read with RESOLVE_NO_MAGICLINKS: the descriptor, or
// -errno. BENEATH refuses any path that leads out of `dir` (an absolute
// path, a `..` above it, a link that does) with EXDEV; IN_ROOT reads the path
// as if `dir` were `/`. An empty path opens `dir` itself. Opening with
// CREATE is refused (EINVAL): openat2 opens what exists. ENOSYS on a
// platform without openat2.
int komira_libc_openat2(int dir, const char *path, int ours, int scope) {
    if (ours & KOMIRA_OPEN_CREATE) {
        return -EINVAL;
    }
    int flags;
    int e = open_flags(ours, &flags);
    if (e != 0) {
        return -e;
    }
#if defined(__linux__)
    struct open_how how;
    memset(&how, 0, sizeof how);
    how.flags = (uint64_t)flags;
    how.resolve = RESOLVE_NO_MAGICLINKS;
    if (scope == KOMIRA_RESOLVE_BENEATH) {
        how.resolve |= RESOLVE_BENEATH;
    } else if (scope == KOMIRA_RESOLVE_IN_ROOT) {
        how.resolve |= RESOLVE_IN_ROOT;
    } else {
        return -EINVAL;
    }
    const char *p = path[0] == '\0' ? "." : path;
    int left = KOMIRA_OPENAT2_ATTEMPTS;
    for (;;) {
        long fd = syscall(SYS_openat2, dir, p, &how, sizeof how);
        if (fd >= 0) {
            return (int)fd;
        }
        int err = errno;
        if (err == EINTR) {
            continue;
        }
        left -= 1;
        if (err == EAGAIN && left > 0) {
            continue;
        }
        return -err;
    }
#else
    (void)dir;
    (void)path;
    (void)scope;
    return -ENOSYS;
#endif
}

// mkdirat(2) of `name` in `dir` with the permission bits `mode` (the umask
// applies, as for mkdir(2)). An existing name answers EEXIST.
int komira_libc_mkdirat(int dir, const char *name, int mode) {
    int rc;
    do {
        rc = mkdirat(dir, name, (mode_t)mode);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// unlinkat(2) of `name` in `dir`: a directory (AT_REMOVEDIR) when
// `directory`, any other file otherwise.
int komira_libc_unlinkat(int dir, const char *name, int directory) {
    int flags = directory ? AT_REMOVEDIR : 0;
    int rc;
    do {
        rc = unlinkat(dir, name, flags);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// renameat(2): `old_name` in `old_dir` becomes `new_name` in `new_dir`,
// replacing what that name held, as rename(2) does.
int komira_libc_renameat(int old_dir, const char *old_name, int new_dir,
                         const char *new_name) {
    int rc;
    do {
        rc = renameat(old_dir, old_name, new_dir, new_name);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// symlinkat(2): a symbolic link `name` in `dir` that holds `target`.
int komira_libc_symlinkat(const char *target, int dir, const char *name) {
    int rc;
    do {
        rc = symlinkat(target, dir, name);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// fstatat(2) of `name` in `dir`, a symbolic link described and not followed
// (AT_SYMLINK_NOFOLLOW), as the stat facts in `out9`.
int komira_libc_fstatat(int dir, const char *name, long long *out9) {
    struct stat st;
    int rc;
    do {
        rc = fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    komira_libc_stat_facts(&st, out9);
    return 0;
}

// fchownat(2) of `name` in `dir` to `uid` and `gid`, a symbolic link changed
// itself and not followed (AT_SYMLINK_NOFOLLOW).
int komira_libc_fchownat(int dir, const char *name, unsigned int uid,
                         unsigned int gid) {
    int rc;
    do {
        rc = fchownat(dir, name, (uid_t)uid, (gid_t)gid, AT_SYMLINK_NOFOLLOW);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// fchmodat(2) of `name` in `dir` to the permission bits `mode`. A symbolic
// link is followed (Linux cannot change a link's own mode).
int komira_libc_fchmodat(int dir, const char *name, int mode) {
    int rc;
    do {
        rc = fchmodat(dir, name, (mode_t)mode, 0);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// ---------------------------------------------------------------------------
// An open file and its file system.
// ---------------------------------------------------------------------------

// fstat(2) of `fd`, as the stat facts in `out9`.
int komira_libc_fstat(int fd, long long *out9) {
    struct stat st;
    int rc;
    do {
        rc = fstat(fd, &st);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    komira_libc_stat_facts(&st, out9);
    return 0;
}

// fchown(2) of `fd` to `uid` and `gid`.
int komira_libc_fchown(int fd, unsigned int uid, unsigned int gid) {
    int rc;
    do {
        rc = fchown(fd, (uid_t)uid, (gid_t)gid);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// fchmod(2) of `fd` to the permission bits `mode`.
int komira_libc_fchmod(int fd, int mode) {
    int rc;
    do {
        rc = fchmod(fd, (mode_t)mode);
    } while (rc != 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

// The type of the file system that `st` describes, into `out2`: {the type
// number (Linux: the magic of statfs(2), such as TMPFS_MAGIC), 1 when it is
// a tmpfs and 0 otherwise}. macOS has no tmpfs.
static void fs_type_facts(const struct statfs *st, long long *out2) {
    out2[0] = (long long)st->f_type;
#if defined(__linux__)
    out2[1] = (unsigned long long)st->f_type == (unsigned long long)TMPFS_MAGIC;
#else
    out2[1] = 0;
#endif
}

// statfs(2) of the file system that holds `path`, as the facts of
// fs_type_facts.
int komira_libc_statfs(const char *path, long long *out2) {
    struct statfs st;
    int rc;
    do {
        rc = statfs(path, &st);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    fs_type_facts(&st, out2);
    return 0;
}

// fstatfs(2) of the file system of `fd`, as the facts of fs_type_facts.
int komira_libc_fstatfs(int fd, long long *out2) {
    struct statfs st;
    int rc;
    do {
        rc = fstatfs(fd, &st);
    } while (rc != 0 && errno == EINTR);
    if (rc != 0) {
        return errno;
    }
    fs_type_facts(&st, out2);
    return 0;
}

// ---------------------------------------------------------------------------
// Extended attributes and ioctl.
// ---------------------------------------------------------------------------

// The size of the value of the extended attribute `name` of `path` itself (a
// symbolic link is not followed), into `*size`, or -1 there when the file
// does not carry it (ENODATA on Linux, ENOATTR on macOS). Returns 0, or the
// errno of any other failure.
int komira_libc_getxattr_size(const char *path, const char *name,
                              long long *size) {
    ssize_t n;
    do {
#if defined(__APPLE__)
        n = getxattr(path, name, NULL, 0, 0, XATTR_NOFOLLOW);
#else
        // The system call, not glibc's lgetxattr, which the archive check's
        // list of the C library at the floor does not name.
        n = (ssize_t)syscall(SYS_lgetxattr, path, name, NULL, (size_t)0);
#endif
    } while (n < 0 && errno == EINTR);
    if (n >= 0) {
        *size = (long long)n;
        return 0;
    }
#if defined(__APPLE__)
    if (errno == ENOATTR) {
#else
    if (errno == ENODATA) {
#endif
        *size = -1;
        return 0;
    }
    return errno;
}

// The size of the argument the ioctl request number `request` encodes:
// Linux's _IOC_SIZE, macOS's IOCPARM_LEN; 0 for a request that encodes none
// (an old Linux request such as FIONREAD, 0x541B).
long long komira_libc_ioctl_size(unsigned long long request) {
#if defined(__APPLE__)
    return (long long)IOCPARM_LEN((unsigned long)request);
#else
    return (long long)_IOC_SIZE((unsigned long)request);
#endif
}

// The requests of `IoctlRequest` in ioctl_calls.mojo, as this platform
// numbers them; 0 for one the platform does not have (SIOCETHTOOL on macOS).
#define KOMIRA_IOCTL_FIONREAD 1
#define KOMIRA_IOCTL_TIOCGWINSZ 2
#define KOMIRA_IOCTL_SIOCETHTOOL 3
unsigned long long komira_libc_ioctl_request(int ours) {
    switch (ours) {
        case KOMIRA_IOCTL_FIONREAD: return (unsigned long long)FIONREAD;
        case KOMIRA_IOCTL_TIOCGWINSZ: return (unsigned long long)TIOCGWINSZ;
#if defined(SIOCETHTOOL)
        case KOMIRA_IOCTL_SIOCETHTOOL: return (unsigned long long)SIOCETHTOOL;
#endif
        default: return 0;
    }
}

// The directions of `IoctlDirection` in ioctl_calls.mojo.
#define KOMIRA_IOCTL_NONE 0
#define KOMIRA_IOCTL_READ 1
#define KOMIRA_IOCTL_WRITE 2
#define KOMIRA_IOCTL_READ_WRITE 3

// The request number the platform's own macros give for the direction
// `ours`, the type `type`, the number `nr` and an argument of `size` bytes
// (Linux _IOC, macOS _IOC with IOC_OUT, IOC_IN and IOC_VOID), into `*out`:
// what _IOR, _IOW, _IOWR and _IO write in C. READ is the kernel writing the
// argument (_IOR), WRITE the kernel reading it (_IOW). Returns 0, or EINVAL
// for a direction this package does not name or a size the encoding cannot
// hold.
int komira_libc_ioctl_encode(int ours, unsigned int type, unsigned int nr,
                             unsigned long long size,
                             unsigned long long *out) {
    unsigned long dir;
#if defined(__APPLE__)
    switch (ours) {
        case KOMIRA_IOCTL_NONE: dir = IOC_VOID; break;
        case KOMIRA_IOCTL_READ: dir = IOC_OUT; break;
        case KOMIRA_IOCTL_WRITE: dir = IOC_IN; break;
        case KOMIRA_IOCTL_READ_WRITE: dir = IOC_INOUT; break;
        default: return EINVAL;
    }
    if (size > IOCPARM_MASK) {
        return EINVAL;
    }
#else
    switch (ours) {
        case KOMIRA_IOCTL_NONE: dir = _IOC_NONE; break;
        case KOMIRA_IOCTL_READ: dir = _IOC_READ; break;
        case KOMIRA_IOCTL_WRITE: dir = _IOC_WRITE; break;
        case KOMIRA_IOCTL_READ_WRITE: dir = _IOC_READ | _IOC_WRITE; break;
        default: return EINVAL;
    }
    if (size >= (1ULL << _IOC_SIZEBITS)) {
        return EINVAL;
    }
#endif
    *out = (unsigned long long)_IOC(dir, type & 0xff, nr & 0xff,
                                    (unsigned long)size);
    return 0;
}

// The `cmd` of ETHTOOL_GLINK (linux/ethtool.h), the link state an
// SIOCETHTOOL request reads; 0 on a platform without ethtool. Only the tests
// of ioctl_calls ask it.
unsigned int komira_libc_ethtool_glink(void) {
#if defined(__linux__)
    return ETHTOOL_GLINK;
#else
    return 0;
#endif
}

// The size of a struct ifreq and the offset of its `ifr_data`, the shape
// of an SIOCETHTOOL argument; 0 for both on a platform without ethtool.
// Only the tests of ioctl_calls ask them.
long long komira_libc_ifreq_bytes(void) {
#if defined(__linux__)
    return (long long)sizeof(struct ifreq);
#else
    return 0;
#endif
}

long long komira_libc_ifreq_data_offset(void) {
#if defined(__linux__)
    return (long long)offsetof(struct ifreq, ifr_data);
#else
    return 0;
#endif
}

// ioctl(2) of `fd` with `request` and the address of `block` (`len` bytes).
// For each of the two attached buffers whose offset is not negative, the
// address of the buffer is written into `block` at that offset before the
// call and zeroed there after it. Writes the call's return into `*result`
// and returns 0, or the errno: EINVAL, before any call, for a block smaller
// than the size the request encodes or an address that does not fit in it.
int komira_libc_ioctl(int fd, unsigned long long request,
                      unsigned char *block, long long len, long long off0,
                      unsigned char *buf0, long long off1,
                      unsigned char *buf1, long long *result) {
    long long offs[2] = {off0, off1};
    unsigned char *bufs[2] = {buf0, buf1};
    const long long word = (long long)sizeof(void *);
    if (len < 0 || komira_libc_ioctl_size(request) > len) {
        return EINVAL;
    }
    for (int i = 0; i < 2; i++) {
        if (offs[i] >= 0 && offs[i] > len - word) {
            return EINVAL;
        }
    }
    for (int i = 0; i < 2; i++) {
        if (offs[i] >= 0) {
            memcpy(block + offs[i], &bufs[i], sizeof(void *));
        }
    }
    int rc;
    do {
        rc = ioctl(fd, (unsigned long)request, block);
    } while (rc < 0 && errno == EINTR);
    int e = rc < 0 ? errno : 0;
    static const unsigned char zero[sizeof(void *)] = {0};
    for (int i = 0; i < 2; i++) {
        if (offs[i] >= 0) {
            memcpy(block + offs[i], zero, sizeof(void *));
        }
    }
    if (e != 0) {
        return e;
    }
    *result = rc;
    return 0;
}
