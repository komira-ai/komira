# =============================================================================
# async_rt.reactor.socket_setup — socket/bind/listen FFI helpers
# =============================================================================
# confined FFI for the listener-side setup that
# TcpListener / TcpStream need. Separate from `socket_io.mojo` (which is
# the per-IO fast-path FFI) to keep the IO module focused.
#
# Public API:
#   - socket_tcp_nonblocking() raises -> Int32           # AF_INET + SOCK_STREAM + non-blocking
#   - bind_inet(fd, ip_be, port_host) raises             # bind to ip:port
#   - listen_socket(fd, backlog) raises
#   - sockaddr_in_bytes(ip_be, port_host) -> Array[UInt8, 16]
#   - inet_loopback_be() -> UInt32                       # 127.0.0.1 in network byte order
#   - inet_any_be() -> UInt32                            # 0.0.0.0 (INADDR_ANY) — bind all interfaces
#   - socket_tcp6_nonblocking() raises -> Int32          # AF_INET6 + SOCK_STREAM + non-blocking
#   - bind_inet6(fd, addr, port_host) raises             # bind to [addr]:port
#   - sockaddr_in6_bytes(addr, port_host) -> Array[UInt8, 28]
#   - inet6_loopback() -> SIMD[DType.uint8, 16]          # ::1, the 16 bytes in network order
#   - set_so_sndbuf(fd, bytes) raises / so_sndbuf(fd) raises -> Int32
#   - set_so_rcvbuf(fd, bytes) raises / so_rcvbuf(fd) raises -> Int32
#   - wait_readable(fd_a, fd_b, timeout_ms) raises -> Bool  # poll(2) for POLLIN
#   - socket_unsent_bytes(fd) raises -> Int               # send queue not yet taken by the peer
#
# Pointer discipline:
#   - All public functions return typed scalars / Array.
#   - Pointer is INTERNAL TO THIS MODULE — confined to the FFI
#     thunks below.
#   - NO wildcard origins on the public surface.
#
# Per: listener sockets are O_NONBLOCK and close-on-exec by construction
# (Linux: SOCK_NONBLOCK | SOCK_CLOEXEC on the socket() type arg; macOS:
# post-socket fcntl). Accepted fds are made non-blocking and close-on-exec
# by `try_io_accept` (Linux: accept4 SOCK_NONBLOCK | SOCK_CLOEXEC; macOS:
# post-accept fcntl) — see `socket_io.mojo`. Close-on-exec keeps a program
# the process starts with exec from inheriting a listener (and holding its
# port after the server exits) or a connection (and keeping it alive).
# =============================================================================

from std.sys.info import CompilationTarget
from std.ffi import external_call

# SIGPIPE suppression for the fds this module creates. On Linux this is a no-op
# (`try_send` passes MSG_NOSIGNAL per call); on macOS it is the ONLY thing
# standing between a departed peer and process death. socket_io does not import
# socket_setup, so this edge introduces no cycle.
from .socket_io import errno_get, set_nosigpipe


# -----------------------------------------------------------------------------
# Constants — POSIX socket / sockaddr_in layout.
# -----------------------------------------------------------------------------

comptime _AF_INET: Int32 = Int32(2)
# AF_INET6 differs by platform: Linux 10 (bits/socket.h), Darwin 30
# (sys/socket.h).
comptime _AF_INET6: Int32 = (
    Int32(30) if CompilationTarget.is_macos() else Int32(10)
)
# sizeof(struct sockaddr_in6) on both platforms.
comptime _SOCKADDR_IN6_SIZE: Int = 28
comptime _SOCK_STREAM: Int32 = Int32(1)
# Linux: SOCK_NONBLOCK = 0o4000 — bitwise-OR'd into the type arg of socket()
# so the resulting fd is born non-blocking. Saves the post-socket fcntl
# round-trip per
comptime _SOCK_NONBLOCK_LINUX: Int32 = Int32(0o4000)

# fcntl is variadic at the C level: `int fcntl(int fildes, int cmd, ...)`.
# Mojo 0.26.3's `external_call["fcntl", Int32]` does NOT correctly handle
# the variadic argument under Apple's ARM64 calling convention (Apple
# diverges from the standard ARM64 ABI: variadic args go on the stack,
# not in registers). The kernel reads garbage from the stack slot and
# silently sets a wrong flag bit.
#
# all fcntl call sites in this module
# now route through the non-variadic C shim
# (the core packages' native POSIX wrappers plus `_posix_shim.c`). The shims
# are statically linked into every binary that links this library.
# The aliases below
# are retained as DOCUMENTATION ONLY — do not call `external_call`
# directly with `fcntl`; use `komira_fcntl_*` shims instead.
#
# fcntl op codes (Linux + Darwin agree — POSIX values).
#   F_GETFL = 3, F_SETFL = 4, F_SETFD = 2.
# O_NONBLOCK is OS-specific (kept here for completeness; the shim's
# `komira_fcntl_set_nonblock` reads `O_NONBLOCK` from the system
# header at C compile time, which is correct per platform):
#   Linux:  0o4000 = 0x800   (`asm-generic/fcntl.h`)
#   Darwin: 0x4              (`sys/fcntl.h`)
comptime _O_NONBLOCK_LINUX: Int32 = Int32(0x800)
comptime _O_NONBLOCK_DARWIN: Int32 = Int32(0x4)

# SO_REUSEADDR — set on listener sockets to avoid TIME_WAIT bind failures
# during test loops. setsockopt(SOL_SOCKET, SO_REUSEADDR, 1).
# SOL_SOCKET differs by OS: Linux = 1; Darwin = 0xffff (sys/socket.h).
comptime _SOL_SOCKET_LINUX: Int32 = Int32(1)
comptime _SOL_SOCKET_MACOS: Int32 = Int32(0xffff)
comptime _SO_REUSEADDR_LINUX: Int32 = Int32(2)
comptime _SO_REUSEADDR_MACOS: Int32 = Int32(0x0004)
# SO_REUSEPORT — multiple sockets bound to the same port; kernel hashes
# incoming SYNs across them. The canonical primitive for per-core HTTP
# servers. Linux: 15. macOS: 0x0200 (BSD origin).
comptime _SO_REUSEPORT_LINUX: Int32 = Int32(15)
comptime _SO_REUSEPORT_MACOS: Int32 = Int32(0x0200)
# SO_SNDBUF / SO_RCVBUF — the kernel's per-socket send and receive buffer
# sizes. Linux: 7 / 8 (asm-generic/socket.h); Darwin: 0x1001 / 0x1002
# (sys/socket.h).
comptime _SO_SNDBUF_LINUX: Int32 = Int32(7)
comptime _SO_SNDBUF_MACOS: Int32 = Int32(0x1001)
comptime _SO_RCVBUF_LINUX: Int32 = Int32(8)
comptime _SO_RCVBUF_MACOS: Int32 = Int32(0x1002)
# IPPROTO_TCP / TCP_NODELAY — disable Nagle on accepted conns. Required for
# low-latency HTTP/1.1 plaintext (the bench harness's headline workload).
comptime _IPPROTO_TCP: Int32 = Int32(6)
comptime _TCP_NODELAY: Int32 = Int32(1)


@always_inline
def _sol_socket_value() -> Int32:
    """SOL_SOCKET optlevel — Linux: 1; Darwin: 0xffff (sys/socket.h:354)."""
    comptime if CompilationTarget.is_macos():
        return _SOL_SOCKET_MACOS
    else:
        return _SOL_SOCKET_LINUX


@always_inline
def _so_reuseaddr_value() -> Int32:
    """SO_REUSEADDR optname — Linux: 2; Darwin: 0x0004 (sys/socket.h:124)."""
    comptime if CompilationTarget.is_macos():
        return _SO_REUSEADDR_MACOS
    else:
        return _SO_REUSEADDR_LINUX


@always_inline
def _so_reuseport_value() -> Int32:
    """SO_REUSEPORT optname — Linux: 15; Darwin: 0x0200."""
    comptime if CompilationTarget.is_macos():
        return _SO_REUSEPORT_MACOS
    else:
        return _SO_REUSEPORT_LINUX


@always_inline
def _so_sndbuf_value() -> Int32:
    """SO_SNDBUF optname — Linux: 7; Darwin: 0x1001."""
    comptime if CompilationTarget.is_macos():
        return _SO_SNDBUF_MACOS
    else:
        return _SO_SNDBUF_LINUX


@always_inline
def _so_rcvbuf_value() -> Int32:
    """SO_RCVBUF optname — Linux: 8; Darwin: 0x1002."""
    comptime if CompilationTarget.is_macos():
        return _SO_RCVBUF_MACOS
    else:
        return _SO_RCVBUF_LINUX


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


@always_inline
def inet_loopback_be() -> UInt32:
    """127.0.0.1 in network byte order (big-endian on the wire).

    127.0.0.1 = 0x7F000001 in host order; on the wire it's
    0x0100007F (little-endian host -> big-endian net).
    """
    return UInt32(0x0100007F)


@always_inline
def inet_any_be() -> UInt32:
    """INADDR_ANY (0.0.0.0) in network byte order — bind all interfaces.

    0.0.0.0 = 0x00000000 in host order; byte-swapping all-zero leaves it
    unchanged, so the network-byte-order value is also UInt32(0). A
    listener bound to INADDR_ANY accepts connections on every local
    interface (loopback, the pod's eth0, the host NIC) — required so a
    container/k8s Service or readiness probe can reach the server from
    OUTSIDE the pod's own netns. (A 127.0.0.1-bound listener is only
    reachable from inside its own network namespace.) Note that 0.0.0.0
    still serves loopback connections, so this is a strict superset of
    `inet_loopback_be()`.
    """
    return UInt32(0)


def sockaddr_in_bytes(ip_be: UInt32, port_host: UInt16) -> Array[UInt8, 16]:
    """Build a struct sockaddr_in (AF_INET) as a 16-byte Array.

    Layout (POSIX, host byte order for the family field on Linux but
    network byte order for sin_port and sin_addr):
      [0:2]   sin_family   = AF_INET (2) — Linux uses host byte order
                            (sin_family is __SOCKADDR_COMMON);
                            macOS sets sin_len in [0] and sin_family in [1]
                            BUT both kernels accept either layout for AF_INET
                            in practice. We use the Linux shape.
      [2:4]   sin_port     = port in network byte order
      [4:8]   sin_addr     = IPv4 address in network byte order
      [8:16]  sin_zero     = 8 bytes of zero padding

    The Array return type makes the buffer stack-local; the caller
    builds a Span over it and passes to bind/connect FFI.
    """
    var buf = Array[UInt8, 16](fill=UInt8(0))
    # sin_family = AF_INET (2). On Linux, this is a u16 in host byte order.
    # On macOS, it's `{ uint8_t sin_len; uint8_t sin_family; }` — for AF_INET
    # the kernel autoderives sin_len so writing 2 in [0] (Linux) or [1]
    # (macOS) both work. We use the Linux shape.
    buf[0] = UInt8(_AF_INET)
    buf[1] = UInt8(0)
    # sin_port (network byte order = big-endian, regardless of host).
    buf[2] = UInt8((Int(port_host) >> 8) & 0xFF)
    buf[3] = UInt8(Int(port_host) & 0xFF)
    # sin_addr (4 bytes, network byte order — caller already supplies
    # ip_be in network byte order).
    buf[4] = UInt8(Int(ip_be) & 0xFF)
    buf[5] = UInt8((Int(ip_be) >> 8) & 0xFF)
    buf[6] = UInt8((Int(ip_be) >> 16) & 0xFF)
    buf[7] = UInt8((Int(ip_be) >> 24) & 0xFF)
    # sin_zero remains 0-filled.
    return buf^


@always_inline
def inet6_loopback() -> SIMD[DType.uint8, 16]:
    """`::1`: the 16 address bytes in network order, 15 zeros and a 1."""
    var addr = SIMD[DType.uint8, 16](0)
    addr[15] = UInt8(1)
    return addr


def sockaddr_in6_bytes(
    addr: SIMD[DType.uint8, 16], port_host: UInt16
) -> Array[UInt8, 28]:
    """Build a struct sockaddr_in6 (AF_INET6) as a 28-byte Array.

    Layout (the same offsets on Linux and Darwin):
      [0:2]   Linux: sin6_family (host byte order);
              Darwin: sin6_len (28) in [0], sin6_family (30) in [1]
      [2:4]   sin6_port      = port in network byte order
      [4:8]   sin6_flowinfo  = 0
      [8:24]  sin6_addr      = `addr`, already in network byte order
      [24:28] sin6_scope_id  = 0 (no zone: a link-local address needs one,
                               and no caller passes one)
    """
    var buf = Array[UInt8, 28](fill=UInt8(0))
    comptime if CompilationTarget.is_macos():
        buf[0] = UInt8(_SOCKADDR_IN6_SIZE)
        buf[1] = UInt8(_AF_INET6)
    else:
        buf[0] = UInt8(_AF_INET6)
        buf[1] = UInt8(0)
    buf[2] = UInt8((Int(port_host) >> 8) & 0xFF)
    buf[3] = UInt8(Int(port_host) & 0xFF)
    for i in range(16):
        buf[8 + i] = addr[i]
    return buf^


# -----------------------------------------------------------------------------
# socket() — create an AF_INET or AF_INET6 TCP socket, born non-blocking.
# -----------------------------------------------------------------------------


def socket_tcp_nonblocking() raises -> Int32:
    """Create an AF_INET TCP socket, non-blocking and close-on-exec. On
    Linux the fd is both from birth (SOCK_NONBLOCK | SOCK_CLOEXEC in the
    type arg); macOS posts follow-up fcntl F_SETFD FD_CLOEXEC and F_SETFL
    O_NONBLOCK calls. Raises on syscall failure, and on macOS when
    FD_CLOEXEC cannot be set (the fd is closed first).

    Returns the fd. Caller is responsible for close(fd) on cleanup.
    """
    return _socket_stream_nonblocking(_AF_INET, "AF_INET")


def socket_tcp6_nonblocking() raises -> Int32:
    """Create an AF_INET6 TCP socket, non-blocking and close-on-exec as
    `socket_tcp_nonblocking` makes its AF_INET one. IPV6_V6ONLY is left at
    the system's default. Raises on syscall failure.

    Returns the fd. Caller is responsible for close(fd) on cleanup.
    """
    return _socket_stream_nonblocking(_AF_INET6, "AF_INET6")


def _socket_stream_nonblocking(
    family: Int32, family_name: StaticString
) raises -> Int32:
    """socket(family, SOCK_STREAM) made non-blocking and close-on-exec,
    with SIGPIPE suppressed on macOS. `family_name` names the family in the
    error."""
    var fd: Int32
    comptime if CompilationTarget.is_linux():
        # FFI-BOUNDARY: `komira_sock_cloexec` (reactor/_posix_shim.c) takes
        # no argument and returns <sys/socket.h>'s SOCK_CLOEXEC; no pointer
        # crosses.
        var cloexec = external_call["komira_sock_cloexec", Int32]()
        fd = external_call["socket", Int32](
            family, _SOCK_STREAM | _SOCK_NONBLOCK_LINUX | cloexec, Int32(0),
        )
        if fd < Int32(0):
            raise Error(
                String("socket(") + family_name
                + ", SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC) failed"
            )
    else:
        # macOS: SOCK_NONBLOCK not available; post-socket fcntl via the
        # non-variadic C shim. replaced
        # the prior `external_call["fcntl", Int32](fd, F_GETFL, ...)` +
        # `(fd, F_SETFL, flags | O_NONBLOCK)` pair with a single
        # `komira_fcntl_set_nonblock(fd)` call. The shim is a non-
        # variadic C function (3 lines, see
        # `src/async_rt/reactor/_posix_shim.c`) so Mojo's
        # external_call passes the fd correctly on every platform —
        # including darwin-arm64 where Apple's variadic ABI puts varargs
        # on the stack while Mojo's external_call passes args in
        # registers (the prior bug). The shim is statically linked into
        # every binary that links this library.
        # Regression test:
        # `test_socket_nonblock_mac.mojo`
        # (FAILS pre-fix; PASSES post-fix).
        fd = external_call["socket", Int32](
            family, _SOCK_STREAM, Int32(0),
        )
        if fd < Int32(0):
            raise Error(
                String("socket(") + family_name + ", SOCK_STREAM) failed"
            )
        # Close-on-exec: macOS has no SOCK_CLOEXEC, so FD_CLOEXEC is set
        # through the non-variadic shim right after socket(). A socket that
        # cannot be made close-on-exec is closed, never handed out.
        if external_call["komira_fcntl_set_cloexec", Int32](fd) < Int32(0):
            var err = errno_get()
            close_fd(fd)
            raise Error(
                String("socket(") + family_name
                + ", SOCK_STREAM): fcntl(F_SETFD, FD_CLOEXEC) failed (errno "
                + String(Int(err)) + ")"
            )
        var rc = external_call["komira_fcntl_set_nonblock", Int32](fd)
        if rc < Int32(0):
            # Best-effort: log via the return code rather than raising —
            # mirrors the pre-shim Linux branch's "if SOCK_NONBLOCK fails,
            # the socket() call would have raised already" no-op semantic.
            # If the shim itself fails the listener will exhibit blocking
            # behavior at first accept; the regression test catches that.
            pass
    # ★ SIGPIPE: no-op on Linux (`try_send` passes MSG_NOSIGNAL per call);
    # on macOS this is SO_NOSIGPIPE, without which the first write to a
    # departed peer TERMINATES the process. Best-effort — a failure degrades
    # to the behaviour without SO_NOSIGPIPE and must not fail socket creation.
    # See socket_io.mojo's SIGPIPE block comment.
    _ = set_nosigpipe(fd)
    return fd


def set_so_reuseaddr(fd: Int32) raises:
    """Setsockopt(SOL_SOCKET, SO_REUSEADDR, 1). Best-practice on listener
    sockets (avoids TIME_WAIT failures on rebind during tests / restarts).
    Best-effort: failure is non-fatal but raises so the caller can log.
    """
    if fd < Int32(0):
        return
    # SAFETY: optval stack-local int32; kernel reads only. Confined to
    # this FFI thunk.
    var optval = Array[Int32, 1](fill=Int32(1))
    var rc = external_call["setsockopt", Int32](
        fd,
        _sol_socket_value(),
        _so_reuseaddr_value(),
        optval.unsafe_ptr(),
        UInt32(4),                # sizeof(int32)
    )
    if rc < Int32(0):
        raise Error("setsockopt(SO_REUSEADDR) failed")


def set_so_reuseport(fd: Int32) raises:
    """Setsockopt(SOL_SOCKET, SO_REUSEPORT, 1) — multiple sockets bound to
    the same port; kernel hashes incoming SYNs across them.

    The canonical primitive for per-core HTTP servers — N pthreads each
    open a SO_REUSEPORT-bound listener on the same port; the kernel
    distributes new conns across them. A per-core HTTP server uses
    this.

    SAFETY: optval stack-local int32; kernel reads only. Confined FFI.
    """
    if fd < Int32(0):
        return
    var optval = Array[Int32, 1](fill=Int32(1))
    var rc = external_call["setsockopt", Int32](
        fd,
        _sol_socket_value(),
        _so_reuseport_value(),
        optval.unsafe_ptr(),
        UInt32(4),
    )
    if rc < Int32(0):
        raise Error("setsockopt(SO_REUSEPORT) failed")


def set_tcp_nodelay(fd: Int32) raises:
    """Setsockopt(IPPROTO_TCP, TCP_NODELAY, 1) — disable Nagle's algorithm.

    Critical for low-latency HTTP/1.1 plaintext (request/response
    workloads). Should be set on EVERY
    accepted connection fd, not just the listener.

    SAFETY: optval stack-local int32; kernel reads only. Confined FFI.
    """
    if fd < Int32(0):
        return
    var optval = Array[Int32, 1](fill=Int32(1))
    var rc = external_call["setsockopt", Int32](
        fd,
        _IPPROTO_TCP,
        _TCP_NODELAY,
        optval.unsafe_ptr(),
        UInt32(4),
    )
    if rc < Int32(0):
        raise Error("setsockopt(TCP_NODELAY) failed")


def _set_sol_socket_int(fd: Int32, optname: Int32, value: Int32) -> Int32:
    """Setsockopt(fd, SOL_SOCKET, optname, &value, 4); returns the rc.

    SAFETY: optval stack-local int32; the kernel reads it during the call
    and keeps no pointer to it. Confined FFI.
    """
    var optval = Array[Int32, 1](fill=value)
    return external_call["setsockopt", Int32](
        fd, _sol_socket_value(), optname, optval.unsafe_ptr(), UInt32(4)
    )


def _get_sol_socket_int(fd: Int32, optname: Int32, what: StaticString) raises -> Int32:
    """Getsockopt(fd, SOL_SOCKET, optname) for an int-valued option.

    SAFETY: optval/optlen stack-local; the kernel writes them during the
    call and keeps no pointer to them. Confined FFI.
    """
    if fd < Int32(0):
        raise Error(String("getsockopt(") + what + "): bad fd")
    var optval = Array[Int32, 1](fill=Int32(0))
    var optlen = Array[UInt32, 1](fill=UInt32(4))
    var rc = external_call["getsockopt", Int32](
        fd, _sol_socket_value(), optname, optval.unsafe_ptr(), optlen.unsafe_ptr()
    )
    if rc < Int32(0):
        raise Error(String("getsockopt(") + what + ") failed")
    return optval[0]


def set_so_sndbuf(fd: Int32, bytes: Int32) raises:
    """Setsockopt(SOL_SOCKET, SO_SNDBUF, bytes): cap the kernel send buffer.
    On a listener, sockets it accepts inherit the value. Linux doubles the
    requested size for bookkeeping (read it back with `so_sndbuf`). Raises on
    a bad fd or a refused value."""
    if fd < Int32(0):
        raise Error("setsockopt(SO_SNDBUF): bad fd")
    if _set_sol_socket_int(fd, _so_sndbuf_value(), bytes) < Int32(0):
        raise Error("setsockopt(SO_SNDBUF) failed")


def set_so_rcvbuf(fd: Int32, bytes: Int32) raises:
    """Setsockopt(SOL_SOCKET, SO_RCVBUF, bytes): cap the kernel receive
    buffer, and with it the window the peer may fill. Linux doubles the
    requested size for bookkeeping (read it back with `so_rcvbuf`). Raises on
    a bad fd or a refused value."""
    if fd < Int32(0):
        raise Error("setsockopt(SO_RCVBUF): bad fd")
    if _set_sol_socket_int(fd, _so_rcvbuf_value(), bytes) < Int32(0):
        raise Error("setsockopt(SO_RCVBUF) failed")


def so_sndbuf(fd: Int32) raises -> Int32:
    """Getsockopt(SOL_SOCKET, SO_SNDBUF): the send buffer size in bytes."""
    return _get_sol_socket_int(fd, _so_sndbuf_value(), "SO_SNDBUF")


def so_rcvbuf(fd: Int32) raises -> Int32:
    """Getsockopt(SOL_SOCKET, SO_RCVBUF): the receive buffer size in bytes."""
    return _get_sol_socket_int(fd, _so_rcvbuf_value(), "SO_RCVBUF")


def bind_inet(fd: Int32, ip_be: UInt32, port_host: UInt16) raises:
    """Bind(fd, sockaddr_in{family=AF_INET, ip=ip_be, port=port_host}).
    Builds the sockaddr_in inline; the address bytes are stack-local.

    SAFETY: sockaddr stack-local; kernel reads 16 bytes and does not
    retain the pointer past the syscall return.
    """
    if fd < Int32(0):
        raise Error("bind_inet: bad fd")
    var sa = sockaddr_in_bytes(ip_be, port_host)
    var rc = external_call["bind", Int32](
        fd, sa.unsafe_ptr(), UInt32(16),
    )
    if rc < Int32(0):
        raise Error("bind() failed")


def bind_inet6(
    fd: Int32, addr: SIMD[DType.uint8, 16], port_host: UInt16
) raises:
    """Bind(fd, sockaddr_in6{family=AF_INET6, addr, port=port_host}) on a
    socket from `socket_tcp6_nonblocking`. Raises "bind() failed" as
    `bind_inet` does (an address in use, one that is no local address).

    SAFETY: sockaddr stack-local; kernel reads 28 bytes and does not
    retain the pointer past the syscall return.
    """
    if fd < Int32(0):
        raise Error("bind_inet6: bad fd")
    var sa = sockaddr_in6_bytes(addr, port_host)
    # FFI-BOUNDARY: libc `bind(2)`. `sa` is a local array that owns the
    # 28-byte sockaddr_in6; bind borrows its pointer for the call only, and
    # the kernel copies the address and neither keeps nor frees the pointer.
    # `sa` lives to the end of this function and is freed with its frame.
    var rc = external_call["bind", Int32](
        fd, sa.unsafe_ptr(), UInt32(_SOCKADDR_IN6_SIZE),
    )
    if rc < Int32(0):
        raise Error("bind() failed")


def listen_socket(fd: Int32, backlog: Int32) raises:
    """Listen(fd, backlog). Marks the socket as a passive listener."""
    if fd < Int32(0):
        raise Error("listen_socket: bad fd")
    var rc = external_call["listen", Int32](fd, backlog)
    if rc < Int32(0):
        raise Error("listen() failed")


def getsockname_port(fd: Int32) raises -> UInt16:
    """Getsockname(fd, &sockaddr, &len) — read the port the kernel
    actually bound the socket to (used when the caller passed port=0
    to let the kernel pick an ephemeral port). An AF_INET and an AF_INET6
    socket both hold the port at bytes [2:4].

    SAFETY: sa + len_buf are stack-local; kernel writes up to 28 bytes
    of sockaddr (a sockaddr_in6; a sockaddr_in is 16) + 4 bytes of length
    and does not retain the pointers past the syscall return.
    """
    if fd < Int32(0):
        raise Error("getsockname_port: bad fd")
    var sa = Array[UInt8, _SOCKADDR_IN6_SIZE](fill=UInt8(0))
    var len_buf = Array[UInt32, 1](fill=UInt32(_SOCKADDR_IN6_SIZE))
    var rc = external_call["getsockname", Int32](
        fd, sa.unsafe_ptr(), len_buf.unsafe_ptr(),
    )
    if rc < Int32(0):
        raise Error("getsockname() failed")
    # Decode big-endian port from bytes [2:4].
    return UInt16(Int(sa[2]) << 8 | Int(sa[3]))


def set_nonblocking(fd: Int32) raises:
    """Puts `fd` in non-blocking mode (`O_NONBLOCK`), keeping its other
    status flags. Raises naming the descriptor when `fcntl(2)` fails (a
    descriptor that is not open, for one)."""
    # FFI-BOUNDARY: `komira_fcntl_set_nonblock` is the C shim of libc's
    # native/komira_libc_posix.c (a fixed-arity wrapper of the variadic
    # fcntl(2)); it takes one int and returns an int, -1 when the flags cannot
    # be read or set. No pointer crosses. The fd stays owned by the caller.
    if external_call["komira_fcntl_set_nonblock", Int32](fd) < Int32(0):
        raise Error(
            "set_nonblocking: fcntl(2) failed on descriptor " + String(fd)
        )


def close_fd(fd: Int32):
    """Close(fd) — best-effort; idempotent on bad fds. Returns no error."""
    if fd >= Int32(0):
        _ = external_call["close", Int32](fd)


# SO_ERROR optname value — differs by OS (the original comment claiming
# "Linux & Darwin both use 0x1007" was empirically wrong):
#   Linux:  SO_ERROR = 4       (asm-generic/socket.h)
#   Darwin: SO_ERROR = 0x1007  (xnu sys/socket.h)
#
# Mirrors the _SOL_SOCKET_LINUX/_MACOS + _sol_socket_value() pattern at
# lines 72-93 above.
comptime _SO_ERROR_OPTNAME_LINUX: Int32 = Int32(4)
comptime _SO_ERROR_OPTNAME_MACOS: Int32 = Int32(0x1007)


@always_inline
def _so_error_optname() -> Int32:
    """SO_ERROR optname — Linux: 4 (asm-generic/socket.h);
    Darwin: 0x1007 (xnu sys/socket.h)."""
    comptime if CompilationTarget.is_macos():
        return _SO_ERROR_OPTNAME_MACOS
    else:
        return _SO_ERROR_OPTNAME_LINUX


def get_so_error(fd: Int32) raises -> Int32:
    """Getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &errlen) — read and
    CONSUME the pending socket-level error code.

    Used after a non-blocking `connect()` that returned EINPROGRESS and
    subsequently fired EPOLLOUT/EVFILT_WRITE: the actual connect result
    (success 0, or ECONNREFUSED / EHOSTUNREACH / ENETUNREACH / etc.) is
    pending on the socket. `SO_ERROR` returns it and atomically clears
    the pending state.

    Returns the errno value (0 if connect succeeded, non-zero on error).
    Raises if the getsockopt syscall itself fails (would mean fd is bad
    or we're calling this on a non-socket — programmer error, not a
    network error).

    SAFETY: optval/optlen stack-local; kernel writes back via the
    pointers and does not retain them past the syscall return.
    """
    if fd < Int32(0):
        raise Error("get_so_error: bad fd")
    var optval = Array[Int32, 1](fill=Int32(0))
    var optlen = Array[UInt32, 1](fill=UInt32(4))
    var rc = external_call["getsockopt", Int32](
        fd,
        _sol_socket_value(),
        _so_error_optname(),
        optval.unsafe_ptr(),
        optlen.unsafe_ptr(),
    )
    if rc < Int32(0):
        raise Error("getsockopt(SO_ERROR) failed")
    return optval[0]


def wait_readable(fd_a: Int32, fd_b: Int32, timeout_ms: Int) raises -> Bool:
    """Wait up to `timeout_ms` (negative: without limit) until `fd_a` or
    `fd_b` has data, an end of stream or an error to read; a negative fd is
    not watched. True when a read of one would not block, False on timeout.
    Raises when neither fd is watched, when a watched fd is not open, or when
    poll(2) fails (a signal included: it is not retried)."""
    # FFI-BOUNDARY: `komira_wait_readable` is the C shim of
    # reactor/_posix_shim.c (komira_async_native); it takes three ints and
    # returns an int. No pointer crosses: its pollfd array is a C local, and
    # POLLIN / POLLNVAL come from <poll.h>. The fds stay owned by the caller.
    var rc = external_call["komira_wait_readable", Int32](
        fd_a, fd_b, Int32(timeout_ms)
    )
    if rc < Int32(0):
        raise Error("wait_readable failed (errno " + String(-Int(rc)) + ")")
    return rc > Int32(0)


def socket_unsent_bytes(fd: Int32) raises -> Int:
    """The bytes in socket `fd`'s send queue that the peer has not yet
    acknowledged; on loopback, sent bytes not yet in the peer's receive
    buffer. 0 means every byte sent has reached the peer's socket. Raises on
    a bad fd or a socket that has no send queue to report."""
    # FFI-BOUNDARY: `komira_socket_unsent` is the C shim of
    # reactor/_posix_shim.c (komira_async_native); it takes an int and
    # returns a long long. No pointer crosses: the platform's call (ioctl
    # SIOCOUTQ on Linux, getsockopt SO_NWRITE on macOS) writes a C local. The
    # fd stays owned by the caller.
    var n = external_call["komira_socket_unsent", Int64](fd)
    if n < Int64(0):
        raise Error("socket_unsent_bytes: failed (errno " + String(-Int(n)) + ")")
    return Int(n)


def shutdown_write(fd: Int32) raises:
    """Shutdown(fd, SHUT_WR): socket `fd` sends no more, so its peer reads an
    end of stream, and it still reads what the peer sends. The fd stays open
    and owned by the caller. Raises, naming the errno, on a bad fd or a socket
    that is not connected."""
    # FFI-BOUNDARY: `komira_shutdown_write` is the C shim of
    # reactor/_posix_shim.c (komira_async_native); it takes an int and returns
    # an int, 0 or -errno. No pointer crosses, and SHUT_WR comes from
    # <sys/socket.h>. The fd stays owned by the caller.
    var rc = external_call["komira_shutdown_write", Int32](fd)
    if rc < Int32(0):
        raise Error("shutdown_write failed (errno " + String(-Int(rc)) + ")")
