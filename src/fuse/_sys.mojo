# =============================================================================
# fuse/_sys.mojo — the calls into _dev_shim.c.
# =============================================================================
#
# FFI-BOUNDARY: this module is the package's only caller of its C shim
#   (`_dev_shim.c`, cxx_library `komira_fuse_dev`). Every pointer it passes is
#   one of three things, each owned here and valid for the synchronous call
#   only: a NUL-terminated copy of a string, held in a local `var` that is
#   used again after the call, so it lives until the call has returned; a byte buffer the caller lends as a `Span` (read, or written at most
#   its length); or a local `List` the shim writes at most its length of. The
#   shim keeps no pointer; the helper's run allocates its argument and
#   environment arrays and frees them before it returns. A descriptor the
#   shim returns is wrapped in libc's `OwnedFd` here, which closes it. No
#   wildcard origin, no address cast, and nothing here is public.
#
# Each function returns what the shim returns: 0, a descriptor, a byte count
# or a device number on success, -errno on failure (mount_error.mojo's
# `_checked` turns that into a `MountError`).
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd

# The most of the helper's stderr kept; the rest is read and dropped.
comptime _HELPER_STDERR_CAP = 4096


def _open(path: String) -> Int64:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call; the
    # use after it keeps `p` alive until the call has returned.
    var rc = external_call["komira_fuse_open", Int32](p.as_c_string_slice().unsafe_ptr())
    _ = p
    return Int64(rc)


def _clone(new_fd: Int32, source_fd: Int32) -> Int64:
    return Int64(external_call["komira_fuse_clone", Int32](new_fd, source_fd))


def _read[o: MutOrigin](fd: Int32, buffer: Span[UInt8, o]) -> Int64:
    # SAFETY: `buffer` borrows the caller's bytes, which its origin keeps
    # alive across the call; the kernel writes at most `len(buffer)` of them.
    return external_call["komira_fuse_read", Int64](
        fd, buffer.unsafe_ptr(), Int64(len(buffer))
    )


def _write(fd: Int32, bytes: Span[UInt8, _]) -> Int64:
    # SAFETY: `bytes` borrows the caller's bytes, which its origin keeps alive
    # across the call; the kernel reads `len(bytes)` of them.
    return external_call["komira_fuse_write", Int64](
        fd, bytes.unsafe_ptr(), Int64(len(bytes))
    )


def _mount(
    source: String, target: String, fstype: String, flags: Int32, data: String
) -> Int64:
    var s = source
    var t = target
    var f = fstype
    var d = data
    # SAFETY: `s`, `t`, `f` and `d` pin their NUL-terminated strings for the
    # synchronous call, and the uses after it keep them alive until it has
    # returned; the kernel copies them.
    var rc = external_call["komira_fuse_mount", Int32](
        s.as_c_string_slice().unsafe_ptr(),
        t.as_c_string_slice().unsafe_ptr(),
        f.as_c_string_slice().unsafe_ptr(),
        flags,
        d.as_c_string_slice().unsafe_ptr(),
    )
    _ = s
    _ = t
    _ = f
    _ = d
    return Int64(rc)


def _umount(target: String, lazy: Bool) -> Int64:
    var t = target
    # SAFETY: `t` pins the NUL-terminated path for the synchronous call; the
    # use after it keeps `t` alive until the call has returned.
    var rc = external_call["komira_fuse_umount", Int32](
        t.as_c_string_slice().unsafe_ptr(), Int32(1) if lazy else Int32(0)
    )
    _ = t
    return Int64(rc)


def _connection(path: String) -> Int64:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call; the
    # use after it keeps `p` alive until the call has returned.
    var id = external_call["komira_fuse_connection", Int64](
        p.as_c_string_slice().unsafe_ptr()
    )
    _ = p
    return id


def _abort(path: String) -> Int64:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call; the
    # use after it keeps `p` alive until the call has returned.
    var rc = external_call["komira_fuse_abort", Int32](p.as_c_string_slice().unsafe_ptr())
    _ = p
    return Int64(rc)


def _euid() -> UInt32:
    return external_call["komira_fuse_euid", UInt32]()


def _egid() -> UInt32:
    return external_call["komira_fuse_egid", UInt32]()


struct _HelperRun(Movable):
    """One run of the mount helper: `rc` is 0 once it ran, else -errno with
    `phase` saying what failed (0 the start or the wait, 1 the socket:
    KOMIRA_FUSE_PHASE_* of the shim); `status` its exit code or 128 + the signal that ended it; `stderr`
    what it wrote there (at most `_HELPER_STDERR_CAP` bytes), trimmed; and
    `descriptor` what it passed back (not valid when nothing was)."""

    var rc: Int64
    var phase: Int
    var status: Int64
    var stderr: String
    var descriptor: OwnedFd

    def __init__(
        out self,
        rc: Int64,
        phase: Int,
        status: Int64,
        var stderr: String,
        var descriptor: OwnedFd,
    ):
        self.rc = rc
        self.phase = phase
        self.status = status
        self.stderr = stderr^
        self.descriptor = descriptor^

    def into_descriptor(deinit self) -> OwnedFd:
        return self.descriptor^


def _run_helper(program: String, args: List[String], pass_comm: Bool) -> _HelperRun:
    """Runs `program args...`; with `pass_comm`, it gets the socket a mount
    helper passes the descriptor on (`_FUSE_COMMFD`)."""
    var prog = program
    var blob = List[UInt8]()
    for arg in args:
        blob.extend(arg.as_bytes())
        blob.append(0)
    blob.append(0)
    var err = List[UInt8](length=_HELPER_STDERR_CAP, fill=0)
    var out = List[Int64](length=4, fill=0)
    # SAFETY: `prog` pins the NUL-terminated program name; `blob` is a local
    # list of the NUL-terminated arguments; `err` and `out` are local lists of
    # `_HELPER_STDERR_CAP` bytes and 4 slots, the shim writes at most that
    # many. The uses after the call keep each alive until it has returned; the
    # shim keeps no pointer.
    var rc = external_call["komira_fuse_run_helper", Int64](
        prog.as_c_string_slice().unsafe_ptr(),
        blob.unsafe_ptr(),
        Int64(len(args)),
        Int32(1) if pass_comm else Int32(0),
        err.unsafe_ptr(),
        Int64(_HELPER_STDERR_CAP),
        out.unsafe_ptr(),
    )
    _ = prog
    _ = blob
    var text = String(from_utf8_lossy=Span(err)[0 : Int(out[2])])
    return _HelperRun(
        rc,
        Int(out[0]),
        out[1],
        String(text.strip()),
        OwnedFd(Int32(out[3])),
    )
