// Fixed-arity C wrappers over the calls a host agent makes on the process
// and the kernel: the mount API (open_tree, mount_setattr, move_mount),
// unshare and setns, bind_in_netns, the ids, a resource limit and the
// scheduling priority, kill and execv, and the XFS project-quota ioctls and
// quotactl. The libc package's mount_calls.mojo, namespaces.mojo,
// process_calls.mojo and xfs_quota.mojo call them.
//
// The kinds a call takes (a namespace, a resource, a signal) are this
// package's own numbers, mapped here to the platform's, so no platform
// constant is spelled in Mojo. Each call returns 0 or the positive errno,
// read right after the call; open_tree returns the descriptor or -errno. No
// pointer argument is kept past the call: a buffer or a string belongs to the
// caller, which frees it when the call returns.
//
// The mount API, the namespaces, bind_in_netns, the quota, the setting of
// ids and the priority are Linux's: on another platform each answers ENOSYS.
// The limit, kill and execv are POSIX's.
//
// On Linux, unshare, setns, the ids, the priority and quotactl are made with
// syscall(2), not their libc wrappers: the archive may leave undefined only
// what buildrules' floor list (rules/cxx/archive/src/floor_symbols.txt)
// names, and syscall is there while those wrappers are not. For the ids it
// is also the per-thread call (glibc's wrappers change every thread).
//
// This file is the only definition of these symbols. It belongs to the same
// native library as komira_libc_posix.c (`[native.komira_libc_posix]` of
// mopm.toml).

#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1  // CLONE_NEW*, syscall, IP_FREEBIND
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

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(__linux__)
#include <linux/dqblk_xfs.h>
#include <linux/fs.h>
#include <linux/mount.h>
#include <sched.h>
#include <sys/ioctl.h>
#include <sys/quota.h>
#include <sys/syscall.h>

#ifndef AT_RECURSIVE
#define AT_RECURSIVE 0x8000  // <linux/fcntl.h>: apply to the whole subtree
#endif
#ifndef IP_FREEBIND
#define IP_FREEBIND 15  // <linux/in.h>
#endif

// The sizes the kernel copies for each struct the quota calls lend it.
_Static_assert(sizeof(struct fsxattr) == 28, "struct fsxattr");
_Static_assert(sizeof(struct fs_disk_quota) == 112, "struct fs_disk_quota");
_Static_assert(sizeof(struct fs_quota_stat) == 80, "struct fs_quota_stat");
#endif

// ---------------------------------------------------------------------------
// The mount API.
// ---------------------------------------------------------------------------

// A detached copy of the mount tree at the directory open as `fd`, with every
// mount below it (open_tree with OPEN_TREE_CLONE, AT_RECURSIVE and
// AT_EMPTY_PATH, close-on-exec): the new descriptor, or -errno. EPERM without
// CAP_SYS_ADMIN over the caller's mount namespace.
int komira_libc_open_tree_clone(int fd) {
#if defined(__linux__)
    unsigned int flags =
        OPEN_TREE_CLONE | OPEN_TREE_CLOEXEC | AT_RECURSIVE | AT_EMPTY_PATH;
    long tree = syscall(SYS_open_tree, fd, "", flags);
    return tree < 0 ? -errno : (int)tree;
#else
    (void)fd;
    return -ENOSYS;
#endif
}

// mount_setattr(2) of the mount tree open as `tree` and every mount below it:
// private, nosuid and nodev, and read-only and noexec when asked. Nothing is
// cleared, so a tree that is read-only stays so.
int komira_libc_mount_setattr(int tree, int read_only, int no_exec) {
#if defined(__linux__)
    struct mount_attr attr;
    memset(&attr, 0, sizeof attr);
    attr.attr_set = MOUNT_ATTR_NOSUID | MOUNT_ATTR_NODEV;
    if (read_only) {
        attr.attr_set |= MOUNT_ATTR_RDONLY;
    }
    if (no_exec) {
        attr.attr_set |= MOUNT_ATTR_NOEXEC;
    }
    attr.propagation = MS_PRIVATE;
    long rc = syscall(SYS_mount_setattr, tree, "", AT_EMPTY_PATH | AT_RECURSIVE,
                      &attr, sizeof attr);
    return rc == 0 ? 0 : errno;
#else
    (void)tree;
    (void)read_only;
    (void)no_exec;
    return ENOSYS;
#endif
}

// move_mount(2) of the mount tree open as `tree` onto the directory `point`
// (MOVE_MOUNT_F_EMPTY_PATH; `point` relative to the current directory).
int komira_libc_move_mount(int tree, const char *point) {
#if defined(__linux__)
    long rc = syscall(SYS_move_mount, tree, "", AT_FDCWD, point,
                      MOVE_MOUNT_F_EMPTY_PATH);
    return rc == 0 ? 0 : errno;
#else
    (void)tree;
    (void)point;
    return ENOSYS;
#endif
}

// ---------------------------------------------------------------------------
// Namespaces.
// ---------------------------------------------------------------------------

// The kinds of `Namespace` in namespaces.mojo.
#define KOMIRA_NS_NET 1
#define KOMIRA_NS_MOUNT 2

#if defined(__linux__)
// The CLONE_NEW* flag of the kind `kind` into `*out`; EINVAL for a kind this
// file does not know.
static int ns_flag(int kind, int *out) {
    if (kind == KOMIRA_NS_NET) {
        *out = CLONE_NEWNET;
        return 0;
    }
    if (kind == KOMIRA_NS_MOUNT) {
        *out = CLONE_NEWNS;
        return 0;
    }
    return EINVAL;
}
#endif

// unshare(2): the calling thread gets a new namespace of the kind `kind`.
int komira_libc_unshare(int kind) {
#if defined(__linux__)
    int flag;
    int e = ns_flag(kind, &flag);
    if (e != 0) {
        return e;
    }
    return syscall(SYS_unshare, flag) == 0 ? 0 : errno;
#else
    (void)kind;
    return ENOSYS;
#endif
}

// setns(2): the calling thread joins the namespace open as `fd`, which must
// be of the kind `kind`.
int komira_libc_setns(int fd, int kind) {
#if defined(__linux__)
    int flag;
    int e = ns_flag(kind, &flag);
    if (e != 0) {
        return e;
    }
    return syscall(SYS_setns, fd, flag) == 0 ? 0 : errno;
#else
    (void)fd;
    (void)kind;
    return ENOSYS;
#endif
}

// The step of bind_in_netns that failed (`BindStep` in namespaces.mojo).
#define KOMIRA_BIND_STEP_THREAD 1
#define KOMIRA_BIND_STEP_SETNS 2
#define KOMIRA_BIND_STEP_SOCKET 3
#define KOMIRA_BIND_STEP_FREEBIND 4
#define KOMIRA_BIND_STEP_BIND 5
#define KOMIRA_BIND_STEP_LISTEN 6
#define KOMIRA_BIND_STEP_NAME 7

// How many connections a listener holds that are not accepted yet.
#define KOMIRA_BIND_BACKLOG 128

#if defined(__linux__)
// What the thread of komira_libc_bind_in_netns is given and answers.
struct netns_bind {
    int ns_fd;
    const unsigned short *ports;
    long long count;
    int *out_fds;
    unsigned short *out_ports;
    int err;
    int step;
    long long index;
};

// Closes `fd` without changing errno.
static void close_quietly(int fd) {
    int e = errno;
    close(fd);
    errno = e;
}

// A listener on 127.0.0.1 at `port`, bound whether or not that address is up
// yet (IP_FREEBIND), into job->out_fds[i] and the port it got into
// job->out_ports[i]. On failure: job->err and job->step, and no descriptor.
static int listen_on(struct netns_bind *job, long long i) {
    int s = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s < 0) {
        job->step = KOMIRA_BIND_STEP_SOCKET;
        return errno;
    }
    int one = 1;
    if (setsockopt(s, IPPROTO_IP, IP_FREEBIND, &one, sizeof one) != 0) {
        job->step = KOMIRA_BIND_STEP_FREEBIND;
        close_quietly(s);
        return errno;
    }
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(job->ports[i]);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&addr, sizeof addr) != 0) {
        job->step = KOMIRA_BIND_STEP_BIND;
        close_quietly(s);
        return errno;
    }
    if (listen(s, KOMIRA_BIND_BACKLOG) != 0) {
        job->step = KOMIRA_BIND_STEP_LISTEN;
        close_quietly(s);
        return errno;
    }
    struct sockaddr_in got;
    socklen_t len = sizeof got;
    if (getsockname(s, (struct sockaddr *)&got, &len) != 0) {
        job->step = KOMIRA_BIND_STEP_NAME;
        close_quietly(s);
        return errno;
    }
    job->out_fds[i] = s;
    job->out_ports[i] = ntohs(got.sin_port);
    return 0;
}

// The thread of komira_libc_bind_in_netns: joins the namespace, binds each
// port in turn, and ends. When a port fails, the listeners already made are
// closed and the answer names the step and the port's index.
static void *netns_bind_thread(void *arg) {
    struct netns_bind *job = (struct netns_bind *)arg;
    if (syscall(SYS_setns, job->ns_fd, CLONE_NEWNET) != 0) {
        job->err = errno;
        job->step = KOMIRA_BIND_STEP_SETNS;
        return NULL;
    }
    for (long long i = 0; i < job->count; i++) {
        int e = listen_on(job, i);
        if (e != 0) {
            job->err = e;
            job->index = i;
            for (long long j = 0; j < i; j++) {
                close(job->out_fds[j]);
                job->out_fds[j] = -1;
            }
            return NULL;
        }
    }
    return NULL;
}
#endif

// A listener on 127.0.0.1 at each of the `count` ports `ports` (0 for one the
// kernel picks), made in the network namespace open as `ns_fd` by a thread
// that joins it (setns), binds each, and ends: the calling thread never
// leaves its own namespace, and a socket keeps the namespace it was made in.
// On success `out_fds[i]` is the listener of `ports[i]`, close-on-exec and
// owned by the caller, and `out_ports[i]` the port it is bound to. On failure
// no listener is left open, the answer is the errno, and `out_failed` holds
// {the step that failed, the index of the port it failed on}.
int komira_libc_bind_in_netns(int ns_fd, const unsigned short *ports,
                              long long count, int *out_fds,
                              unsigned short *out_ports,
                              long long *out_failed) {
    out_failed[0] = 0;
    out_failed[1] = 0;
#if defined(__linux__)
    struct netns_bind job;
    memset(&job, 0, sizeof job);
    job.ns_fd = ns_fd;
    job.ports = ports;
    job.count = count;
    job.out_fds = out_fds;
    job.out_ports = out_ports;
    pthread_t thread;
    int rc = pthread_create(&thread, NULL, netns_bind_thread, &job);
    if (rc != 0) {
        out_failed[0] = KOMIRA_BIND_STEP_THREAD;
        return rc;
    }
    pthread_join(thread, NULL);
    out_failed[0] = job.step;
    out_failed[1] = job.index;
    return job.err;
#else
    (void)ns_fd;
    (void)ports;
    (void)count;
    (void)out_fds;
    (void)out_ports;
    out_failed[0] = KOMIRA_BIND_STEP_SETNS;
    return ENOSYS;
#endif
}

// ---------------------------------------------------------------------------
// Ids, the resource limits and the priority.
// ---------------------------------------------------------------------------

unsigned int komira_libc_geteuid(void) { return (unsigned int)geteuid(); }

unsigned int komira_libc_getegid(void) { return (unsigned int)getegid(); }

// The real, effective and saved user id, all three `uid`, of the calling
// thread only (setresuid(2); glibc's setuid(3) changes every thread).
int komira_libc_setuid(unsigned int uid) {
#if defined(__linux__)
    return syscall(SYS_setresuid, uid, uid, uid) == 0 ? 0 : errno;
#else
    (void)uid;
    return ENOSYS;
#endif
}

// The real, effective and saved group id, all three `gid`, of the calling
// thread only, as komira_libc_setuid.
int komira_libc_setgid(unsigned int gid) {
#if defined(__linux__)
    return syscall(SYS_setresgid, gid, gid, gid) == 0 ? 0 : errno;
#else
    (void)gid;
    return ENOSYS;
#endif
}

// The supplementary groups of the calling thread: the `count` ids at `gids`
// (none when 0).
int komira_libc_setgroups(const unsigned int *gids, long long count) {
    if (count < 0) {
        return EINVAL;
    }
#if defined(__linux__)
    return syscall(SYS_setgroups, (size_t)count, gids) == 0 ? 0 : errno;
#else
    (void)gids;
    return ENOSYS;
#endif
}

// The kinds of `Resource` in process_calls.mojo.
#define KOMIRA_RLIMIT_FILE_SIZE 1
#define KOMIRA_RLIMIT_PROCESSES 2
#define KOMIRA_RLIMIT_OPEN_FILES 3

// setrlimit(2) of the resource `kind` to the soft limit `soft` and the hard
// limit `hard`.
int komira_libc_setrlimit(int kind, unsigned long long soft,
                          unsigned long long hard) {
    int resource;
    if (kind == KOMIRA_RLIMIT_FILE_SIZE) {
        resource = RLIMIT_FSIZE;
    } else if (kind == KOMIRA_RLIMIT_PROCESSES) {
        resource = RLIMIT_NPROC;
    } else if (kind == KOMIRA_RLIMIT_OPEN_FILES) {
        resource = RLIMIT_NOFILE;
    } else {
        return EINVAL;
    }
    struct rlimit limit;
    limit.rlim_cur = (rlim_t)soft;
    limit.rlim_max = (rlim_t)hard;
    return setrlimit(resource, &limit) == 0 ? 0 : errno;
}

// The nice value of the calling thread (getpriority(2) of PRIO_PROCESS, 0)
// into `*out`. The system call answers 20 - nice (1 to 40), so no answer is
// both a value and the error -1.
int komira_libc_getpriority(long long *out) {
#if defined(__linux__)
    long rc = syscall(SYS_getpriority, PRIO_PROCESS, 0);
    if (rc == -1) {
        return errno;
    }
    *out = 20 - rc;
    return 0;
#else
    (void)out;
    return ENOSYS;
#endif
}

// setpriority(2) of PRIO_PROCESS, 0: the nice value of the calling thread.
// Only a privileged caller may lower it.
int komira_libc_setpriority(int nice) {
#if defined(__linux__)
    return syscall(SYS_setpriority, PRIO_PROCESS, 0, nice) == 0 ? 0 : errno;
#else
    (void)nice;
    return ENOSYS;
#endif
}

// ---------------------------------------------------------------------------
// Signals and exec.
// ---------------------------------------------------------------------------

// The kinds of `Signal` in process_calls.mojo.
#define KOMIRA_SIGNAL_KILL 1
#define KOMIRA_SIGNAL_TERM 2

// kill(2) of the process `pid`, or of the process group it leads when
// `group`, with the signal `kind`. Refused (EINVAL) before any call: a pid
// below 1, since kill(2) reads 0 and -1 as "my group" and "every process";
// and a group below 2, since the group 1 would be sent as kill(-1), every
// process.
int komira_libc_kill(int pid, int kind, int group) {
    if (pid < 1 || (group && pid < 2)) {
        return EINVAL;
    }
    int sig;
    if (kind == KOMIRA_SIGNAL_KILL) {
        sig = SIGKILL;
    } else if (kind == KOMIRA_SIGNAL_TERM) {
        sig = SIGTERM;
    } else {
        return EINVAL;
    }
    return kill(group ? -pid : pid, sig) == 0 ? 0 : errno;
}

// execv(3) of the program `path` with the `argc` arguments packed in the
// `packed_len` bytes at `packed`, each ended by a NUL. Returns only when
// the exec failed, with its errno; EINVAL when there is no argument (a
// program reads its name from the first) or the packed arguments are not
// `argc` NUL-ended strings.
int komira_libc_execv(const char *path, const char *packed,
                      long long packed_len, long long argc) {
    if (argc < 1 || packed_len < 0) {
        return EINVAL;
    }
    char **argv = calloc((size_t)argc + 1, sizeof(char *));
    if (argv == NULL) {
        return ENOMEM;
    }
    long long at = 0;
    for (long long i = 0; i < argc; i++) {
        size_t n = strnlen(packed + at, (size_t)(packed_len - at));
        if (at + (long long)n >= packed_len) {
            free(argv);
            return EINVAL;
        }
        argv[i] = (char *)(packed + at);
        at += (long long)n + 1;
    }
    argv[argc] = NULL;
    execv(path, argv);
    int e = errno;
    free(argv);
    return e;
}

// ---------------------------------------------------------------------------
// XFS project quota.
// ---------------------------------------------------------------------------

// FS_IOC_FSGETXATTR of the directory open as `fd` into `out2`: {its project
// id, 1 when files created below it take that id (FS_XFLAG_PROJINHERIT)}.
int komira_libc_fsx_get(int fd, long long *out2) {
#if defined(__linux__)
    struct fsxattr attr;
    memset(&attr, 0, sizeof attr);
    if (ioctl(fd, FS_IOC_FSGETXATTR, &attr) != 0) {
        return errno;
    }
    out2[0] = (long long)attr.fsx_projid;
    out2[1] = (attr.fsx_xflags & FS_XFLAG_PROJINHERIT) != 0;
    return 0;
#else
    (void)fd;
    (void)out2;
    return ENOSYS;
#endif
}

// The project id of the directory open as `fd` to `project`, and whether
// files created below it take it (FS_XFLAG_PROJINHERIT): FS_IOC_FSGETXATTR,
// then FS_IOC_FSSETXATTR with those two changed and every other field as
// read.
int komira_libc_fsx_set(int fd, unsigned int project, int inherit) {
#if defined(__linux__)
    struct fsxattr attr;
    memset(&attr, 0, sizeof attr);
    if (ioctl(fd, FS_IOC_FSGETXATTR, &attr) != 0) {
        return errno;
    }
    attr.fsx_projid = project;
    if (inherit) {
        attr.fsx_xflags |= FS_XFLAG_PROJINHERIT;
    } else {
        attr.fsx_xflags &= ~(unsigned int)FS_XFLAG_PROJINHERIT;
    }
    return ioctl(fd, FS_IOC_FSSETXATTR, &attr) == 0 ? 0 : errno;
#else
    (void)fd;
    (void)project;
    (void)inherit;
    return ENOSYS;
#endif
}

#if defined(__linux__)
// The first argument of quotactl for an XFS command on project quota.
#define KOMIRA_PROJECT_QCMD(cmd) QCMD((cmd), XQM_PRJQUOTA)
#endif

// Q_XGETQSTAT of the file system on the block device `device` into `out2`:
// {1 when project quota is counted, 1 when it is enforced}.
int komira_libc_xfs_quota_state(const char *device, long long *out2) {
#if defined(__linux__)
    struct fs_quota_stat stat;
    memset(&stat, 0, sizeof stat);
    if (syscall(SYS_quotactl, KOMIRA_PROJECT_QCMD(Q_XGETQSTAT), device, 0,
                &stat) != 0) {
        return errno;
    }
    out2[0] = (stat.qs_flags & FS_QUOTA_PDQ_ACCT) != 0;
    out2[1] = (stat.qs_flags & FS_QUOTA_PDQ_ENFD) != 0;
    return 0;
#else
    (void)device;
    (void)out2;
    return ENOSYS;
#endif
}

// Q_XGETQUOTA of the project `project` on the block device `device` into
// `out4`: {blocks used, inodes used, block hard limit, inode hard limit},
// blocks of 512 bytes, 0 for no limit.
int komira_libc_xfs_get_quota(const char *device, unsigned int project,
                              long long *out4) {
#if defined(__linux__)
    struct fs_disk_quota quota;
    memset(&quota, 0, sizeof quota);
    if (syscall(SYS_quotactl, KOMIRA_PROJECT_QCMD(Q_XGETQUOTA), device,
                (int)project, &quota) != 0) {
        return errno;
    }
    out4[0] = (long long)quota.d_bcount;
    out4[1] = (long long)quota.d_icount;
    out4[2] = (long long)quota.d_blk_hardlimit;
    out4[3] = (long long)quota.d_ino_hardlimit;
    return 0;
#else
    (void)device;
    (void)project;
    (void)out4;
    return ENOSYS;
#endif
}

// Q_XSETQLIM: the hard limits of the project `project` on the block device
// `device`, `blocks` blocks of 512 bytes and `inodes` inodes; 0 is no limit.
// The kernel reads only the fields d_fieldmask names.
int komira_libc_xfs_set_limits(const char *device, unsigned int project,
                               unsigned long long blocks,
                               unsigned long long inodes) {
#if defined(__linux__)
    struct fs_disk_quota wanted;
    memset(&wanted, 0, sizeof wanted);
    wanted.d_version = FS_DQUOT_VERSION;
    wanted.d_flags = FS_PROJ_QUOTA;
    wanted.d_fieldmask = FS_DQ_BHARD | FS_DQ_IHARD;
    wanted.d_id = project;
    wanted.d_blk_hardlimit = blocks;
    wanted.d_ino_hardlimit = inodes;
    return syscall(SYS_quotactl, KOMIRA_PROJECT_QCMD(Q_XSETQLIM), device,
                   (int)project, &wanted) == 0
               ? 0
               : errno;
#else
    (void)device;
    (void)project;
    (void)blocks;
    (void)inodes;
    return ENOSYS;
#endif
}
