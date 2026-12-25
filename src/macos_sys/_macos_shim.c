// =============================================================================
// _macos_shim.c  --  the Darwin calls of macos_sys.
// =============================================================================
//
// The C half of the package, which owns every call into Darwin it makes: the
// process table (libproc's proc_listallpids, proc_pidinfo, proc_pid_rusage),
// the Mach clock ratio and host counters (mach_timebase_info,
// host_statistics, host_statistics64, vm_page_size), sysctlbyname, the audit
// session (getaudit_addr, setaudit_addr, auditon), the Seatbelt profile
// (sandbox_init_with_parameters), the mount table and its unmount
// (getfsstat, unmount), F_BARRIERFSYNC, the user flags of a file (fstatat,
// fstat, setattrlistat, fchflags), access control lists (acl_set_link_np,
// acl_get_fd_np) and APFS clones (clonefileat, fclonefileat).
//
// Why a C shim: the structs these calls fill (proc_bsdshortinfo,
// rusage_info_v2, vm_statistics64, auditinfo_addr, statfs, attrlist) and
// their flavor and flag numbers are Darwin's (rule M8); a failed call's
// errno is read right after it here. Mojo sees fixed-arity functions over
// fixed-width integers, byte buffers and arrays of int64_t slots.
//
// Conventions:
//   - Every function returns 0 (or a count) on success and -errno on
//     failure, errno read right after the failing call. A Mach call that
//     fails answers its kern_return_t, which is positive. Two functions
//     have one more answer, said where they are: MACOS_SYS_SHORT (1) for a
//     proc_pidinfo answer shorter than its struct, and 1 + the length of
//     the library's message for a profile the sandbox refuses.
//   - Every pointer is the caller's: a NUL-terminated string, a byte buffer
//     of the length given, or an array of int64_t slots of the count the
//     function names. Each is read or written during the call only, and
//     nothing is kept. The only memory allocated here is a list the
//     kernel's answer is read into, freed before the function returns, and
//     the ACL and sandbox message the libraries make, freed once each as
//     the libraries say. The host's name port a Mach call takes
//     (mach_host_self) is released after the call.
//
// The calls are Darwin's. On any other system every function answers
// -ENOSYS, so the package builds there and its callers get a refusal that
// names the call.
// =============================================================================

#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#endif

#include <errno.h>
#include <stdint.h>

// The answer of a proc_pidinfo that wrote fewer bytes than its struct.
#define MACOS_SYS_SHORT 1

// The user flags the Mojo side names, as bits of its `FileFlags`.
#define MACOS_SYS_FLAG_IMMUTABLE 1
#define MACOS_SYS_FLAG_APPEND 2
#define MACOS_SYS_FLAGS_KNOWN (MACOS_SYS_FLAG_IMMUTABLE | MACOS_SYS_FLAG_APPEND)

// The most strings (keys and values together) a profile's parameters hold;
// `_SANDBOX_MAX_PARAMS` of sandbox.mojo is the same number.
#define MACOS_SYS_SANDBOX_MAX 64

#if defined(__APPLE__)

#include <bsm/audit.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/acl.h>
#include <sys/attr.h>
#include <sys/clonefile.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/proc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

// FFI-BOUNDARY: `sandbox_init_with_parameters` reads the profile text and a
// NULL-ended array of parameter strings, all owned by the caller and kept by
// nobody after it returns; on a failure it stores in `errorbuf` a string the
// library allocated, which is freed once with `sandbox_free_error`. It is
// exported by libsystem_sandbox (part of libSystem) but is not in a public
// header; this is the signature Seatbelt's own tools use.
int sandbox_init_with_parameters(const char *profile, uint64_t flags,
                                 const char *const parameters[],
                                 char **errorbuf);
void sandbox_free_error(char *errorbuf);

// Copies the NUL-terminated `text` into `out` (`cap` bytes), cut to fit,
// always NUL-terminated when `cap` > 0.
static void copy_text(uint8_t *out, int64_t cap, const char *text) {
    if (cap <= 0) return;
    size_t n = strnlen(text, (size_t)cap - 1);
    memcpy(out, text, n);
    out[n] = 0;
}

// The pid count proc_listallpids gives for a null buffer.
int64_t komira_macos_sys_pid_count(void) {
    int n = proc_listallpids(NULL, 0);
    if (n < 0) return -errno;
    return (int64_t)n;
}

// Fills `out` (`room` pids) with every process's pid; answers the count.
int64_t komira_macos_sys_list_pids(int32_t *out, int64_t room) {
    if (room < 0 || room > INT32_MAX / (int64_t)sizeof(pid_t)) return -EINVAL;
    int n = proc_listallpids(out, (int)(room * (int64_t)sizeof(pid_t)));
    if (n < 0) return -errno;
    return (int64_t)n;
}

// proc_pidinfo of `pid` for `flavor` into `info` (`size` bytes): 0 for a
// whole answer, MACOS_SYS_SHORT for a short one, -errno for none.
static int32_t pid_info(int32_t pid, int flavor, void *info, int size) {
    int wrote = proc_pidinfo(pid, flavor, 0, info, size);
    if (wrote == size) return 0;
    if (wrote > 0) return MACOS_SYS_SHORT;
    return errno != 0 ? -errno : -ESRCH;
}

// The short BSD info of `pid` (PROC_PIDT_SHORTBSDINFO), which the kernel
// gives for any process: out4 = [pid, uid, ruid, zombie (1 or 0)], and its
// command name into `name` (`cap` bytes, NUL-terminated).
int32_t komira_macos_sys_short_info(int32_t pid, int64_t *out4, uint8_t *name,
                                    int64_t cap) {
    struct proc_bsdshortinfo info;
    memset(&info, 0, sizeof info);
    errno = 0;
    int32_t rc = pid_info(pid, PROC_PIDT_SHORTBSDINFO, &info, (int)sizeof info);
    if (rc != 0) return rc;
    out4[0] = (int64_t)info.pbsi_pid;
    out4[1] = (int64_t)info.pbsi_uid;
    out4[2] = (int64_t)info.pbsi_ruid;
    out4[3] = info.pbsi_status == SZOMB ? 1 : 0;
    char comm[MAXCOMLEN + 1];
    memcpy(comm, info.pbsi_comm, MAXCOMLEN);
    comm[MAXCOMLEN] = 0;
    copy_text(name, cap, comm);
    return 0;
}

// When `pid` started (PROC_PIDTBSDINFO): out3 = [pbi_start_tvsec,
// pbi_start_tvusec, zombie (1 or 0)].
int32_t komira_macos_sys_start_time(int32_t pid, int64_t *out3) {
    struct proc_bsdinfo info;
    memset(&info, 0, sizeof info);
    errno = 0;
    int32_t rc = pid_info(pid, PROC_PIDTBSDINFO, &info, (int)sizeof info);
    if (rc != 0) return rc;
    out3[0] = (int64_t)info.pbi_start_tvsec;
    out3[1] = (int64_t)info.pbi_start_tvusec;
    out3[2] = info.pbi_status == SZOMB ? 1 : 0;
    return 0;
}

// proc_pid_rusage(RUSAGE_INFO_V2) of `pid`: out6 = [user, system, child
// user, child system] in ticks of the Mach clock, then [resident, physical
// footprint] in bytes.
int32_t komira_macos_sys_rusage(int32_t pid, int64_t *out6) {
    struct rusage_info_v2 info;
    memset(&info, 0, sizeof info);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&info) != 0)
        return -errno;
    out6[0] = (int64_t)info.ri_user_time;
    out6[1] = (int64_t)info.ri_system_time;
    out6[2] = (int64_t)info.ri_child_user_time;
    out6[3] = (int64_t)info.ri_child_system_time;
    out6[4] = (int64_t)info.ri_resident_size;
    out6[5] = (int64_t)info.ri_phys_footprint;
    return 0;
}

// The count of descriptors `pid` holds open (PROC_PIDLISTFDS). The list is
// asked for twice, its room and then its entries, into a list allocated
// here and freed before the return.
int64_t komira_macos_sys_open_files(int32_t pid) {
    errno = 0;
    int room = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (room <= 0) return errno != 0 ? -errno : -ESRCH;
    int entries = room / (int)sizeof(struct proc_fdinfo) + 1;
    struct proc_fdinfo *fds = calloc((size_t)entries, sizeof *fds);
    if (fds == NULL) return -ENOMEM;
    errno = 0;
    int wrote = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds,
                             entries * (int)sizeof *fds);
    int failure = errno;
    free(fds);
    if (wrote <= 0) return failure != 0 ? -failure : -ESRCH;
    return (int64_t)(wrote / (int)sizeof(struct proc_fdinfo));
}

// The Mach clock's ratio: out2 = [numerator, denominator].
int32_t komira_macos_sys_timebase(int64_t *out2) {
    mach_timebase_info_data_t info = {0, 0};
    kern_return_t kr = mach_timebase_info(&info);
    if (kr != KERN_SUCCESS) return (int32_t)kr;
    out2[0] = (int64_t)info.numer;
    out2[1] = (int64_t)info.denom;
    return 0;
}

// The host's CPU ticks summed over its CPUs (HOST_CPU_LOAD_INFO): out4 =
// [user, system, idle, nice].
int32_t komira_macos_sys_cpu_load(int64_t *out4) {
    host_cpu_load_info_data_t info;
    memset(&info, 0, sizeof info);
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t kr = host_statistics(host, HOST_CPU_LOAD_INFO,
                                       (host_info_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (kr != KERN_SUCCESS) return (int32_t)kr;
    out4[0] = (int64_t)info.cpu_ticks[CPU_STATE_USER];
    out4[1] = (int64_t)info.cpu_ticks[CPU_STATE_SYSTEM];
    out4[2] = (int64_t)info.cpu_ticks[CPU_STATE_IDLE];
    out4[3] = (int64_t)info.cpu_ticks[CPU_STATE_NICE];
    return 0;
}

// The host's VM statistics (HOST_VM_INFO64), the pages its non-file memory
// is counted from: out4 = [internal, purgeable, wired, compressed].
int32_t komira_macos_sys_vm_pages(int64_t *out4) {
    vm_statistics64_data_t info;
    memset(&info, 0, sizeof info);
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t kr = host_statistics64(host, HOST_VM_INFO64,
                                         (host_info64_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (kr != KERN_SUCCESS) return (int32_t)kr;
    out4[0] = (int64_t)info.internal_page_count;
    out4[1] = (int64_t)info.purgeable_count;
    out4[2] = (int64_t)info.wire_count;
    out4[3] = (int64_t)info.compressor_page_count;
    return 0;
}

// The bytes of a page of the VM statistics.
int64_t komira_macos_sys_page_bytes(void) { return (int64_t)vm_page_size; }

// The integer sysctl `name` (4 or 8 bytes) into out1[0]; -EINVAL for a value
// of any other size, -ENOMEM for one larger than 8 bytes.
int32_t komira_macos_sys_sysctl_int(const char *name, int64_t *out1) {
    unsigned char bytes[8];
    memset(bytes, 0, sizeof bytes);
    size_t size = sizeof bytes;
    if (sysctlbyname(name, bytes, &size, NULL, 0) != 0) return -errno;
    if (size == sizeof(int32_t)) {
        int32_t v;
        memcpy(&v, bytes, sizeof v);
        out1[0] = (int64_t)v;
        return 0;
    }
    if (size == sizeof(int64_t)) {
        int64_t v;
        memcpy(&v, bytes, sizeof v);
        out1[0] = v;
        return 0;
    }
    return -EINVAL;
}

// FFI-BOUNDARY: each audit call reads or writes the one struct it is given,
// a local here, and keeps no pointer to it after it returns.

// Opens a new audit session for this process with audit user `auid` (the
// kernel picks the session id); out1[0] = the new session's id.
int32_t komira_macos_sys_audit_new_session(uint32_t auid, int64_t *out1) {
    auditinfo_addr_t info;
    memset(&info, 0, sizeof info);
    if (getaudit_addr(&info, (int)sizeof info) != 0) return -errno;
    info.ai_asid = AU_ASSIGN_ASID;
    info.ai_auid = auid;
    if (setaudit_addr(&info, (int)sizeof info) != 0) return -errno;
    if (getaudit_addr(&info, (int)sizeof info) != 0) return -errno;
    out1[0] = (int64_t)info.ai_asid;
    return 0;
}

// The audit session of process `pid` (auditon A_GETPINFO_ADDR): out1[0].
int32_t komira_macos_sys_audit_session_of(int32_t pid, int64_t *out1) {
    auditpinfo_addr_t info;
    memset(&info, 0, sizeof info);
    info.ap_pid = pid;
    // auditon is marked deprecated since macOS 11, and is still the only
    // call that reads another process's audit session.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    int rc = auditon(A_GETPINFO_ADDR, &info, (int)sizeof info);
#pragma clang diagnostic pop
    if (rc != 0) return -errno;
    out1[0] = (int64_t)info.ap_asid;
    return 0;
}

// Applies the profile `profile` with `count` parameter strings, packed in
// `params` (`params_len` bytes, each string NUL-terminated), to this process
// and every process it starts. 0 when applied; -E2BIG for more than
// MACOS_SYS_SANDBOX_MAX strings, -EINVAL when `params` does not hold exactly
// `count` strings; when the library refuses the profile, its message goes to
// `msg` (`cap` bytes) and the answer is 1 + its length.
int64_t komira_macos_sys_sandbox_apply(const char *profile,
                                       const uint8_t *params,
                                       int64_t params_len, int32_t count,
                                       uint8_t *msg, int64_t cap) {
    if (count < 0 || count > MACOS_SYS_SANDBOX_MAX) return -E2BIG;
    const char *list[MACOS_SYS_SANDBOX_MAX + 1];
    int64_t at = 0;
    for (int32_t i = 0; i < count; i++) {
        if (at >= params_len) return -EINVAL;
        list[i] = (const char *)params + at;
        const uint8_t *end = memchr(params + at, 0, (size_t)(params_len - at));
        if (end == NULL) return -EINVAL;
        at = (int64_t)(end - params) + 1;
    }
    if (at != params_len) return -EINVAL;
    list[count] = NULL;
    char *error = NULL;
    int rc = sandbox_init_with_parameters(profile, 0, list, &error);
    if (rc == 0) return 0;
    char text[64];
    const char *why = error;
    if (why == NULL) {
        snprintf(text, sizeof text, "sandbox_init_with_parameters returned %d",
                 rc);
        why = text;
    }
    copy_text(msg, cap, why);
    if (error != NULL) sandbox_free_error(error);
    int64_t n = cap > 0 ? (int64_t)strlen((const char *)msg) : 0;
    return 1 + n;
}

// The count of filesystems mounted now (getfsstat with no buffer).
int64_t komira_macos_sys_mount_count(void) {
    int n = getfsstat(NULL, 0, MNT_NOWAIT);
    if (n < 0) return -errno;
    return (int64_t)n;
}

// The mount points of every filesystem mounted now (f_mntonname), each
// NUL-terminated, one after another into `out` (`cap` bytes); answers their
// count. The table is read into `room` entries allocated here and freed
// before the return: -EAGAIN when it filled them (a filesystem mounted since
// the count; the caller may read it again), -ERANGE when the names do not
// fit `cap`.
int64_t komira_macos_sys_mount_points(uint8_t *out, int64_t cap,
                                      int64_t room) {
    if (room <= 0 || room > INT32_MAX / (int64_t)sizeof(struct statfs))
        return -EINVAL;
    struct statfs *table = calloc((size_t)room, sizeof *table);
    if (table == NULL) return -ENOMEM;
    int filled = getfsstat(table, (int)(room * (int64_t)sizeof *table),
                           MNT_NOWAIT);
    if (filled < 0) {
        int failure = errno;
        free(table);
        return -failure;
    }
    if ((int64_t)filled >= room) {
        free(table);
        return -EAGAIN;
    }
    int64_t at = 0;
    for (int i = 0; i < filled; i++) {
        size_t n = strnlen(table[i].f_mntonname, sizeof table[i].f_mntonname);
        if (at + (int64_t)n + 1 > cap) {
            free(table);
            return -ERANGE;
        }
        memcpy(out + at, table[i].f_mntonname, n);
        out[at + (int64_t)n] = 0;
        at += (int64_t)n + 1;
    }
    free(table);
    return (int64_t)filled;
}

// Unmounts the filesystem mounted at `path`, forced (MNT_FORCE), and refused
// if `path` ends in a link (MNT_NOFOLLOW).
int32_t komira_macos_sys_unmount_forced(const char *path) {
    if (unmount(path, MNT_FORCE | MNT_NOFOLLOW) != 0) return -errno;
    return 0;
}

// Syncs `fd` with F_BARRIERFSYNC and returns 0; a file system that refuses
// it (ENOTSUP, ENOTTY) gets the full sync of F_FULLFSYNC, and 1 says so.
int32_t komira_macos_sys_barrier_fsync(int32_t fd) {
    if (fcntl(fd, F_BARRIERFSYNC) != -1) return 0;
    if (errno != ENOTSUP && errno != ENOTTY) return -errno;
    if (fcntl(fd, F_FULLFSYNC) == -1) return -errno;
    return 1;
}

// The platform's user flags of the Mojo side's bits, and back.
static uint32_t user_flags_of(int32_t bits) {
    uint32_t flags = 0;
    if (bits & MACOS_SYS_FLAG_IMMUTABLE) flags |= UF_IMMUTABLE;
    if (bits & MACOS_SYS_FLAG_APPEND) flags |= UF_APPEND;
    return flags;
}

static int64_t bits_of(uint32_t flags) {
    int64_t bits = 0;
    if (flags & UF_IMMUTABLE) bits |= MACOS_SYS_FLAG_IMMUTABLE;
    if (flags & UF_APPEND) bits |= MACOS_SYS_FLAG_APPEND;
    return bits;
}

// The named user flags of `name` in `dirfd`, not following a link at its
// end: out1[0] = their bits.
int32_t komira_macos_sys_flags_at(int32_t dirfd, const char *name,
                                  int64_t *out1) {
    struct stat st;
    if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return -errno;
    out1[0] = bits_of(st.st_flags);
    return 0;
}

// Sets the flags `set` and clears the flags `clear` of `name` in `dirfd`,
// keeping every other flag, without following a link at its end
// (setattrlistat with FSOPT_NOFOLLOW; Darwin has no chflagsat). Nothing is
// called when no flag would change.
int32_t komira_macos_sys_change_flags_at(int32_t dirfd, const char *name,
                                         int32_t set, int32_t clear) {
    if ((set | clear) & ~MACOS_SYS_FLAGS_KNOWN) return -EINVAL;
    struct stat st;
    if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return -errno;
    uint32_t value = (st.st_flags | user_flags_of(set)) & ~user_flags_of(clear);
    if (value == st.st_flags) return 0;
    struct attrlist list;
    memset(&list, 0, sizeof list);
    list.bitmapcount = ATTR_BIT_MAP_COUNT;
    list.commonattr = ATTR_CMN_FLAGS;
    if (setattrlistat(dirfd, name, &list, &value, sizeof value,
                      FSOPT_NOFOLLOW) != 0)
        return -errno;
    return 0;
}

// As komira_macos_sys_change_flags_at, for the open file `fd` (fchflags).
int32_t komira_macos_sys_change_fd_flags(int32_t fd, int32_t set,
                                         int32_t clear) {
    if ((set | clear) & ~MACOS_SYS_FLAGS_KNOWN) return -EINVAL;
    struct stat st;
    if (fstat(fd, &st) != 0) return -errno;
    uint32_t value = (st.st_flags | user_flags_of(set)) & ~user_flags_of(clear);
    if (value == st.st_flags) return 0;
    if (fchflags(fd, value) != 0) return -errno;
    return 0;
}

// Replaces the ACL of `name` in `dirfd` with an empty one, which removes
// it, without following a link at its end (acl_set_link_np on the path
// F_GETPATH gives `dirfd`). An entry that is not there is done (0).
int32_t komira_macos_sys_remove_acl_at(int32_t dirfd, const char *name) {
    char dir[MAXPATHLEN];
    if (fcntl(dirfd, F_GETPATH, dir) == -1) return -errno;
    char path[MAXPATHLEN];
    int n = snprintf(path, sizeof path, "%s/%s", dir, name);
    if (n < 0 || (size_t)n >= sizeof path) return -ENAMETOOLONG;
    acl_t acl = acl_init(0);
    if (acl == NULL) return -errno;
    int rc = acl_set_link_np(path, ACL_TYPE_EXTENDED, acl);
    int failure = errno;
    acl_free(acl);
    if (rc == 0 || failure == ENOENT) return 0;
    return -failure;
}

// Whether the open file `fd` has an ACL: 1 or 0.
int32_t komira_macos_sys_has_acl(int32_t fd) {
    acl_t acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED);
    if (acl == NULL) return errno == ENOENT ? 0 : -errno;
    acl_free(acl);
    return 1;
}

// clonefileat(CLONE_NOFOLLOW): `src` of `src_dirfd`, a file or a whole
// tree, cloned to `dst` of `dst_dirfd`; a link at `src` is cloned as a link.
int32_t komira_macos_sys_clone_at(int32_t src_dirfd, const char *src,
                                  int32_t dst_dirfd, const char *dst) {
    if (clonefileat(src_dirfd, src, dst_dirfd, dst, CLONE_NOFOLLOW) != 0)
        return -errno;
    return 0;
}

// fclonefileat(CLONE_NOFOLLOW): the open file `src_fd` cloned to `dst` of
// `dst_dirfd`.
int32_t komira_macos_sys_clone_fd_at(int32_t src_fd, int32_t dst_dirfd,
                                     const char *dst) {
    if (fclonefileat(src_fd, dst_dirfd, dst, CLONE_NOFOLLOW) != 0)
        return -errno;
    return 0;
}

#else  // not Darwin: every call answers -ENOSYS.

int64_t komira_macos_sys_pid_count(void) { return -ENOSYS; }

int64_t komira_macos_sys_list_pids(int32_t *out, int64_t room) {
    (void)out;
    (void)room;
    return -ENOSYS;
}

int32_t komira_macos_sys_short_info(int32_t pid, int64_t *out4, uint8_t *name,
                                    int64_t cap) {
    (void)pid;
    (void)out4;
    (void)name;
    (void)cap;
    return -ENOSYS;
}

int32_t komira_macos_sys_start_time(int32_t pid, int64_t *out3) {
    (void)pid;
    (void)out3;
    return -ENOSYS;
}

int32_t komira_macos_sys_rusage(int32_t pid, int64_t *out6) {
    (void)pid;
    (void)out6;
    return -ENOSYS;
}

int64_t komira_macos_sys_open_files(int32_t pid) {
    (void)pid;
    return -ENOSYS;
}

int32_t komira_macos_sys_timebase(int64_t *out2) {
    (void)out2;
    return -ENOSYS;
}

int32_t komira_macos_sys_cpu_load(int64_t *out4) {
    (void)out4;
    return -ENOSYS;
}

int32_t komira_macos_sys_vm_pages(int64_t *out4) {
    (void)out4;
    return -ENOSYS;
}

int64_t komira_macos_sys_page_bytes(void) { return -ENOSYS; }

int32_t komira_macos_sys_sysctl_int(const char *name, int64_t *out1) {
    (void)name;
    (void)out1;
    return -ENOSYS;
}

int32_t komira_macos_sys_audit_new_session(uint32_t auid, int64_t *out1) {
    (void)auid;
    (void)out1;
    return -ENOSYS;
}

int32_t komira_macos_sys_audit_session_of(int32_t pid, int64_t *out1) {
    (void)pid;
    (void)out1;
    return -ENOSYS;
}

int64_t komira_macos_sys_sandbox_apply(const char *profile,
                                       const uint8_t *params,
                                       int64_t params_len, int32_t count,
                                       uint8_t *msg, int64_t cap) {
    (void)profile;
    (void)params;
    (void)params_len;
    (void)count;
    (void)msg;
    (void)cap;
    return -ENOSYS;
}

int64_t komira_macos_sys_mount_count(void) { return -ENOSYS; }

int64_t komira_macos_sys_mount_points(uint8_t *out, int64_t cap,
                                      int64_t room) {
    (void)out;
    (void)cap;
    (void)room;
    return -ENOSYS;
}

int32_t komira_macos_sys_unmount_forced(const char *path) {
    (void)path;
    return -ENOSYS;
}

int32_t komira_macos_sys_barrier_fsync(int32_t fd) {
    (void)fd;
    return -ENOSYS;
}

int32_t komira_macos_sys_flags_at(int32_t dirfd, const char *name,
                                  int64_t *out1) {
    (void)dirfd;
    (void)name;
    (void)out1;
    return -ENOSYS;
}

int32_t komira_macos_sys_change_flags_at(int32_t dirfd, const char *name,
                                         int32_t set, int32_t clear) {
    (void)dirfd;
    (void)name;
    (void)set;
    (void)clear;
    return -ENOSYS;
}

int32_t komira_macos_sys_change_fd_flags(int32_t fd, int32_t set,
                                         int32_t clear) {
    (void)fd;
    (void)set;
    (void)clear;
    return -ENOSYS;
}

int32_t komira_macos_sys_remove_acl_at(int32_t dirfd, const char *name) {
    (void)dirfd;
    (void)name;
    return -ENOSYS;
}

int32_t komira_macos_sys_has_acl(int32_t fd) {
    (void)fd;
    return -ENOSYS;
}

int32_t komira_macos_sys_clone_at(int32_t src_dirfd, const char *src,
                                  int32_t dst_dirfd, const char *dst) {
    (void)src_dirfd;
    (void)src;
    (void)dst_dirfd;
    (void)dst;
    return -ENOSYS;
}

int32_t komira_macos_sys_clone_fd_at(int32_t src_fd, int32_t dst_dirfd,
                                     const char *dst) {
    (void)src_fd;
    (void)dst_dirfd;
    (void)dst;
    return -ENOSYS;
}

#endif
