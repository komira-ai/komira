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
#define _GNU_SOURCE  // pipe2, statx, MSG_CMSG_CLOEXEC
#endif
#include <errno.h>
#include <stdint.h>
#include <sys/types.h>
#include <unistd.h>

uint32_t komira_fuse_euid(void) { return (uint32_t)geteuid(); }

uint32_t komira_fuse_egid(void) { return (uint32_t)getegid(); }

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

#endif
