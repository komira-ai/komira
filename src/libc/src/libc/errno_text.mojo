# =============================================================================
# errno_text.mojo: the text an errno value is reported with.
# =============================================================================

from std.ffi import ErrNo


def errno_text(code: Int) -> String:
    """`<strerror text> (errno N)` for a positive errno value `code`: the form
    in which `libc.unix_socket` and `libc.pipe` name a failed system call."""
    return String(ErrNo(code)) + " (errno " + String(code) + ")"
