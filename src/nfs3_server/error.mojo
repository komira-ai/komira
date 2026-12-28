# =============================================================================
# nfs3_server/error.mojo — the status an NFSv3 procedure answers with, and the
# error a file system raises to answer with it.
# =============================================================================
#
# `NfsStatus` is `nfsstat3` of RFC 1813, section 2.6: its values are the
# protocol's, and it writes the name the RFC gives it (`NFS3ERR_NOENT`). A
# file system that cannot answer raises `NfsError`, a status and a message;
# the server answers the call with the status and keeps the message for the
# caller's log, never for the client (the protocol has no place for it).
#
# `RecordError` is the one failure of a connection's bytes that the server
# cannot answer: a record longer than the connection takes (record.mojo).
# =============================================================================


@fieldwise_init
struct NfsStatus(Equatable, ImplicitlyCopyable, Writable):
    """An `nfsstat3`: 0 for success, or the error a procedure failed with. It
    writes its RFC 1813 name."""

    var value: UInt32

    comptime OK = NfsStatus(0)
    """`NFS3_OK`: the call succeeded."""
    comptime PERM = NfsStatus(1)
    """`NFS3ERR_PERM`: not the owner."""
    comptime NOENT = NfsStatus(2)
    """`NFS3ERR_NOENT`: no such file or directory."""
    comptime IO = NfsStatus(5)
    """`NFS3ERR_IO`: a hard error while the operation ran."""
    comptime NXIO = NfsStatus(6)
    """`NFS3ERR_NXIO`: no such device or address."""
    comptime ACCES = NfsStatus(13)
    """`NFS3ERR_ACCES`: permission denied."""
    comptime EXIST = NfsStatus(17)
    """`NFS3ERR_EXIST`: the file exists."""
    comptime XDEV = NfsStatus(18)
    """`NFS3ERR_XDEV`: a link across file systems."""
    comptime NODEV = NfsStatus(19)
    """`NFS3ERR_NODEV`: no such device."""
    comptime NOTDIR = NfsStatus(20)
    """`NFS3ERR_NOTDIR`: not a directory."""
    comptime ISDIR = NfsStatus(21)
    """`NFS3ERR_ISDIR`: a directory, where a file was needed."""
    comptime INVAL = NfsStatus(22)
    """`NFS3ERR_INVAL`: an argument the operation does not take."""
    comptime FBIG = NfsStatus(27)
    """`NFS3ERR_FBIG`: the file would be too large."""
    comptime NOSPC = NfsStatus(28)
    """`NFS3ERR_NOSPC`: no space left."""
    comptime ROFS = NfsStatus(30)
    """`NFS3ERR_ROFS`: a change on a read-only file system."""
    comptime MLINK = NfsStatus(31)
    """`NFS3ERR_MLINK`: too many hard links."""
    comptime NAMETOOLONG = NfsStatus(63)
    """`NFS3ERR_NAMETOOLONG`: a name too long."""
    comptime NOTEMPTY = NfsStatus(66)
    """`NFS3ERR_NOTEMPTY`: the directory is not empty."""
    comptime DQUOT = NfsStatus(69)
    """`NFS3ERR_DQUOT`: over the quota."""
    comptime STALE = NfsStatus(70)
    """`NFS3ERR_STALE`: the handle names nothing the server has now."""
    comptime REMOTE = NfsStatus(71)
    """`NFS3ERR_REMOTE`: too many levels of remote in the path."""
    comptime BADHANDLE = NfsStatus(10001)
    """`NFS3ERR_BADHANDLE`: the bytes are not a handle of this server."""
    comptime NOT_SYNC = NfsStatus(10002)
    """`NFS3ERR_NOT_SYNC`: a SETATTR guard that did not match."""
    comptime BAD_COOKIE = NfsStatus(10003)
    """`NFS3ERR_BAD_COOKIE`: a READDIR cookie that is no longer good."""
    comptime NOTSUPP = NfsStatus(10004)
    """`NFS3ERR_NOTSUPP`: an operation the server does not support."""
    comptime TOOSMALL = NfsStatus(10005)
    """`NFS3ERR_TOOSMALL`: the reply would not fit the size asked for."""
    comptime SERVERFAULT = NfsStatus(10006)
    """`NFS3ERR_SERVERFAULT`: a failure of the server's own."""
    comptime BADTYPE = NfsStatus(10007)
    """`NFS3ERR_BADTYPE`: an object type the server does not create."""
    comptime JUKEBOX = NfsStatus(10008)
    """`NFS3ERR_JUKEBOX`: the data is not there yet; the client asks again
    later."""

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(_status_name(self.value))


def _status_name(value: UInt32) -> StaticString:
    if value == 0:
        return "NFS3_OK"
    if value == 1:
        return "NFS3ERR_PERM"
    if value == 2:
        return "NFS3ERR_NOENT"
    if value == 5:
        return "NFS3ERR_IO"
    if value == 6:
        return "NFS3ERR_NXIO"
    if value == 13:
        return "NFS3ERR_ACCES"
    if value == 17:
        return "NFS3ERR_EXIST"
    if value == 18:
        return "NFS3ERR_XDEV"
    if value == 19:
        return "NFS3ERR_NODEV"
    if value == 20:
        return "NFS3ERR_NOTDIR"
    if value == 21:
        return "NFS3ERR_ISDIR"
    if value == 22:
        return "NFS3ERR_INVAL"
    if value == 27:
        return "NFS3ERR_FBIG"
    if value == 28:
        return "NFS3ERR_NOSPC"
    if value == 30:
        return "NFS3ERR_ROFS"
    if value == 31:
        return "NFS3ERR_MLINK"
    if value == 63:
        return "NFS3ERR_NAMETOOLONG"
    if value == 66:
        return "NFS3ERR_NOTEMPTY"
    if value == 69:
        return "NFS3ERR_DQUOT"
    if value == 70:
        return "NFS3ERR_STALE"
    if value == 71:
        return "NFS3ERR_REMOTE"
    if value == 10001:
        return "NFS3ERR_BADHANDLE"
    if value == 10002:
        return "NFS3ERR_NOT_SYNC"
    if value == 10003:
        return "NFS3ERR_BAD_COOKIE"
    if value == 10004:
        return "NFS3ERR_NOTSUPP"
    if value == 10005:
        return "NFS3ERR_TOOSMALL"
    if value == 10006:
        return "NFS3ERR_SERVERFAULT"
    if value == 10007:
        return "NFS3ERR_BADTYPE"
    if value == 10008:
        return "NFS3ERR_JUKEBOX"
    return "NFS3ERR_UNKNOWN"


struct NfsError(Copyable, Movable, Writable):
    """Why a file system could not answer: `status` is what the call is
    answered with, and it writes `message`."""

    var status: NfsStatus
    var message: String

    def __init__(out self, status: NfsStatus, var message: String = ""):
        self.status = status
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


struct RecordError(Copyable, Movable, Writable):
    """Bytes of a connection that are not a record the server can read. It
    writes why."""

    var message: String

    def __init__(out self, var message: String):
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
