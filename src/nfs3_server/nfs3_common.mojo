# =============================================================================
# nfs3_server/nfs3_common.mojo — what the NFSv3 procedures share: reading a
# handle and a name from a call, and asking the file system for a handle's
# file and a file's attributes with the failure written as `nfsserve` writes
# it.
# =============================================================================

from nfs3_server.attr import FileAttr, FileId
from nfs3_server.filesystem import FHSIZE3, NfsFileSystem
from nfs3_server.xdr import _Cursor, _Garbage, _put_u32


def _read_handle(record: Span[UInt8, _], mut at: _Cursor) raises _Garbage -> List[UInt8]:
    """An `nfs_fh3`: opaque data of at most 64 bytes, copied."""
    var span = at.opaque(record, FHSIZE3, "the file handle")
    return _copy(record, span[0], span[1])


def _read_name(record: Span[UInt8, _], mut at: _Cursor) raises _Garbage -> List[UInt8]:
    """A `filename3`, copied."""
    var span = at.opaque(record, len(record), "the name")
    return _copy(record, span[0], span[1])


def _copy(record: Span[UInt8, _], start: Int, length: Int) -> List[UInt8]:
    var bytes = List[UInt8](capacity=length)
    for i in range(length):
        bytes.append(record[start + i])
    return bytes^


def _resolve[
    F: NfsFileSystem
](fs: F, handle: List[UInt8], mut out: List[UInt8], void_words: Int) -> Optional[FileId]:
    """The file `handle` names; or, when the file system refuses it, none
    and its status written with `void_words` zero words after it."""
    try:
        return fs.id_of(handle)
    except e:
        _put_u32(out, e.status.value)
        for _ in range(void_words):
            _put_u32(out, 0)
        return None


def _attr_of[F: NfsFileSystem](mut fs: F, id: FileId) -> Optional[FileAttr]:
    """The attributes of `id`, or none when the file system cannot give
    them: a reply's optional attributes."""
    try:
        return fs.getattr(id)
    except:
        return None


def _attr_or_fail[
    F: NfsFileSystem
](mut fs: F, id: FileId, mut out: List[UInt8]) -> Optional[FileAttr]:
    """The attributes of `id`; or, when the file system cannot give them,
    none and its status written with an empty `post_op_attr` after it."""
    try:
        return fs.getattr(id)
    except e:
        _put_u32(out, e.status.value)
        _put_u32(out, 0)
        return None
