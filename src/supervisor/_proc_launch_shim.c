// =============================================================================
// _proc_launch_shim.c  --  spawn as a user, in a new session, on given
// descriptors; the identity of a process; the macOS responsibility disclaim.
// =============================================================================
//
// The C half of supervisor's launch.mojo and process_identity.mojo.
//
// komira_proc_launch forks, and the child makes only async-signal-safe calls
// (setsid, dup2, fcntl, setgroups, setresgid / setgid, setresuid / setuid,
// chdir, sigaction, sigprocmask, write, execve; on macOS posix_spawn with
// POSIX_SPAWN_SETEXEC) before the program replaces it. posix_spawn has no
// attribute for the user and groups, so a fork is the only way to drop them
// in the child alone. Every buffer the child reads (argv, envp, groups, the
// macOS attribute object) is made in the parent before the fork.
//
// How the child's failure reaches the parent: a close-on-exec pipe. A child
// that fails before its program runs writes its errno there and exits 127;
// the parent reads the errno, reaps the child and returns -errno. An exec
// that succeeds closes the pipe, and the parent reads end of file.
//
// FFI-BOUNDARY: every entry point takes scalars and byte buffers the Mojo
// caller owns and reads them during the call only; it keeps no pointer and
// returns no pointer. OUT parameters are caller-owned stack slots. What this
// file allocates (the argv and envp vectors) it frees before returning, on
// every path. The descriptors the caller passes stay the caller's: the child
// gets copies, and the caller closes its own.
// =============================================================================

#ifndef _GNU_SOURCE
#define _GNU_SOURCE  // setresuid, setresgid, pipe2
#endif
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <dlfcn.h>
#include <libproc.h>
#include <spawn.h>
#include <sys/proc_info.h>
#endif

extern char **environ;

// The launch flags: this file's ABI with proc_ffi.mojo (LAUNCH_* there), not
// platform constants. They extend the spawn flags of _proc_shim.c (1 and 2
// mean the same here).
#define KOMIRA_LAUNCH_OWN_PGROUP 1
#define KOMIRA_LAUNCH_DEFAULT_SIGNALS 2
#define KOMIRA_LAUNCH_NEW_SESSION 4
#define KOMIRA_LAUNCH_DISCLAIM 8
#define KOMIRA_LAUNCH_IDS 16

// A NULL-terminated vector pointing into a blob of `count` NUL-terminated
// strings laid end to end (the shape build_cstr_blob makes). malloc'd; NULL
// on OOM.
static char **_launch_split(const char *blob, int count) {
    char **vec = (char **)malloc((size_t)(count + 1) * sizeof(char *));
    if (vec == NULL) return NULL;
    const char *p = blob;
    for (int i = 0; i < count; i++) {
        vec[i] = (char *)p;
        p += strlen(p) + 1;
    }
    vec[count] = NULL;
    return vec;
}

#if defined(__APPLE__)
// FFI-BOUNDARY: two functions libSystem exports and Apple's public headers do
// not declare, looked up at run time so that the library links against any
// SDK. `setdisclaim` writes into the attribute object the caller made with
// posix_spawnattr_init and frees with posix_spawnattr_destroy; the pid query
// takes and returns a number. Neither keeps a pointer.
typedef int (*komira_setdisclaim_fn)(posix_spawnattr_t *, int);
typedef pid_t (*komira_responsible_fn)(pid_t);
#endif

// The child's half: never returns. Writes errno to `report` and exits 127 on
// the first step that fails.
static void _launch_child(int report, const char *path, char *const *argv,
                          char *const *envp, const char *cwd, int has_cwd,
                          int flags, int stdin_fd, int stdout_fd,
                          int stderr_fd, uint32_t uid, uint32_t gid,
                          const uint32_t *groups, int ngroups,
                          const sigset_t *parent_mask, void *attr) {
    int err = 0;
    if (flags & KOMIRA_LAUNCH_NEW_SESSION) {
        if (setsid() < 0) goto fail;
    } else if (flags & KOMIRA_LAUNCH_OWN_PGROUP) {
        if (setpgid(0, 0) != 0) goto fail;
    }
    // Each descriptor is first copied above 2 (close-on-exec), so a source
    // that is itself 0, 1 or 2 is not overwritten by an earlier dup2 before
    // it is read; the copies vanish at the exec.
    {
        int src[3] = {stdin_fd, stdout_fd, stderr_fd};
        int lifted[3];
        for (int i = 0; i < 3; i++) {
            lifted[i] = fcntl(src[i], F_DUPFD_CLOEXEC, 3);
            if (lifted[i] < 0) goto fail;
        }
        for (int i = 0; i < 3; i++) {
            if (dup2(lifted[i], i) < 0) goto fail;
        }
    }
    // The ids, in the order in which each call is still allowed: the groups,
    // then the gid, then the uid (real, effective and saved).
    if (flags & KOMIRA_LAUNCH_IDS) {
#if defined(__APPLE__)
        if (setgroups(ngroups, (const gid_t *)groups) != 0) goto fail;
        if (setgid((gid_t)gid) != 0) goto fail;
        if (setuid((uid_t)uid) != 0) goto fail;
#else
        if (setgroups((size_t)ngroups, (const gid_t *)groups) != 0) goto fail;
        if (setresgid((gid_t)gid, (gid_t)gid, (gid_t)gid) != 0) goto fail;
        if (setresuid((uid_t)uid, (uid_t)uid, (uid_t)uid) != 0) goto fail;
#endif
    }
    // After the drop, so the directory is entered as the new user.
    if (has_cwd && chdir(cwd) != 0) goto fail;
    if (flags & KOMIRA_LAUNCH_DEFAULT_SIGNALS) {
        struct sigaction dfl;
        memset(&dfl, 0, sizeof(dfl));
        dfl.sa_handler = SIG_DFL;
        for (int s = 1; s < NSIG; s++) (void)sigaction(s, &dfl, NULL);
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);
    } else {
        // This process's handlers stay installed until the exec resets the
        // caught ones, so a signal pending here may run one of them in the
        // child first: the package's own (the stop latch) only sets a flag.
        sigprocmask(SIG_SETMASK, parent_mask, NULL);
    }
#if defined(__APPLE__)
    if (attr != NULL) {
        pid_t ignored = 0;
        // With POSIX_SPAWN_SETEXEC this returns only on failure.
        err = posix_spawn(&ignored, path, NULL, (posix_spawnattr_t *)attr,
                          argv, envp);
        goto report_err;
    }
#else
    (void)attr;
#endif
    execve(path, argv, envp);
fail:
    err = errno;
#if defined(__APPLE__)
report_err:
#endif
    {
        ssize_t w;
        do {
            w = write(report, &err, sizeof(err));
        } while (w < 0 && errno == EINTR);
    }
    _exit(127);
}

// -----------------------------------------------------------------------------
// komira_proc_launch
//   Start `path` (used as given: no PATH search) with argv from `argv_blob`
//   (`argc` entries, argv[0] first) and envp from `env_blob` (`envc` entries;
//   envc <= 0 inherits environ), its fd 0, 1 and 2 copies of `stdin_fd`,
//   `stdout_fd` and `stderr_fd`. `flags` (KOMIRA_LAUNCH_*):
//     OWN_PGROUP      setpgid(0, 0) in the child (ignored with NEW_SESSION,
//                     whose child leads its group already)
//     DEFAULT_SIGNALS every signal at SIG_DFL, none blocked
//     NEW_SESSION     setsid(): the child leads a new session and group
//     DISCLAIM        macOS: the program runs with its TCC responsibility
//                     disclaimed; elsewhere refused with -ENOTSUP
//     IDS             setgroups(groups), then gid, then uid
//   A `cwd` (has_cwd) is entered after the ids are taken.
//   Returns 0 and writes *out_pid, or -errno with no child left behind.
// -----------------------------------------------------------------------------
int komira_proc_launch(const char *path,
                       const char *argv_blob, int argc,
                       const char *env_blob, int envc,
                       const char *cwd, int has_cwd,
                       int flags,
                       int stdin_fd, int stdout_fd, int stderr_fd,
                       uint32_t uid, uint32_t gid,
                       const uint32_t *groups, int ngroups,
                       int *out_pid) {
    if (stdin_fd < 0 || stdout_fd < 0 || stderr_fd < 0) return -EBADF;
    if (ngroups < 0) return -EINVAL;
    void *attr = NULL;
#if defined(__APPLE__)
    posix_spawnattr_t attr_obj;
    if (flags & KOMIRA_LAUNCH_DISCLAIM) {
        komira_setdisclaim_fn setdisclaim = (komira_setdisclaim_fn)dlsym(
            RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
        if (setdisclaim == NULL) return -ENOTSUP;
        int rc = posix_spawnattr_init(&attr_obj);
        if (rc != 0) return -rc;
        rc = posix_spawnattr_setflags(&attr_obj, POSIX_SPAWN_SETEXEC);
        if (rc == 0) rc = setdisclaim(&attr_obj, 1);
        if (rc != 0) {
            posix_spawnattr_destroy(&attr_obj);
            return -rc;
        }
        attr = &attr_obj;
    }
#else
    if (flags & KOMIRA_LAUNCH_DISCLAIM) return -ENOTSUP;
#endif
    int rc = 0;
    char **argv = _launch_split(argv_blob, argc);
    char **envp = NULL;
    if (argv == NULL) {
        rc = -ENOMEM;
        goto out_attr;
    }
    if (env_blob != NULL && envc > 0) {
        envp = _launch_split(env_blob, envc);
        if (envp == NULL) {
            rc = -ENOMEM;
            goto out_vec;
        }
    }
    int report[2];
#ifdef __linux__
    if (pipe2(report, O_CLOEXEC) != 0) {
        rc = -errno;
        goto out_vec;
    }
#else
    if (pipe(report) != 0) {
        rc = -errno;
        goto out_vec;
    }
    if (fcntl(report[0], F_SETFD, FD_CLOEXEC) != 0 ||
        fcntl(report[1], F_SETFD, FD_CLOEXEC) != 0) {
        rc = -errno;
        close(report[0]);
        close(report[1]);
        goto out_vec;
    }
#endif
    // Both ends above 2: with fd 0, 1 or 2 closed in this process, pipe()
    // hands those numbers out, and the child's dup2 onto 0, 1 and 2 would
    // overwrite the report end.
    for (int i = 0; i < 2; i++) {
        if (report[i] > 2) continue;
        int moved = fcntl(report[i], F_DUPFD_CLOEXEC, 3);
        if (moved < 0) {
            rc = -errno;
            close(report[0]);
            close(report[1]);
            goto out_vec;
        }
        close(report[i]);
        report[i] = moved;
    }
    // Every signal blocked across the fork, so no handler of this process
    // runs in the child before the child has set its own mask. sigprocmask
    // sets the calling thread's mask on Linux and macOS (pthread_sigmask
    // would need libpthread on an older glibc).
    sigset_t all, saved;
    sigfillset(&all);
    sigprocmask(SIG_SETMASK, &all, &saved);
    pid_t pid = fork();
    if (pid == 0) {
        close(report[0]);
        _launch_child(report[1], path, (char *const *)argv,
                      envp != NULL ? (char *const *)envp : environ, cwd,
                      has_cwd, flags, stdin_fd, stdout_fd, stderr_fd, uid,
                      gid, groups, ngroups, &saved, attr);
    }
    int fork_errno = errno;
    sigprocmask(SIG_SETMASK, &saved, NULL);
    close(report[1]);
    if (pid < 0) {
        close(report[0]);
        rc = -fork_errno;
        goto out_vec;
    }
    int child_err = 0;
    ssize_t got;
    do {
        got = read(report[0], &child_err, sizeof(child_err));
    } while (got < 0 && errno == EINTR);
    close(report[0]);
    if (got == (ssize_t)sizeof(child_err)) {
        // The child failed before its program ran: collect it.
        int status;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
        }
        rc = -child_err;
        goto out_vec;
    }
    *out_pid = (int)pid;
out_vec:
    free(argv);
    free(envp);
out_attr:
#if defined(__APPLE__)
    if (attr != NULL) posix_spawnattr_destroy(&attr_obj);
#endif
    return rc;
}

// -----------------------------------------------------------------------------
// komira_proc_responsible_pid
//   macOS: the pid the system holds responsible for `pid` under TCC (the
//   process itself when its responsibility was disclaimed at spawn), or
//   -errno. Elsewhere -ENOTSUP.
// -----------------------------------------------------------------------------
int komira_proc_responsible_pid(int pid) {
#if defined(__APPLE__)
    if (pid <= 0) return -EINVAL;
    komira_responsible_fn query = (komira_responsible_fn)dlsym(
        RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    if (query == NULL) return -ENOTSUP;
    errno = 0;
    pid_t answer = query((pid_t)pid);
    if (answer <= 0) return errno != 0 ? -errno : -ESRCH;
    return (int)answer;
#else
    (void)pid;
    return -ENOTSUP;
#endif
}

// -----------------------------------------------------------------------------
// komira_proc_bsd_identity
//   macOS: the start time (microseconds since the Unix epoch) of `pid` from
//   proc_pidinfo(PROC_PIDTBSDINFO), with *out_zombie 1 for a zombie. Returns
//   0, or -ESRCH when there is no such process or the answer is short (macOS
//   gives none for a zombie). Elsewhere -ENOTSUP: Linux reads /proc in Mojo.
// -----------------------------------------------------------------------------
int komira_proc_bsd_identity(int pid, uint64_t *out_start, int *out_zombie) {
#if defined(__APPLE__)
    if (pid <= 0) return -ESRCH;
    struct proc_bsdinfo info;
    memset(&info, 0, sizeof(info));
    int wrote = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    if (wrote != (int)sizeof(info)) return -ESRCH;
    *out_start = (uint64_t)info.pbi_start_tvsec * 1000000ull +
                 (uint64_t)info.pbi_start_tvusec;
    *out_zombie = info.pbi_status == 5 ? 1 : 0;  // SZOMB of <sys/proc.h>
    return 0;
#else
    (void)pid; (void)out_start; (void)out_zombie;
    return -ENOTSUP;
#endif
}

// -----------------------------------------------------------------------------
// komira_proc_read_stat
//   Linux: read /proc/<pid>/stat into `buf` (at most `cap` bytes) with a read
//   loop to end of file: procfs reports a size of 0, so a read sized by
//   fstat would come back empty. Returns the byte count, or -errno (-ENOENT
//   when there is no such process, -ENOBUFS when the line is longer than
//   `cap`). Elsewhere -ENOTSUP.
// -----------------------------------------------------------------------------
long komira_proc_read_stat(int pid, uint8_t *buf, long cap) {
#if defined(__linux__)
    if (pid <= 0) return -ENOENT;
    char path[32];
    // "/proc/" + at most 10 digits + "/stat" + NUL fits in 32.
    int n = 0;
    const char *head = "/proc/";
    while (head[n] != 0) { path[n] = head[n]; n++; }
    char digits[12];
    int d = 0;
    unsigned int v = (unsigned int)pid;
    do { digits[d++] = (char)('0' + v % 10); v /= 10; } while (v != 0);
    while (d > 0) path[n++] = digits[--d];
    const char *tail = "/stat";
    for (int i = 0; tail[i] != 0; i++) path[n++] = tail[i];
    path[n] = 0;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -errno;
    long got = 0;
    for (;;) {
        if (got == cap) {
            uint8_t extra;
            ssize_t more = read(fd, &extra, 1);
            close(fd);
            return more == 0 ? got : -ENOBUFS;
        }
        ssize_t r = read(fd, buf + got, (size_t)(cap - got));
        if (r < 0) {
            if (errno == EINTR) continue;
            int e = errno;
            close(fd);
            return -e;
        }
        if (r == 0) break;
        got += r;
    }
    close(fd);
    return got;
#else
    (void)pid; (void)buf; (void)cap;
    return -ENOTSUP;
#endif
}

// -----------------------------------------------------------------------------
// komira_proc_pipe / komira_proc_fd_is_open
//   A pipe, both ends close-on-exec, its read and write ends written to two
//   caller slots (0, or -errno with nothing open); and whether `fd` names an
//   open descriptor (1 or 0, by fcntl(F_GETFD), so the platform's constant
//   stays in C). Callers hand descriptors to komira_proc_launch with these.
// -----------------------------------------------------------------------------
int komira_proc_pipe(int *out_read, int *out_write) {
    int fds[2];
#ifdef __linux__
    if (pipe2(fds, O_CLOEXEC) != 0) return -errno;
#else
    if (pipe(fds) != 0) return -errno;
    if (fcntl(fds[0], F_SETFD, FD_CLOEXEC) != 0 ||
        fcntl(fds[1], F_SETFD, FD_CLOEXEC) != 0) {
        int e = errno;
        close(fds[0]);
        close(fds[1]);
        return -e;
    }
#endif
    *out_read = fds[0];
    *out_write = fds[1];
    return 0;
}

int komira_proc_fd_is_open(int fd) {
    return fcntl(fd, F_GETFD) >= 0 ? 1 : 0;
}
