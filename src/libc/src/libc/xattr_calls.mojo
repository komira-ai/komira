# =============================================================================
# xattr_calls.mojo: whether a file carries an extended attribute
# =============================================================================
#
# `getxattr_size(path, name)` asks getxattr(2) for the size of the attribute
# `name` of `path` itself, a symbolic link not followed (lgetxattr on Linux,
# XATTR_NOFOLLOW on macOS), and reads no value. `None` means the file does
# not carry the attribute (ENODATA on Linux, ENOATTR on macOS); any other
# failure raises a `SysError`, since an attribute that could not be asked
# about is not an absent one. hostkeeper asks it of a staged entry on a Mac,
# for `com.apple.quarantine`.
#
# FFI-BOUNDARY: `komira_libc_getxattr_size(const char *path, const char
# *name, long long *size)` (native/komira_libc_at.c) reads two
# NUL-terminated strings and writes one value into `size`, all three locals
# of `getxattr_size` freed when it returns; the C side keeps no pointer.
# =============================================================================

from std.ffi import external_call

from libc.sys_error import SysError, _check_no_nul, _quoted


def getxattr_size(path: String, name: String) raises SysError -> Optional[Int]:
    """The size in bytes of the value of the extended attribute `name` of
    `path`, a symbolic link asked itself and not followed; `None` when the
    file does not carry it.

    Raises a `SysError`: ENOENT for a missing path, ENOTSUP where the file
    system keeps no extended attributes, EACCES, EINVAL for a path or a name
    holding a NUL byte.
    """
    _check_no_nul("getxattr", "the path", path)
    _check_no_nul("getxattr", "the name", name)
    var p = path
    var n = name
    var size = List[Int64](length=1, fill=Int64(0))
    # SAFETY: `p` and `n` own their NUL-terminated buffers and `size` its one
    # slot; all three are locals that outlive the synchronous call, which
    # reads the strings, writes the slot and keeps no pointer.
    var e = external_call["komira_libc_getxattr_size", Int32](
        p.as_c_string_span().ptr(),
        n.as_c_string_span().ptr(),
        size.unsafe_ptr(),
    )
    if e != 0:
        raise SysError(
            "getxattr(" + _quoted(path) + ", " + _quoted(name) + ")", e
        )
    if size[0] < 0:
        return None
    return Int(size[0])
