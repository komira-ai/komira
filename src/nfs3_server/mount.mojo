# =============================================================================
# nfs3_server/mount.mojo — the MOUNT program, version 3 (RFC 1813 appendix
# I), and GETPORT of the portmapper, version 2 (RFC 1833).
# =============================================================================
#
# MOUNT answers as `nfsserve` does, with RFC 1813's results where it
# differs:
#
#   * MNT of a path at or below the export walks the rest of the path from
#     the root with the file system's `lookup`, and answers the handle of
#     the directory it reaches and the flavours AUTH_NONE and AUTH_SYS. The
#     rest is taken without the slashes and the white space at either end,
#     as `nfsserve` takes it. A path outside the export, one that only
#     starts with the export's bytes (`/exports` under `/export`), and one
#     whose walk fails are `MNT3ERR_NOENT`. A path over 1024 bytes is
#     GARBAGE_ARGS.
#   * UMNT and UMNTALL answer void, as RFC 1813 has them (`nfsserve`
#     answers them with an extra status word).
#   * EXPORT lists the export with no groups. DUMP is PROC_UNAVAIL.
#   * A call of a MOUNT version other than 3 is PROG_MISMATCH (`nfsserve`
#     answers every version as version 3).
#
# The portmapper is the server's own: GETPORT answers the server's port for
# the NFS program version 3 and the MOUNT program version 3 over TCP, and 0
# (not registered) for every other mapping, as RFC 1833 has it (`nfsserve`
# answers its port for every mapping). NULL is answered; every other
# procedure is PROC_UNAVAIL.
# =============================================================================

from nfs3_server.attr import FileId
from nfs3_server.config import NfsConfig
from nfs3_server.filesystem import NfsFileSystem
from nfs3_server.nfs3 import NFS_PROGRAM, NFS_VERSION
from nfs3_server.rpc import (
    AUTH_NONE,
    AUTH_SYS,
    _Call,
    _put_proc_unavail,
    _put_prog_mismatch,
    _put_success,
)
from nfs3_server.xdr import _Cursor, _Garbage, _put_bool, _put_opaque, _put_u32

comptime MOUNT_PROGRAM: UInt32 = 100005
"""The MOUNT program's number."""
comptime MOUNT_VERSION: UInt32 = 3
"""The one version of it the server serves."""
comptime PORTMAP_PROGRAM: UInt32 = 100000
"""The portmapper's number."""
comptime PORTMAP_VERSION: UInt32 = 2
"""The one version of it the server serves."""

comptime MOUNTPROC3_NULL: UInt32 = 0
comptime MOUNTPROC3_MNT: UInt32 = 1
comptime MOUNTPROC3_DUMP: UInt32 = 2
comptime MOUNTPROC3_UMNT: UInt32 = 3
comptime MOUNTPROC3_UMNTALL: UInt32 = 4
comptime MOUNTPROC3_EXPORT: UInt32 = 5

comptime PMAPPROC_NULL: UInt32 = 0
comptime PMAPPROC_GETPORT: UInt32 = 3

comptime MNT3_OK: UInt32 = 0
comptime MNT3ERR_NOENT: UInt32 = 2

comptime IPPROTO_TCP: UInt32 = 6
"""The protocol number of TCP in a portmapper mapping."""

comptime _MNTPATHLEN = 1024


def _mount[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    call: _Call,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    """Answers a call of the MOUNT program into `out`."""
    if call.vers != MOUNT_VERSION:
        _put_prog_mismatch(out, call.xid, MOUNT_VERSION)
        return
    var proc = call.proc
    if proc == MOUNTPROC3_NULL:
        _put_success(out, call.xid)
    elif proc == MOUNTPROC3_MNT:
        var path = at.opaque(record, _MNTPATHLEN, "the mount path")
        var rest = _below_export(
            record[path[0] : path[0] + path[1]], config.export.as_bytes()
        )
        _put_success(out, call.xid)
        if not rest:
            _put_u32(out, MNT3ERR_NOENT)
            return
        try:
            var id = _walk(fs, rest.value())
            var handle = fs.handle_of(id)
            _put_u32(out, MNT3_OK)
            _put_opaque(out, Span(handle))
            _put_u32(out, 2)
            _put_u32(out, AUTH_NONE)
            _put_u32(out, AUTH_SYS)
        except:
            _put_u32(out, MNT3ERR_NOENT)
    elif proc == MOUNTPROC3_UMNT:
        _ = at.opaque(record, _MNTPATHLEN, "the mount path")
        _put_success(out, call.xid)
    elif proc == MOUNTPROC3_UMNTALL:
        _put_success(out, call.xid)
    elif proc == MOUNTPROC3_EXPORT:
        _put_success(out, call.xid)
        _put_bool(out, True)  # an export,
        _put_opaque(out, config.export.as_bytes())  # this one,
        _put_bool(out, False)  # with no groups,
        _put_bool(out, False)  # and no other export
    else:
        _put_proc_unavail(out, call.xid)


def _below_export(
    path: Span[UInt8, _], export: Span[UInt8, _]
) -> Optional[List[UInt8]]:
    """The part of `path` below `export`, its slashes and then its white
    space trimmed at both ends; none when `path` is not `export` or below
    it. `export` is the server's, which starts with a slash."""
    if len(path) < len(export):
        return None
    for i in range(len(export)):
        if path[i] != export[i]:
            return None
    var start = len(export)
    var end = len(path)
    if start < end and path[start] != UInt8(ord("/")):
        if export[len(export) - 1] != UInt8(ord("/")):
            return None
    while start < end and path[start] == UInt8(ord("/")):
        start += 1
    while end > start and path[end - 1] == UInt8(ord("/")):
        end -= 1
    while start < end and _is_space(path[start]):
        start += 1
    while end > start and _is_space(path[end - 1]):
        end -= 1
    var rest = List[UInt8](capacity=end - start)
    for i in range(start, end):
        rest.append(path[i])
    return rest^


def _is_space(byte: UInt8) -> Bool:
    if byte == UInt8(ord(" ")) or (byte >= 0x09 and byte <= 0x0D):
        return True
    return False


def _walk[F: NfsFileSystem](mut fs: F, path: List[UInt8]) raises -> FileId:
    """The file `path` names below the root: each component between slashes
    looked up in turn, empty ones skipped."""
    var id = fs.root()
    var component = List[UInt8]()
    for i in range(len(path) + 1):
        if i == len(path) or path[i] == UInt8(ord("/")):
            if len(component) > 0:
                id = fs.lookup(id, component)
                component.resize(0, 0)
        else:
            component.append(path[i])
    return id


def _portmap(
    config: NfsConfig,
    call: _Call,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    """Answers a call of the portmapper into `out`."""
    if call.vers != PORTMAP_VERSION:
        _put_prog_mismatch(out, call.xid, PORTMAP_VERSION)
        return
    if call.proc == PMAPPROC_NULL:
        _put_success(out, call.xid)
    elif call.proc == PMAPPROC_GETPORT:
        var prog = at.u32(record, "the mapping's program")
        var vers = at.u32(record, "the mapping's version")
        var prot = at.u32(record, "the mapping's protocol")
        _ = at.u32(record, "the mapping's port")
        _put_success(out, call.xid)
        if _served(prog, vers, prot):
            _put_u32(out, UInt32(config.port))
        else:
            _put_u32(out, 0)
    else:
        _put_proc_unavail(out, call.xid)


def _served(prog: UInt32, vers: UInt32, prot: UInt32) -> Bool:
    """Whether the server serves the mapping: NFS 3 or MOUNT 3 over TCP."""
    if prot != IPPROTO_TCP:
        return False
    if prog == NFS_PROGRAM and vers == NFS_VERSION:
        return True
    if prog == MOUNT_PROGRAM and vers == MOUNT_VERSION:
        return True
    return False
