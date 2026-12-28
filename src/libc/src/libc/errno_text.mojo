# =============================================================================
# errno_text.mojo: the text an errno value is reported with
# =============================================================================
#
# Two forms, one per family of calls:
#
# - `errno_text(code)`: "<strerror text> (errno N)", the form in which
#   `libc.unix_socket` and `libc.pipe` name a failed system call.
# - `_errno_text(e)`: "<NAME> (errno N)", for example "ENOENT (errno 2)", the
#   form the errors of `fd_calls`, `path_calls`, `dir_walk` and
#   `anonymous_map` carry, and every `SysError` (`libc.sys_error`). Those calls
#   answer with the errno of the failing call, read in C right after it
#   (native/komira_libc_posix.c, komira_libc_at.c, komira_libc_host.c); the
#   name comes from the C table `komira_libc_errno_name`, so no errno value is
#   spelled in Mojo (they differ between Linux and macOS).
#
# FFI-BOUNDARY: `komira_libc_errno_name(int e, char *buf, long long cap) ->
# long long` (native/komira_libc_at.c) writes the name into `buf`, a
# list `_errno_name` owns and frees, and keeps no pointer.
# =============================================================================

from std.ffi import ErrNo, external_call


comptime _NAME_CAP = 32


def errno_text(code: Int) -> String:
    """`<strerror text> (errno N)` for a positive errno value `code`: the form
    in which `libc.unix_socket` and `libc.pipe` name a failed system call."""
    return String(ErrNo(code)) + " (errno " + String(code) + ")"


def _errno_name(e: Int32) -> String:
    """The symbolic name of errno `e` ("ENOENT"), or "E?" for one the C
    table does not name."""
    var buf = List[UInt8](length=_NAME_CAP, fill=UInt8(0))
    # SAFETY: `buf` is a local of `_NAME_CAP` bytes that outlives the call;
    # the shim writes at most `_NAME_CAP` bytes, NUL included, and keeps no
    # pointer.
    var n = external_call["komira_libc_errno_name", Int64](
        e, buf.unsafe_ptr(), Int64(_NAME_CAP)
    )
    var out = String()
    for i in range(Int(n)):
        out += chr(Int(buf[i]))
    return out^


def _errno_text(e: Int32) -> String:
    """`<NAME> (errno <n>)`, the errno part of the errors of `fd_calls`,
    `path_calls`, `dir_walk` and `anonymous_map`, and of every `SysError`."""
    return _errno_name(e) + " (errno " + String(Int(e)) + ")"
