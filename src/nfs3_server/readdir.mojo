# =============================================================================
# nfs3_server/readdir.mojo — READDIR and READDIRPLUS: a page of a directory,
# within the sizes the call gives.
# =============================================================================
#
# Both are paged as `nfsserve` pages them, so a client sees the same pages
# from either server:
#
#   * The file system is asked for `dircount / 16` entries (`count / 16` for
#     READDIR), at least 1 and at most `max_dir_page`, after the entry whose
#     number is the call's cookie. An entry's cookie is its file's number.
#   * An entry is written only if the reply, counted from the RPC header,
#     stays below `maxcount - 128` bytes (READDIR: `count - 128`), and, for
#     READDIRPLUS, the entries' `fileid`, name and cookie stay below
#     `dircount` bytes (the name counted without its padding). The first one
#     that does not fit ends the page, which then is not the directory's end.
#   * The cookie verifier is the directory's mtime, its seconds then its
#     nanoseconds; the verifier a call sends is not checked, so a listing is
#     never refused as `NFS3ERR_BAD_COOKIE`.
#
# Unlike `nfsserve`, READDIR resumes after its cookie (`nfsserve` starts
# every READDIR at the first entry), and a page into which not even its
# first entry fits is `NFS3ERR_TOOSMALL` (RFC 1813), not an empty page that
# is not the end, on which a client would ask again forever.
# =============================================================================

from nfs3_server.attr import FileAttr, FileId, _put_post_op_attr
from nfs3_server.config import NfsConfig
from nfs3_server.error import NfsStatus
from nfs3_server.filesystem import DirPage, NfsFileSystem
from nfs3_server.nfs3_common import _attr_of, _read_handle, _resolve
from nfs3_server.rpc import _put_success
from nfs3_server.xdr import (
    _Cursor,
    _Garbage,
    _put_bool,
    _put_opaque,
    _put_u32,
    _put_u64,
)

comptime _HEADROOM = 128
"""What `nfsserve` keeps back from a READDIR's size for the end of the
list and the `eof` flag."""


def _page_size(count: UInt32, config: NfsConfig) -> Int:
    """The entries asked of the file system for a size of `count`."""
    return max(1, min(Int(count // 16), config.max_dir_page))


def _put_verifier(mut out: List[UInt8], dir_attr: Optional[FileAttr]):
    """The cookie verifier: the directory's mtime, or zeros without it."""
    if dir_attr:
        var mtime = dir_attr.value().mtime
        _put_u32(out, mtime.seconds)
        _put_u32(out, mtime.nseconds)
    else:
        _put_u64(out, 0)


def _append(mut out: List[UInt8], bytes: List[UInt8]):
    for i in range(len(bytes)):
        out.append(bytes[i])


def _listing[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    xid: UInt32,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
    plus: Bool,
) raises _Garbage:
    """READDIRPLUS when `plus`, READDIR otherwise: their arguments differ
    only in READDIRPLUS's `dircount`."""
    var handle = _read_handle(record, at)
    var cookie = at.u64(record, "the cookie")
    _ = at.fixed(record, 8, "the cookie verifier")
    var dircount = UInt32(0)
    if plus:
        dircount = at.u32(record, "the dircount")
    var maxcount = at.u32(record, "the count")
    var sized = maxcount
    if plus:
        sized = dircount
    var base = len(out)
    _put_success(out, xid)
    var dir = _resolve(fs, handle, out, 1)
    if not dir:
        return
    var dir_attr = _attr_of(fs, dir.value())
    var page = DirPage()
    var asked = _page_size(sized, config)
    try:
        fs.readdir(dir.value(), FileId(cookie), asked, page)
    except e:
        _put_u32(out, e.status.value)
        _put_post_op_attr(out, dir_attr)
        return
    var status_at = len(out)
    _put_u32(out, NfsStatus.OK.value)
    _put_post_op_attr(out, dir_attr)
    _put_verifier(out, dir_attr)
    var byte_limit = Int(maxcount) - _HEADROOM
    var dir_bytes = 0
    var written = 0
    var whole = True
    var entry = List[UInt8]()
    for item in page.entries:
        entry.resize(0, 0)
        _put_bool(entry, True)
        _put_u64(entry, item.fileid.value)
        _put_opaque(entry, Span(item.name))
        _put_u64(entry, item.fileid.value)
        var counted = 8 + 4 + len(item.name) + 8
        if plus:
            _put_post_op_attr(entry, item.attr)
            var handle_bytes = fs.handle_of(item.fileid)
            _put_bool(entry, True)
            _put_opaque(entry, Span(handle_bytes))
        if len(out) - base + len(entry) >= byte_limit:
            whole = False
            break
        if plus and dir_bytes + counted >= Int(dircount):
            whole = False
            break
        _append(out, entry)
        dir_bytes += counted
        written += 1
    if written == 0 and len(page.entries) > 0:
        out.resize(status_at, 0)
        _put_u32(out, NfsStatus.TOOSMALL.value)
        _put_post_op_attr(out, dir_attr)
        return
    _put_bool(out, False)  # no more entries in this reply
    if page.end and whole:
        _put_bool(out, True)
    else:
        _put_bool(out, False)


def _readdir[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    xid: UInt32,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    """READDIR: the names and numbers of a page of a directory."""
    _listing(fs, config, xid, record, at, out, plus=False)


def _readdirplus[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    xid: UInt32,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    """READDIRPLUS: READDIR's page with each entry's attributes and
    handle."""
    _listing(fs, config, xid, record, at, out, plus=True)
