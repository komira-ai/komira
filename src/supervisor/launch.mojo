# =============================================================================
# supervisor.launch — start a child as a given user, in a new session, with
# its stdin, stdout and stderr on descriptors the caller opened.
# =============================================================================
#
# `posix_spawn` has no attribute for the user and the groups, so this path
# forks (`_proc_launch_shim.c`) and the child sets them before its program
# runs. A `Launch` says how: the three descriptors (required), the ids to
# take, a new session, and on macOS a disclaimed TCC responsibility. The
# `ChildSpec` says what: the path, the arguments, the environment, the working
# directory, its own process group and default signals. A `LaunchedChild` holds
# the pid until it is reaped.
# =============================================================================

from .proc_ffi import (
    LAUNCH_DISCLAIM,
    LAUNCH_IDS,
    LAUNCH_NEW_SESSION,
    ReapStatus,
    build_cstr_blob,
    proc_kill,
    proc_kill_group,
    proc_launch,
    proc_reap,
    proc_responsible_pid,
)
from .supervisor import ChildSpec, ExitInfo


comptime _EBADF: Int32 = Int32(9)
comptime _ESRCH: Int32 = Int32(3)
comptime _EINVAL: Int32 = Int32(22)


@fieldwise_init
struct ChildIds(Copyable, Movable):
    """The user a child runs as: its uid and gid (real, effective and saved)
    and exactly these supplementary groups (none when empty). Taking them
    needs the privilege to (root, or CAP_SETUID and CAP_SETGID on Linux)."""

    var uid: UInt32
    var gid: UInt32
    var groups: List[UInt32]


@fieldwise_init
struct ChildStdio(Copyable, ImplicitlyCopyable, Movable):
    """The descriptors a child gets as its fd 0, 1 and 2. They stay the
    caller's: the child gets copies, and the caller closes its own once the
    child has started. One descriptor may be given for more than one stream,
    and a descriptor numbered 0, 1 or 2 lands where it is asked for."""

    var stdin: Int32
    var stdout: Int32
    var stderr: Int32


struct Launch(Movable):
    """How a child is started: on `stdio`, and optionally as other ids, in a
    new session, and with its responsibility disclaimed (macOS)."""

    var stdio: ChildStdio
    var ids: Optional[ChildIds]
    var new_session: Bool
    var disclaim_responsibility: Bool

    def __init__(out self, stdio: ChildStdio):
        self.stdio = stdio
        self.ids = None
        self.new_session = False
        self.disclaim_responsibility = False

    def set_ids(mut self, var ids: ChildIds):
        """The child takes these ids before its working directory is entered
        and its program runs: the groups, then the gid, then the uid. A caller
        without the privilege gets -EPERM from `spawn`, and nothing runs."""
        self.ids = Optional(ids^)

    def set_new_session(mut self):
        """The child calls `setsid`: it leads a new session and a new process
        group (both ids are its pid) with no controlling terminal, and
        `LaunchedChild.signal_group` reaches it and what stays in its group."""
        self.new_session = True

    def set_disclaim_responsibility(mut self):
        """macOS: the child's program is responsible for itself under the
        privacy controls (TCC) instead of this process. Elsewhere `spawn`
        refuses the launch with -ENOTSUP."""
        self.disclaim_responsibility = True

    def _flags(self, spec: ChildSpec) -> Int32:
        """The shim's launch flags for `spec` started this way."""
        var f = spec.spawn_flags()
        if self.new_session:
            f |= LAUNCH_NEW_SESSION
        if self.disclaim_responsibility:
            f |= LAUNCH_DISCLAIM
        if self.ids:
            f |= LAUNCH_IDS
        return f


struct LaunchedChild(Movable):
    """One child started by `spawn`, held until it is reaped. It owns no
    descriptor: the child's streams are the caller's."""

    var _pid: Int32
    var _pgid: Int32
    var _exited: Bool
    var _cached_exit: ExitInfo

    def __init__(out self):
        self._pid = Int32(-1)
        self._pgid = Int32(-1)
        self._exited = False
        self._cached_exit = ExitInfo(Int32(-1), Int32(-1), Int32(-1))

    def spawn(mut self, spec: ChildSpec, launch: Launch) -> Int32:
        """Start `spec` as `launch` says. Returns the pid (> 0), or -errno
        with nothing left running: -EBADF for a negative descriptor, -EINVAL
        for a spec that asks for a stdin pipe (the stdin is `launch`'s) or a
        second spawn on one handle, -EPERM for ids the caller may not take,
        -ENOTSUP for a disclaim off macOS, and the errno of the step that
        failed in the child (a missing program is -ENOENT). The path is used
        as given, with no PATH search. As for `Supervisor.spawn`, a spec
        whose environment is set but empty gives the child this process's
        environment: pass at least one entry for a closed one."""
        if self._pid > Int32(0) or spec.stdin_pipe:
            return -_EINVAL
        var io = launch.stdio
        if io.stdin < Int32(0) or io.stdout < Int32(0) or io.stderr < Int32(0):
            return -_EBADF
        var argv_items = List[String]()
        argv_items.append(spec.path)
        for ref a in spec.argv:
            argv_items.append(a)
        var argv_blob = build_cstr_blob(argv_items)
        var env_blob: List[UInt8]
        var envc = 0
        if spec.has_env:
            env_blob = build_cstr_blob(spec.env)
            envc = len(spec.env)
        else:
            env_blob = [UInt8(0)]
        var uid = UInt32(0)
        var gid = UInt32(0)
        var groups: List[UInt32] = [UInt32(0)]  # non-empty for unsafe_ptr
        var ngroups = 0
        if launch.ids:
            ref ids = launch.ids.value()
            uid = ids.uid
            gid = ids.gid
            if len(ids.groups) > 0:
                groups = ids.groups.copy()
                ngroups = len(ids.groups)
        var pid = Int32(-1)
        var rc = proc_launch(
            spec.path,
            argv_blob,
            len(argv_items),
            env_blob,
            envc,
            spec.cwd,
            spec.has_cwd,
            launch._flags(spec),
            io.stdin,
            io.stdout,
            io.stderr,
            uid,
            gid,
            groups,
            ngroups,
            pid,
        )
        if rc != Int32(0):
            return rc
        self._pid = pid
        if launch.new_session or spec.own_process_group:
            self._pgid = pid
        return pid

    def pid(self) -> Int32:
        """The child's pid, or -1 before a spawn succeeded."""
        return self._pid

    def process_group(self) -> Int32:
        """The child's own process group (its pid) when the launch made one
        (a new session or `ChildSpec.set_own_process_group`), else -1."""
        return self._pgid

    def wait_exit(mut self) -> ExitInfo:
        """Block until the child ends and reap it. A second call returns the
        same result; with no child, the all -1 `ExitInfo`."""
        if self._exited or self._pid <= Int32(0):
            return self._cached_exit
        var r: ReapStatus = proc_reap(self._pid, nohang=False)
        self._cached_exit = ExitInfo.from_reap(r)
        self._exited = True
        return self._cached_exit

    def signal(self, sig: Int32) -> Int32:
        """Send `sig` to the child. 0, or -errno; -ESRCH once it is reaped or
        before a spawn (its pid may name another process by then)."""
        if self._exited or self._pid <= Int32(0):
            return -_ESRCH
        return proc_kill(self._pid, sig)

    def signal_group(self, sig: Int32) -> Int32:
        """Send `sig` to the child's process group: the child and whatever
        stayed in its group, even after the child is reaped. 0, or -errno;
        -ESRCH when the launch made no group of its own."""
        if self._pgid <= Int32(0):
            return -_ESRCH
        return proc_kill_group(self._pgid, sig)


def responsible_pid(pid: Int32) -> Int32:
    """macOS: the pid the privacy controls (TCC) hold responsible for `pid`:
    `pid` itself for a child launched with its responsibility disclaimed, the
    launching app's otherwise. -errno on failure; -ENOTSUP off macOS."""
    return proc_responsible_pid(pid)
