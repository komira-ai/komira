// =============================================================================
// _hook_shim.c  --  the file-system calls of hostkeeper_hook.
// =============================================================================
//
// The C half of the package: the state folder is opened, checked, locked,
// read and written through descriptors (`openat` without following a link,
// `fstat`, `flock`, `mkdirat`, `fchown`, `fchmod`, `renameat` with and without
// replacing, `unlinkat`, `fsync`), and the release link is read, resolved and
// swapped (`readlink`, `realpath`, `symlink`, `rename`, `unlink`, a folder
// synced by its path).
//
// A folder above the state folder is only passed through, so it is opened
// for search alone (`O_PATH` on Linux, `O_SEARCH` on macOS): looking at it
// (`fstat`) and opening the next name in it need no right to list it. A
// folder the process may pass but not read (mode 0711, or a macOS sandbox
// that allows only the metadata of the folders above a user's home) is then
// walked through as it is by a lookup of the whole path.
//
// Why a C shim: `openat` is variadic, the `O_*`, `AT_*` and `LOCK_*` values
// and the layout of `struct stat` differ between Linux and macOS, and a
// failed call's errno is read right after it here. Mojo sees fixed-arity
// functions over fixed-width integers.
//
// Conventions:
//   - Every function returns 0 (or a descriptor, or a byte count) on success
//     and -errno on failure, errno read right after the failing call.
//   - Every pointer is the caller's: a NUL-terminated path, an out-slot or a
//     byte buffer, read or written during the call only. Nothing is kept and
//     nothing is allocated.
//   - Every descriptor opened here is close-on-exec, and a descriptor that is
//     returned is the caller's to close (komira_hostkeeper_hook_close).
// =============================================================================

#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#elif !defined(_GNU_SOURCE)
#define _GNU_SOURCE  // renameat2 and RENAME_NOREPLACE
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(__linux__) && !defined(RENAME_NOREPLACE)
#define RENAME_NOREPLACE (1 << 0)
#endif

// How a folder is opened: read-only, a folder, not a link, not inherited.
#define HOOK_DIR_FLAGS (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

// How a folder that is only passed through is opened: for search alone, a
// folder, not a link, not inherited. Such a descriptor can be looked at
// (`fstat`) and opened in (`openat`, `fstatat`, `mkdirat`, `renameat`), but
// not locked, synced or changed; komira_hostkeeper_hook_fsync_dir_at syncs
// the folder it names.
#if defined(__APPLE__)
#define HOOK_PASS_FLAGS (O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
#else
#define HOOK_PASS_FLAGS (O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
#endif

// How a file in the state folder is opened: never through a link, never
// waiting for a writer or a reader of a pipe, not inherited.
#define HOOK_FILE_FLAGS (O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

// `how` of komira_hostkeeper_hook_open_file_at: this file's ABI with
// _ffi.mojo, not platform constants.
#define HOOK_OPEN_READ 0
#define HOOK_OPEN_CREATE 1
#define HOOK_OPEN_TRUNCATE 2

// `which` of komira_hostkeeper_hook_errno: this file's ABI with _ffi.mojo.
#define HOOK_ENOENT 0
#define HOOK_ELOOP 1
#define HOOK_ENOTDIR 2
#define HOOK_EEXIST 3
#define HOOK_ENAMETOOLONG 4

// The kinds komira_hostkeeper_hook_fstat writes in out[0].
#define HOOK_KIND_OTHER 0
#define HOOK_KIND_DIR 1
#define HOOK_KIND_REGULAR 2

// The folder `path` names, opened as HOOK_PASS_FLAGS says when `pass` is 1
// and as HOOK_DIR_FLAGS says when it is 0; a descriptor or -errno.
int32_t komira_hostkeeper_hook_open_dir_path(const char *path, int32_t pass) {
    int fd = openat(AT_FDCWD, path, pass ? HOOK_PASS_FLAGS : HOOK_DIR_FLAGS);
    if (fd < 0) return -errno;
    return fd;
}

// The folder `name` of the folder `dirfd`, opened as `pass` says (as in
// komira_hostkeeper_hook_open_dir_path); a descriptor or -errno.
int32_t komira_hostkeeper_hook_open_dir_at(int32_t dirfd, const char *name,
                                           int32_t pass) {
    int fd = openat(dirfd, name, pass ? HOOK_PASS_FLAGS : HOOK_DIR_FLAGS);
    if (fd < 0) return -errno;
    return fd;
}

// The file `name` of the folder `dirfd`: HOOK_OPEN_READ reads it,
// HOOK_OPEN_CREATE writes it and makes it (mode 0600) when it is not there,
// HOOK_OPEN_TRUNCATE does the same and empties it. A descriptor or -errno.
int32_t komira_hostkeeper_hook_open_file_at(int32_t dirfd, const char *name, int32_t how) {
    int flags = HOOK_FILE_FLAGS;
    if (how == HOOK_OPEN_READ) {
        flags |= O_RDONLY;
    } else if (how == HOOK_OPEN_CREATE) {
        flags |= O_WRONLY | O_CREAT;
    } else if (how == HOOK_OPEN_TRUNCATE) {
        flags |= O_WRONLY | O_CREAT | O_TRUNC;
    } else {
        return -EINVAL;
    }
    int fd = openat(dirfd, name, flags, (mode_t)0600);
    if (fd < 0) return -errno;
    return fd;
}

// What the open descriptor `fd` is: out[0] its kind (HOOK_KIND_*), out[1] its
// owner, out[2] its group, out[3] its permission bits (mode & 07777).
// 0 or -errno.
int32_t komira_hostkeeper_hook_fstat(int32_t fd, int64_t *out) {
    struct stat st;
    if (fstat(fd, &st) != 0) return -errno;
    if (S_ISDIR(st.st_mode)) {
        out[0] = HOOK_KIND_DIR;
    } else if (S_ISREG(st.st_mode)) {
        out[0] = HOOK_KIND_REGULAR;
    } else {
        out[0] = HOOK_KIND_OTHER;
    }
    out[1] = (int64_t)st.st_uid;
    out[2] = (int64_t)st.st_gid;
    out[3] = (int64_t)(st.st_mode & 07777);
    return 0;
}

// Whether the entry `name` of the folder `dirfd` is itself a symbolic link
// (not followed): 1 or 0, or -errno.
int32_t komira_hostkeeper_hook_is_symlink_at(int32_t dirfd, const char *name) {
    struct stat st;
    if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return -errno;
    return S_ISLNK(st.st_mode) ? 1 : 0;
}

// Makes the folder `name` in the folder `dirfd` with the permission bits
// `mode` (less the umask). 0 or -errno.
int32_t komira_hostkeeper_hook_mkdirat(int32_t dirfd, const char *name, int32_t mode) {
    if (mkdirat(dirfd, name, (mode_t)mode) != 0) return -errno;
    return 0;
}

// Gives the open `fd` the group this process runs as, its owner unchanged.
// 0 or -errno.
int32_t komira_hostkeeper_hook_fchown_egid(int32_t fd) {
    if (fchown(fd, (uid_t)-1, getegid()) != 0) return -errno;
    return 0;
}

// Sets the permission bits of the open `fd` to `mode`. 0 or -errno.
int32_t komira_hostkeeper_hook_fchmod(int32_t fd, int32_t mode) {
    if (fchmod(fd, (mode_t)mode) != 0) return -errno;
    return 0;
}

// Renames `from` to `to`, both in the folder `dirfd`. With `noreplace` it
// fails with -EEXIST when something is at `to` (Linux renameat2
// RENAME_NOREPLACE, macOS renameatx_np RENAME_EXCL); otherwise it replaces.
// 0 or -errno.
int32_t komira_hostkeeper_hook_renameat(int32_t dirfd, const char *from, const char *to,
                                        int32_t noreplace) {
    int rc;
    if (noreplace) {
#if defined(__APPLE__)
        rc = renameatx_np(dirfd, from, dirfd, to, RENAME_EXCL);
#else
        rc = renameat2(dirfd, from, dirfd, to, RENAME_NOREPLACE);
#endif
    } else {
        rc = renameat(dirfd, from, dirfd, to);
    }
    if (rc != 0) return -errno;
    return 0;
}

// Removes the file (not a folder) `name` of the folder `dirfd`. 0 or -errno.
int32_t komira_hostkeeper_hook_unlinkat(int32_t dirfd, const char *name) {
    if (unlinkat(dirfd, name, 0) != 0) return -errno;
    return 0;
}

// Syncs the open `fd`. 0 or -errno.
int32_t komira_hostkeeper_hook_fsync(int32_t fd) {
    if (fsync(fd) != 0) return -errno;
    return 0;
}

// Syncs the folder `dirfd`, which may be open for search alone: the folder
// is opened again read-only (as `.` of itself), synced and closed, so the
// process must be allowed to read it. 0 or -errno.
int32_t komira_hostkeeper_hook_fsync_dir_at(int32_t dirfd) {
    int fd = openat(dirfd, ".", HOOK_DIR_FLAGS);
    if (fd < 0) return -errno;
    int rc = komira_hostkeeper_hook_fsync(fd);
    close(fd);
    return rc;
}

// What Rust's `File::sync_all` does: `fsync`, and on macOS
// `fcntl(F_FULLFSYNC)`, which also makes the drive write out its cache.
// 0 or -errno.
int32_t komira_hostkeeper_hook_sync_all(int32_t fd) {
#if defined(__APPLE__)
    if (fcntl(fd, F_FULLFSYNC) == -1) return -errno;
#else
    if (fsync(fd) != 0) return -errno;
#endif
    return 0;
}

// `lock` 1: takes the exclusive lock of the open `fd` without waiting
// (-EWOULDBLOCK when another open file holds it); `lock` 0: releases it.
// 0 or -errno.
int32_t komira_hostkeeper_hook_flock(int32_t fd, int32_t lock) {
    int op = lock ? (LOCK_EX | LOCK_NB) : LOCK_UN;
    if (flock(fd, op) != 0) return -errno;
    return 0;
}

// Closes `fd`. 0 or -errno.
int32_t komira_hostkeeper_hook_close(int32_t fd) {
    if (close(fd) != 0) return -errno;
    return 0;
}

// Reads from `fd` until `cap` bytes are in `buf` or the file ends: the
// number of bytes read, or -errno.
int64_t komira_hostkeeper_hook_read(int32_t fd, uint8_t *buf, int64_t cap) {
    int64_t total = 0;
    while (total < cap) {
        ssize_t n = read(fd, buf + total, (size_t)(cap - total));
        if (n < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        if (n == 0) break;
        total += n;
    }
    return total;
}

// Writes the `len` bytes of `buf` to `fd`, all of them. 0 or -errno.
int32_t komira_hostkeeper_hook_write_all(int32_t fd, const uint8_t *buf, int64_t len) {
    int64_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, buf + done, (size_t)(len - done));
        if (n < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        done += n;
    }
    return 0;
}

// Makes the symbolic link `path` holding `target`. 0 or -errno.
int32_t komira_hostkeeper_hook_symlink(const char *target, const char *path) {
    if (symlink(target, path) != 0) return -errno;
    return 0;
}

// Renames `from` to `to`, replacing what is there. 0 or -errno.
int32_t komira_hostkeeper_hook_rename(const char *from, const char *to) {
    if (rename(from, to) != 0) return -errno;
    return 0;
}

// Removes the file (not a folder) `path`. 0 or -errno.
int32_t komira_hostkeeper_hook_unlink(const char *path) {
    if (unlink(path) != 0) return -errno;
    return 0;
}

// The target of the symbolic link `path`, written to `buf` (no NUL): its
// length, or -errno (-ENAMETOOLONG when it does not fit in `cap` bytes).
int64_t komira_hostkeeper_hook_readlink(const char *path, uint8_t *buf, int64_t cap) {
    ssize_t n = readlink(path, (char *)buf, (size_t)cap);
    if (n < 0) return -errno;
    if ((int64_t)n >= cap) return -ENAMETOOLONG;
    return n;
}

// The real path of `path` (every link resolved), written to `buf` (no NUL):
// its length, or -errno.
int64_t komira_hostkeeper_hook_realpath(const char *path, uint8_t *buf, int64_t cap) {
    char real[PATH_MAX];
    if (realpath(path, real) == NULL) return -errno;
    size_t n = strlen(real);
    if ((int64_t)n > cap) return -ENAMETOOLONG;
    memcpy(buf, real, n);
    return (int64_t)n;
}

// Opens the folder `path` (following links, as opening it by name does),
// syncs it and closes it. 0 or -errno.
int32_t komira_hostkeeper_hook_sync_dir(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -errno;
    int rc = komira_hostkeeper_hook_sync_all(fd);
    close(fd);
    return rc;
}

// The system's text for the errno `e` (strerror), written to `buf` (no NUL):
// its length, cut at `cap` bytes.
int64_t komira_hostkeeper_hook_strerror(int32_t e, uint8_t *buf, int64_t cap) {
    const char *text = strerror(e);
    size_t n = strlen(text);
    if ((int64_t)n > cap) n = (size_t)cap;
    memcpy(buf, text, n);
    return (int64_t)n;
}

// The platform's value of one errno the Mojo side tells apart (HOOK_E*), or
// 0 for a `which` it does not know.
int32_t komira_hostkeeper_hook_errno(int32_t which) {
    switch (which) {
        case HOOK_ENOENT: return ENOENT;
        case HOOK_ELOOP: return ELOOP;
        case HOOK_ENOTDIR: return ENOTDIR;
        case HOOK_EEXIST: return EEXIST;
        case HOOK_ENAMETOOLONG: return ENAMETOOLONG;
        default: return 0;
    }
}
