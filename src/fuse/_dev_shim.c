// =============================================================================
// _dev_shim.c  --  the system calls of fuse: /dev/fuse, mount and unmount.
// =============================================================================
//
// The C half of the package, which owns /dev/fuse and the mounts made with it:
// the device opened, cloned (FUSE_DEV_IOC_CLONE), read and written; mount(2)
// and umount2(2); the device number of a mount point (statx, without a request
// to the file system); the write to a connection's `abort` file; and the run of
// the mount helper, `fusermount3`, which mounts as a user without
// CAP_SYS_ADMIN and passes the descriptor back over a socket (_FUSE_COMMFD).
// The READ reply path: its pipes (non-blocking, sized with F_SETPIPE_SZ),
// splice(2) into a pipe and from it into the device, pread(2) of the data and
// a reply written in two parts with one writev(2). The hand-over of a live
// connection: a descriptor duplicated, the terms record in a sealed memfd,
// and every descriptor of the connection passed in one SCM_RIGHTS message.
//
// Why a C shim: ioctl, open and fcntl are variadic; the MS_*, MNT_*, O_* and
// ioctl numbers are the platform's (rule M8); and a failed call's errno is
// read right after it here. Mojo sees fixed-arity functions over fixed-width
// integers.
//
// Conventions:
//   - Every function returns 0 (or a descriptor, or a byte count) on success
//     and -errno on failure, errno read right after the failing call. A call a
//     signal interrupted is made again.
//   - Every pointer is the caller's: a NUL-terminated string, a byte buffer or
//     an out-array, read or written during the call only. Nothing is kept. The
//     helper's run allocates its argument and environment arrays and frees
//     them before it returns.
//   - Every descriptor opened here is close-on-exec, and a descriptor that is
//     returned is the caller's to close (libc's `OwnedFd` closes it).
//
// FUSE mounts are Linux's. Elsewhere every call but the user ids answers
// -ENOSYS, so the package builds and its Linux-only calls refuse by name.
// =============================================================================

#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE  // pipe2, statx, splice, F_SETPIPE_SZ, MSG_CMSG_CLOEXEC
#endif
#include <errno.h>
#include <stdint.h>
#include <sys/types.h>
#include <unistd.h>

uint32_t komira_fuse_euid(void) { return (uint32_t)geteuid(); }

uint32_t komira_fuse_egid(void) { return (uint32_t)getegid(); }

// The size of a memory page, bytes: what a pipe buffer holds.
int64_t komira_fuse_page_size(void) {
    long page = sysconf(_SC_PAGESIZE);
    return page > 0 ? (int64_t)page : 4096;
}

#if defined(__linux__)

#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/wait.h>

extern char **environ;

// FUSE_DEV_IOC_CLONE of the uapi fuse.h the package pins (protocol 7.45):
// _IOR(229, 0, uint32_t).
#define KOMIRA_FUSE_DEV_IOC_CLONE _IOR(229, 0, uint32_t)

// The mount flags as the package numbers them (`_FLAG_*` of
// mount_options.mojo).
#define KOMIRA_FUSE_RDONLY 1
#define KOMIRA_FUSE_NOSUID 2
#define KOMIRA_FUSE_NODEV 4

// The helper's end of the socket, at this number in the helper.
#define KOMIRA_FUSE_COMMFD 3

// The part of the helper's run that failed (out[0]): the socket the
// descriptor comes back on, or the start and wait of the helper.
#define KOMIRA_FUSE_PHASE_SPAWN 0
#define KOMIRA_FUSE_PHASE_SOCKET 1

int32_t komira_fuse_open(const char *path) {
    int fd;
    do {
        fd = open(path, O_RDWR | O_CLOEXEC);
    } while (fd < 0 && errno == EINTR);
    return fd < 0 ? -errno : fd;
}

int32_t komira_fuse_clone(int32_t new_fd, int32_t source_fd) {
    // The kernel (fuse_dev_ioctl_clone) reads one uint32_t through the
    // pointer: `source`, alive for the call.
    uint32_t source = (uint32_t)source_fd;
    return ioctl(new_fd, KOMIRA_FUSE_DEV_IOC_CLONE, &source) != 0 ? -errno : 0;
}

int64_t komira_fuse_read(int32_t fd, uint8_t *buf, int64_t cap) {
    ssize_t n;
    do {
        n = read(fd, buf, (size_t)cap);
    } while (n < 0 && errno == EINTR);
    if (n < 0) {
        // The connection is gone (unmounted, or aborted without
        // FUSE_ABORT_ERROR): the read answers 0, as an end of input does.
        return errno == ENODEV ? 0 : -errno;
    }
    return (int64_t)n;
}

int64_t komira_fuse_write(int32_t fd, const uint8_t *buf, int64_t len) {
    ssize_t n;
    do {
        n = write(fd, buf, (size_t)len);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

int32_t komira_fuse_mount(const char *source, const char *target,
                          const char *fstype, int32_t flags, const char *data) {
    unsigned long ms = 0;
    if (flags & KOMIRA_FUSE_RDONLY) ms |= MS_RDONLY;
    if (flags & KOMIRA_FUSE_NOSUID) ms |= MS_NOSUID;
    if (flags & KOMIRA_FUSE_NODEV) ms |= MS_NODEV;
    return mount(source, target, fstype, ms, data) != 0 ? -errno : 0;
}

int32_t komira_fuse_umount(const char *target, int32_t lazy) {
    return umount2(target, lazy ? MNT_DETACH : 0) != 0 ? -errno : 0;
}

int64_t komira_fuse_connection(const char *path) {
    // AT_STATX_DONT_SYNC: the kernel asks the file system nothing, which may
    // not be served.
    struct statx st;
    if (statx(AT_FDCWD, path, AT_STATX_DONT_SYNC, 0, &st) != 0) return -errno;
    // The kernel's MKDEV: 12 bits of major above 20 bits of minor.
    return (int64_t)(((uint64_t)st.stx_dev_major << 20) |
                     (st.stx_dev_minor & 0xfffffu));
}

int32_t komira_fuse_abort(const char *path) {
    int fd;
    do {
        fd = open(path, O_WRONLY | O_CLOEXEC);
    } while (fd < 0 && errno == EINTR);
    if (fd < 0) return -errno;
    ssize_t n;
    do {
        n = write(fd, "1", 1);
    } while (n < 0 && errno == EINTR);
    int err = n < 0 ? errno : 0;
    close(fd);
    return -err;
}

// A descriptor moved to 5 or above, close-on-exec, so the numbers the helper
// is given (0, 1, 2 and KOMIRA_FUSE_COMMFD) are never one of ours.
static int move_high(int fd) {
    if (fd >= 5) return fd;
    int moved = fcntl(fd, F_DUPFD_CLOEXEC, 5);
    int err = errno;
    close(fd);
    errno = err;
    return moved;
}

static void close_if(int fd) {
    if (fd >= 0) close(fd);
}

// The first descriptor queued on `sock` (SCM_RIGHTS), or -1 when nothing with
// one is queued; -errno when the receive fails. Never waits: the helper has
// exited, so what it sent is queued, and nothing more comes even if a child
// another thread spawned meanwhile holds its end. Any further descriptor is
// closed.
static int receive_fd(int sock) {
    uint8_t byte = 0;
    struct iovec iov = {.iov_base = &byte, .iov_len = 1};
    union {
        struct cmsghdr align;
        char space[CMSG_SPACE(sizeof(int) * 4)];
    } control;
    memset(&control, 0, sizeof(control));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.space;
    msg.msg_controllen = sizeof(control.space);
    ssize_t n;
    do {
        n = recvmsg(sock, &msg, MSG_DONTWAIT | MSG_CMSG_CLOEXEC);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return (errno == EAGAIN || errno == EWOULDBLOCK) ? -1 : -errno;
    int got = -1;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c != NULL;
         c = CMSG_NXTHDR(&msg, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        size_t count = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
        for (size_t i = 0; i < count; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(int));
            if (got < 0) {
                got = fd;
            } else {
                close(fd);
            }
        }
    }
    return got;
}

// Runs `program` (looked up on PATH when it holds no `/`) with the `argc`
// arguments in `args` (each NUL-terminated, one after the other), stdin and
// stdout on /dev/null and stderr captured: its first `err_cap` bytes are
// kept in `err_buf`, the rest read and dropped, so the helper never blocks on
// a full pipe. With `pass_comm`, the helper gets one end of a socket pair at
// descriptor KOMIRA_FUSE_COMMFD and `_FUSE_COMMFD` naming it, and the first
// descriptor it passed back is received.
//
// out[0]: what failed when the call returns -errno, 0 the start or the wait
// of the helper and 1 the socket; out[1]: the
// helper's status, its exit code or 128 + the signal that ended it; out[2]:
// the bytes of stderr kept; out[3]: the descriptor received, or -1.
// Returns 0 once the helper ran (whatever its status), -errno otherwise.
int64_t komira_fuse_run_helper(const char *program, const char *args,
                               int64_t argc, int32_t pass_comm, uint8_t *err_buf,
                               int64_t err_cap, int64_t *out) {
    out[0] = KOMIRA_FUSE_PHASE_SOCKET;
    out[1] = -1;
    out[2] = 0;
    out[3] = -1;
    int sv[2] = {-1, -1};
    int ep[2] = {-1, -1};
    char **argv = NULL;
    char **envp = NULL;
    char comm_env[32];
    int64_t rc = 0;
    int fa_made = 0;
    posix_spawn_file_actions_t fa;

    if (pass_comm) {
        if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sv) != 0) {
            rc = -errno;
            goto done;
        }
        sv[0] = move_high(sv[0]);
        if (sv[0] < 0) {
            rc = -errno;
            goto done;
        }
        sv[1] = move_high(sv[1]);
        if (sv[1] < 0) {
            rc = -errno;
            goto done;
        }
    }
    out[0] = KOMIRA_FUSE_PHASE_SPAWN;
    if (pipe2(ep, O_CLOEXEC) != 0) {
        rc = -errno;
        goto done;
    }
    ep[0] = move_high(ep[0]);
    if (ep[0] < 0) {
        rc = -errno;
        goto done;
    }
    ep[1] = move_high(ep[1]);
    if (ep[1] < 0) {
        rc = -errno;
        goto done;
    }

    argv = calloc((size_t)argc + 2, sizeof(char *));
    if (argv == NULL) {
        rc = -ENOMEM;
        goto done;
    }
    argv[0] = (char *)program;
    const char *p = args;
    for (int64_t i = 0; i < argc; i++) {
        argv[i + 1] = (char *)p;
        p += strlen(p) + 1;
    }

    // This process's environment without any _FUSE_COMMFD, and ours.
    size_t envc = 0;
    while (environ != NULL && environ[envc] != NULL) envc++;
    envp = calloc(envc + 2, sizeof(char *));
    if (envp == NULL) {
        rc = -ENOMEM;
        goto done;
    }
    size_t k = 0;
    for (size_t i = 0; i < envc; i++) {
        if (strncmp(environ[i], "_FUSE_COMMFD=", 13) != 0) envp[k++] = environ[i];
    }
    if (pass_comm) {
        snprintf(comm_env, sizeof(comm_env), "_FUSE_COMMFD=%d", KOMIRA_FUSE_COMMFD);
        envp[k++] = comm_env;
    }

    int e = posix_spawn_file_actions_init(&fa);
    if (e != 0) {
        rc = -e;
        goto done;
    }
    fa_made = 1;
    e = posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    if (e == 0) e = posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);
    if (e == 0) e = posix_spawn_file_actions_adddup2(&fa, ep[1], 2);
    if (e == 0 && pass_comm) e = posix_spawn_file_actions_adddup2(&fa, sv[1], KOMIRA_FUSE_COMMFD);
    if (e != 0) {
        rc = -e;
        goto done;
    }

    pid_t pid;
    e = posix_spawnp(&pid, program, &fa, NULL, argv, envp);
    if (e != 0) {
        rc = -e;
        goto done;
    }
    close(ep[1]);
    ep[1] = -1;
    close_if(sv[1]);
    sv[1] = -1;

    // Read stderr to its end before the wait, so a helper that writes much
    // never blocks on a full pipe.
    int64_t kept = 0;
    uint8_t drop[512];
    for (;;) {
        uint8_t *into = kept < err_cap ? err_buf + kept : drop;
        size_t room = kept < err_cap ? (size_t)(err_cap - kept) : sizeof(drop);
        ssize_t n = read(ep[0], into, room);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        if (kept < err_cap) kept += n;
    }
    out[2] = kept;
    int status = 0;
    pid_t w;
    do {
        w = waitpid(pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    if (w < 0) {
        rc = -errno;
        goto done;
    }
    if (WIFEXITED(status)) {
        out[1] = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        out[1] = 128 + WTERMSIG(status);
    }

    if (pass_comm) {
        out[0] = KOMIRA_FUSE_PHASE_SOCKET;
        int fd = receive_fd(sv[0]);
        if (fd < -1) {
            rc = fd;
            goto done;
        }
        out[3] = fd;
    }

done:
    if (fa_made) posix_spawn_file_actions_destroy(&fa);
    free(argv);
    free(envp);
    close_if(sv[0]);
    close_if(sv[1]);
    close_if(ep[0]);
    close_if(ep[1]);
    return rc;
}

// ---- The READ reply path ------------------------------------------------

// A close-on-exec pipe, non-blocking when `nonblock` is not 0: its read end
// in the high 32 bits and its write end in the low 32, or -errno.
int64_t komira_fuse_pipe(int32_t nonblock) {
    int p[2];
    int flags = O_CLOEXEC | (nonblock ? O_NONBLOCK : 0);
    if (pipe2(p, flags) != 0) return -errno;
    return ((int64_t)p[0] << 32) | (int64_t)(uint32_t)p[1];
}

// The bytes the pipe `fd` holds (F_GETPIPE_SZ).
int64_t komira_fuse_pipe_size(int32_t fd) {
    int n = fcntl(fd, F_GETPIPE_SZ);
    return n < 0 ? -errno : n;
}

// Asks the pipe `fd` to hold `bytes` (F_SETPIPE_SZ): the size it got (the
// kernel rounds up to a power of two of pages), or -errno: EPERM past
// fs.pipe-max-size or the user's total without CAP_SYS_RESOURCE, EINVAL past
// what any pipe holds.
int64_t komira_fuse_set_pipe_size(int32_t fd, int64_t bytes) {
    if (bytes < 1 || bytes > INT32_MAX) return -EINVAL;
    int n = fcntl(fd, F_SETPIPE_SZ, (int)bytes);
    return n < 0 ? -errno : n;
}

// splice(2) of at most `len` bytes from `fd_in` (read at `off_in`, or at its
// own position when `off_in` is below 0) to `fd_out`, SPLICE_F_NONBLOCK and
// never SPLICE_F_MOVE: a full pipe gives a short count (or -EAGAIN), never a
// blocked thread, and the pages of the data file stay in its page cache. The
// bytes moved (0: the data ended), or -errno.
int64_t komira_fuse_splice(int32_t fd_in, int64_t off_in, int32_t fd_out, int64_t len) {
    loff_t at = (loff_t)off_in;
    ssize_t n;
    do {
        n = splice(fd_in, off_in >= 0 ? &at : NULL, fd_out, NULL, (size_t)len,
                   SPLICE_F_NONBLOCK);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

// pread(2) of at most `len` bytes of `fd` at `off` into `buf`.
int64_t komira_fuse_pread(int32_t fd, uint8_t *buf, int64_t len, int64_t off) {
    ssize_t n;
    do {
        n = pread(fd, buf, (size_t)len, (off_t)off);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

// One writev(2) of `a` then `b`: a reply's header and its payload as one
// message.
int64_t komira_fuse_writev2(int32_t fd, const uint8_t *a, int64_t a_len,
                            const uint8_t *b, int64_t b_len) {
    struct iovec iov[2] = {
        {.iov_base = (void *)a, .iov_len = (size_t)a_len},
        {.iov_base = (void *)b, .iov_len = (size_t)b_len},
    };
    ssize_t n;
    do {
        n = writev(fd, iov, b_len > 0 ? 2 : 1);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

// ---- The hand-over of a live connection --------------------------------

// The seals of the terms memfd: nobody can change it once written.
#ifndef F_ADD_SEALS
#define F_ADD_SEALS 1033
#define F_GET_SEALS 1034
#endif
#ifndef F_SEAL_SEAL
#define F_SEAL_SEAL 0x0001
#define F_SEAL_SHRINK 0x0002
#define F_SEAL_GROW 0x0004
#define F_SEAL_WRITE 0x0008
#endif
#define KOMIRA_FUSE_SEALS (F_SEAL_SEAL | F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE)
#define KOMIRA_FUSE_MFD_CLOEXEC 0x0001U
#define KOMIRA_FUSE_MFD_ALLOW_SEALING 0x0002U
#define KOMIRA_FUSE_MFD_NOEXEC_SEAL 0x0008U

// The most descriptors one SCM_RIGHTS message carries (SCM_MAX_FD).
#define KOMIRA_FUSE_SCM_MAX_FD 253

// A close-on-exec descriptor of the open file `fd`.
int32_t komira_fuse_dup(int32_t fd) {
    int d = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    return d < 0 ? -errno : d;
}

// A sealed memfd holding the `len` bytes of `bytes` (memfd_create by its
// system call, so the C library's version does not matter; MFD_NOEXEC_SEAL
// where the kernel knows it, Linux 6.3 on), or -errno.
int32_t komira_fuse_terms_create(const uint8_t *bytes, int64_t len) {
    const char *name = "tsfuse-handover";
    unsigned base = KOMIRA_FUSE_MFD_CLOEXEC | KOMIRA_FUSE_MFD_ALLOW_SEALING;
    int fd = (int)syscall(SYS_memfd_create, name, base | KOMIRA_FUSE_MFD_NOEXEC_SEAL);
    if (fd < 0 && errno == EINVAL) fd = (int)syscall(SYS_memfd_create, name, base);
    if (fd < 0) return -errno;
    int64_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, bytes + done, (size_t)(len - done));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            int err = n < 0 ? errno : EIO;
            close(fd);
            return -err;
        }
        done += n;
    }
    if (fcntl(fd, F_ADD_SEALS, KOMIRA_FUSE_SEALS) != 0) {
        int err = errno;
        close(fd);
        return -err;
    }
    return fd;
}

// 1 when `fd` carries every seal of a terms memfd; 0 otherwise (a device, a
// socket or a plain file: F_GET_SEALS refuses them, and nothing is read).
int32_t komira_fuse_terms_sealed(int32_t fd) {
    int seals = fcntl(fd, F_GET_SEALS);
    return seals >= 0 && (seals & KOMIRA_FUSE_SEALS) == KOMIRA_FUSE_SEALS;
}

// The first `cap` bytes of the terms memfd `fd` (fewer where it ends), read
// from offset 0.
int64_t komira_fuse_terms_read(int32_t fd, uint8_t *buf, int64_t cap) {
    int64_t got = 0;
    while (got < cap) {
        ssize_t n = pread(fd, buf + got, (size_t)(cap - got), (off_t)got);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return -errno;
        if (n == 0) break;
        got += n;
    }
    return got;
}

// One sendmsg(2) on `sock` of the `len` bytes of `data` with the `count`
// descriptors of `fds` as SCM_RIGHTS (MSG_NOSIGNAL: a peer that is gone is
// EPIPE, not a signal). The bytes sent, or -errno; more than SCM_MAX_FD
// descriptors is -EINVAL.
int64_t komira_fuse_send_rights(int32_t sock, const uint8_t *data, int64_t len,
                                const int32_t *fds, int64_t count) {
    if (count < 0 || count > KOMIRA_FUSE_SCM_MAX_FD) return -EINVAL;
    union {
        struct cmsghdr align;
        char space[CMSG_SPACE(sizeof(int) * KOMIRA_FUSE_SCM_MAX_FD)];
    } control;
    memset(&control, 0, sizeof(control));
    struct iovec iov = {.iov_base = (void *)data, .iov_len = (size_t)len};
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    if (count > 0) {
        msg.msg_control = control.space;
        msg.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)count);
        struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)count);
        for (int64_t i = 0; i < count; i++) {
            int fd = fds[i];
            memcpy(CMSG_DATA(c) + (size_t)i * sizeof(int), &fd, sizeof(int));
        }
    }
    ssize_t n;
    do {
        n = sendmsg(sock, &msg, MSG_NOSIGNAL);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

// One recvmsg(2) on `sock`: at most `cap` bytes into `data`, and the
// descriptors that came with them, close-on-exec, the first `fds_cap` kept in
// `fds` (any more are closed). out[0]: the descriptors kept. The bytes
// received (0: the peer closed its end), or -errno; a message whose
// descriptors did not fit the control buffer (MSG_CTRUNC: some were lost) is
// -EMSGSIZE, with every descriptor that came closed.
int64_t komira_fuse_recv_rights(int32_t sock, uint8_t *data, int64_t cap,
                                int32_t *fds, int64_t fds_cap, int64_t *out) {
    out[0] = 0;
    union {
        struct cmsghdr align;
        char space[CMSG_SPACE(sizeof(int) * KOMIRA_FUSE_SCM_MAX_FD)];
    } control;
    memset(&control, 0, sizeof(control));
    struct iovec iov = {.iov_base = data, .iov_len = (size_t)cap};
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.space;
    msg.msg_controllen = sizeof(control.space);
    ssize_t n;
    do {
        n = recvmsg(sock, &msg, MSG_CMSG_CLOEXEC);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return -errno;
    int64_t kept = 0;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c != NULL;
         c = CMSG_NXTHDR(&msg, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        size_t count = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
        for (size_t i = 0; i < count; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(int));
            if (kept < fds_cap) {
                fds[kept++] = fd;
            } else {
                close(fd);
            }
        }
    }
    if (msg.msg_flags & MSG_CTRUNC) {
        for (int64_t i = 0; i < kept; i++) close(fds[i]);
        return -EMSGSIZE;
    }
    out[0] = kept;
    return (int64_t)n;
}

#else  // not Linux: FUSE mounts are Linux's.

int32_t komira_fuse_open(const char *path) {
    (void)path;
    return -ENOSYS;
}

int32_t komira_fuse_clone(int32_t new_fd, int32_t source_fd) {
    (void)new_fd;
    (void)source_fd;
    return -ENOSYS;
}

int64_t komira_fuse_read(int32_t fd, uint8_t *buf, int64_t cap) {
    ssize_t n;
    do {
        n = read(fd, buf, (size_t)cap);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

int64_t komira_fuse_write(int32_t fd, const uint8_t *buf, int64_t len) {
    ssize_t n;
    do {
        n = write(fd, buf, (size_t)len);
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : (int64_t)n;
}

int32_t komira_fuse_mount(const char *source, const char *target,
                          const char *fstype, int32_t flags, const char *data) {
    (void)source;
    (void)target;
    (void)fstype;
    (void)flags;
    (void)data;
    return -ENOSYS;
}

int32_t komira_fuse_umount(const char *target, int32_t lazy) {
    (void)target;
    (void)lazy;
    return -ENOSYS;
}

int64_t komira_fuse_connection(const char *path) {
    (void)path;
    return -ENOSYS;
}

int32_t komira_fuse_abort(const char *path) {
    (void)path;
    return -ENOSYS;
}

int64_t komira_fuse_run_helper(const char *program, const char *args,
                               int64_t argc, int32_t pass_comm, uint8_t *err_buf,
                               int64_t err_cap, int64_t *out) {
    (void)program;
    (void)args;
    (void)argc;
    (void)pass_comm;
    (void)err_buf;
    (void)err_cap;
    out[0] = 0;  // the start of the helper
    out[1] = -1;
    out[2] = 0;
    out[3] = -1;
    return -ENOSYS;
}


int64_t komira_fuse_pipe(int32_t nonblock) {
    (void)nonblock;
    return -ENOSYS;
}

int64_t komira_fuse_pipe_size(int32_t fd) {
    (void)fd;
    return -ENOSYS;
}

int64_t komira_fuse_set_pipe_size(int32_t fd, int64_t bytes) {
    (void)fd;
    (void)bytes;
    return -ENOSYS;
}

int64_t komira_fuse_splice(int32_t fd_in, int64_t off_in, int32_t fd_out, int64_t len) {
    (void)fd_in;
    (void)off_in;
    (void)fd_out;
    (void)len;
    return -ENOSYS;
}

int64_t komira_fuse_pread(int32_t fd, uint8_t *buf, int64_t len, int64_t off) {
    (void)fd;
    (void)buf;
    (void)len;
    (void)off;
    return -ENOSYS;
}

int64_t komira_fuse_writev2(int32_t fd, const uint8_t *a, int64_t a_len,
                            const uint8_t *b, int64_t b_len) {
    (void)fd;
    (void)a;
    (void)a_len;
    (void)b;
    (void)b_len;
    return -ENOSYS;
}

int32_t komira_fuse_dup(int32_t fd) {
    (void)fd;
    return -ENOSYS;
}

int32_t komira_fuse_terms_create(const uint8_t *bytes, int64_t len) {
    (void)bytes;
    (void)len;
    return -ENOSYS;
}

int32_t komira_fuse_terms_sealed(int32_t fd) {
    (void)fd;
    return 0;
}

int64_t komira_fuse_terms_read(int32_t fd, uint8_t *buf, int64_t cap) {
    (void)fd;
    (void)buf;
    (void)cap;
    return -ENOSYS;
}

int64_t komira_fuse_send_rights(int32_t sock, const uint8_t *data, int64_t len,
                                const int32_t *fds, int64_t count) {
    (void)sock;
    (void)data;
    (void)len;
    (void)fds;
    (void)count;
    return -ENOSYS;
}

int64_t komira_fuse_recv_rights(int32_t sock, uint8_t *data, int64_t cap,
                                int32_t *fds, int64_t fds_cap, int64_t *out) {
    (void)sock;
    (void)data;
    (void)cap;
    (void)fds;
    (void)fds_cap;
    out[0] = 0;
    return -ENOSYS;
}

#endif
