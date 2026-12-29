# =============================================================================
# namespaces.mojo: unshare, setns, and listeners bound in a network namespace
# =============================================================================
#
# `unshare` gives the calling thread a new namespace of a `Namespace` kind,
# and `setns` moves it into an existing one, open as a descriptor (such as
# `/proc/<pid>/ns/net`). Both change the calling thread only, and both need
# CAP_SYS_ADMIN (EPERM without it). A thread that shares its file-system
# context with others (every thread of a process does) cannot join a mount
# namespace with `setns` (EINVAL); `unshare` copies that context first.
#
# `bind_in_netns` makes TCP listeners on 127.0.0.1 inside a network namespace
# without moving any thread of the caller: one C call starts a thread that
# joins the namespace, binds and listens on each port, and ends, and the
# listeners keep the namespace they were made in. A task on a work-stealing
# runtime may move between threads, so it must never call `setns` itself.
# Each listener is bound with IP_FREEBIND: the namespace's loopback may not be
# up yet, and a listener bound before it is answers once it is.
#
# A failure raises a `SysError` naming the call: "setns(fd 7, net): EPERM
# (errno 1)"; for `bind_in_netns` also the step that failed and the port.
# These calls are Linux's; on macOS each answers ENOSYS.
#
# FFI-BOUNDARY: `komira_libc_unshare` and `komira_libc_setns` take integers
# only. `komira_libc_bind_in_netns` (native/komira_libc_host.c) reads the
# caller's list of ports and writes into three local lists of the calling
# function (the descriptors, the bound ports, the failed step and index),
# which it owns and frees when it returns; the C side joins its thread before
# it returns and keeps no pointer. Each descriptor it writes is owned by the
# `NsListeners` it is handed to here, which closes it unless taken.
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd
from libc.sys_error import SysError, _fd_name


@fieldwise_init
struct Namespace(Equatable, ImplicitlyCopyable):
    """A kind of namespace: `NET` (CLONE_NEWNET, the network) or `MOUNT`
    (CLONE_NEWNS, the mount table)."""

    var _kind: Int32

    comptime NET = Namespace(1)
    comptime MOUNT = Namespace(2)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind


def _ns_name(ns: Namespace) -> String:
    if ns == Namespace.NET:
        return "net"
    return "mount"


def unshare(ns: Namespace) raises SysError:
    """Give the calling thread a new namespace of the kind `ns` (unshare(2)):
    a mount namespace starts as a copy of the current one.

    Raises a `SysError` (EPERM without CAP_SYS_ADMIN).
    """
    var e = external_call["komira_libc_unshare", Int32](ns._kind)
    if e != 0:
        raise SysError("unshare(" + _ns_name(ns) + ")", e)


def setns(fd: Int32, ns: Namespace) raises SysError:
    """Move the calling thread into the namespace open as `fd` (setns(2)),
    which must be of the kind `ns`.

    Raises a `SysError`: EINVAL when `fd` is not a namespace of that kind (or,
    for `Namespace.MOUNT`, when the thread shares its file-system context),
    EPERM without CAP_SYS_ADMIN over the namespace, EBADF.
    """
    var e = external_call["komira_libc_setns", Int32](fd, ns._kind)
    if e != 0:
        raise SysError("setns(" + _fd_name(fd) + ", " + _ns_name(ns) + ")", e)


struct NsListeners(Movable, Sized):
    """The listeners `bind_in_netns` made, one per port asked, in order. Each
    is close-on-exec; one not taken out with `take` is closed when this is
    dropped."""

    var _fds: List[Int32]
    var _ports: List[UInt16]

    def __init__(out self, var fds: List[Int32], var ports: List[UInt16]):
        self._fds = fds^
        self._ports = ports^

    def __len__(self) -> Int:
        return len(self._fds)

    def port(self, i: Int) -> UInt16:
        """The port the `i`-th listener is bound to: the one asked, or the
        one the kernel picked for a port 0."""
        return self._ports[i]

    def take(mut self, i: Int) -> OwnedFd:
        """The `i`-th listener, which the caller now owns. Taking it a second
        time gives an `OwnedFd` that holds no descriptor (`is_valid()` is
        False)."""
        var fd = self._fds[i]
        self._fds[i] = Int32(-1)
        return OwnedFd(fd)

    def __deinit__(deinit self):
        for i in range(len(self._fds)):
            if self._fds[i] >= 0:
                _ = OwnedFd(self._fds[i])


def _step_name(step: Int) -> String:
    """The step of `bind_in_netns` the C side names (KOMIRA_BIND_STEP_*)."""
    if step == 1:
        return "thread"
    if step == 2:
        return "setns"
    if step == 3:
        return "socket"
    if step == 4:
        return "IP_FREEBIND"
    if step == 5:
        return "bind"
    if step == 6:
        return "listen"
    return "getsockname"


def bind_in_netns(
    ns_fd: Int32, ports: Span[UInt16, _]
) raises SysError -> NsListeners:
    """A TCP listener on 127.0.0.1 at each of `ports` (0 for one the kernel
    picks), made in the network namespace open as `ns_fd` by a thread of its
    own that joins it, binds each, and ends; the calling thread never leaves
    its namespace. Each listener holds up to 128 connections not yet
    accepted.

    Raises a `SysError` naming the step that failed: the thread could not be
    started, setns (EINVAL when `ns_fd` is not a network namespace, EPERM
    without CAP_SYS_ADMIN), or a port's socket, bind (EADDRINUSE for a port
    taken) or listen. No listener is left open then.
    """
    var n = len(ports)
    var fds = List[Int32](length=n, fill=Int32(-1))
    var bound = List[UInt16](length=n, fill=UInt16(0))
    var failed = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `ports` is borrowed for the call and `fds`, `bound` and
    # `failed` are locals of `n`, `n` and 2 slots that outlive it; the C side
    # reads `n` ports, writes at most `n` descriptors and ports and two
    # values, joins its thread before it returns, and keeps no pointer.
    var e = external_call["komira_libc_bind_in_netns", Int32](
        ns_fd,
        ports.unsafe_ptr(),
        Int64(n),
        fds.unsafe_ptr(),
        bound.unsafe_ptr(),
        failed.unsafe_ptr(),
    )
    if e != 0:
        var step = Int(failed[0])
        var text = "bind_in_netns(" + _fd_name(ns_fd) + "): " + _step_name(step)
        if step > 2:
            var at = Int(failed[1])
            text += " of port " + String(Int(ports[at]))
        raise SysError(text^, e)
    return NsListeners(fds^, bound^)
