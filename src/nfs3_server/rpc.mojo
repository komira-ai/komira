# =============================================================================
# nfs3_server/rpc.mojo — ONC RPC version 2 (RFC 5531): the header of a call,
# its `AUTH_SYS` credential, and the headers of the replies.
# =============================================================================
#
# A call is `xid`, `CALL`, the RPC version, the program, its version, the
# procedure, the credential and the verifier, then the procedure's
# arguments. `_read_call` reads all of it but the arguments and leaves the
# cursor at them. It refuses (`_Garbage`) a record that does not hold the
# whole header or is not a call; the connection then ends, since no reply
# can be addressed to it.
#
# An `AUTH_SYS` credential (flavour 1) is read into `AuthSys`; one that does
# not decode, or that holds more than 16 groups or a machine name over 255
# bytes, is answered `MSG_DENIED` with `AUTH_BADCRED`. Every other flavour
# is a call that names no user. The server's verifier is always `AUTH_NONE`.
#
# Every reply starts with `xid` and `REPLY`. An accepted reply is 24 bytes
# of header (xid, REPLY, MSG_ACCEPTED, the empty verifier, the accept
# status), then the results of SUCCESS or the version range of
# PROG_MISMATCH.
# =============================================================================

from nfs3_server.filesystem import AuthSys
from nfs3_server.xdr import _Cursor, _Garbage, _put_u32

comptime RPC_VERSION: UInt32 = 2
"""The one RPC version the server speaks."""

comptime AUTH_NONE: UInt32 = 0
"""The credential flavour that names no one (`AUTH_NONE`, `AUTH_NULL`)."""
comptime AUTH_SYS: UInt32 = 1
"""The credential flavour of a user and groups (`AUTH_SYS`, `AUTH_UNIX`)."""

comptime _CALL: UInt32 = 0
comptime _REPLY: UInt32 = 1
comptime _MSG_ACCEPTED: UInt32 = 0
comptime _MSG_DENIED: UInt32 = 1
comptime _RPC_MISMATCH: UInt32 = 0
comptime _AUTH_ERROR: UInt32 = 1

comptime _SUCCESS: UInt32 = 0
comptime _PROG_UNAVAIL: UInt32 = 1
comptime _PROG_MISMATCH: UInt32 = 2
comptime _PROC_UNAVAIL: UInt32 = 3
comptime _GARBAGE_ARGS: UInt32 = 4

comptime _AUTH_BADCRED: UInt32 = 1

comptime _MAX_AUTH_BYTES = 400
"""The most bytes of a credential's or a verifier's body (`opaque_auth`)."""
comptime _MAX_MACHINE_NAME = 255
comptime _MAX_GIDS = 16

comptime ACCEPTED_REPLY_HEADER = 24
"""The bytes of an accepted reply before its results."""


struct _Call(Copyable, Movable):
    """The header of a call, its arguments left unread."""

    var xid: UInt32
    var rpcvers: UInt32
    var prog: UInt32
    var vers: UInt32
    var proc: UInt32
    var auth: Optional[AuthSys]
    var bad_credential: Bool
    """An `AUTH_SYS` credential that does not decode: the call is denied."""

    def __init__(out self):
        self.xid = 0
        self.rpcvers = 0
        self.prog = 0
        self.vers = 0
        self.proc = 0
        self.auth = None
        self.bad_credential = False


def _read_call(record: Span[UInt8, _], mut at: _Cursor) raises _Garbage -> _Call:
    """The header of the call `record` holds; `at` is left at its
    arguments."""
    var call = _Call()
    call.xid = at.u32(record, "the xid")
    var kind = at.u32(record, "the message type")
    if kind != _CALL:
        raise _Garbage(
            "message type " + String(kind) + " is not a call"
        )
    call.rpcvers = at.u32(record, "the RPC version")
    call.prog = at.u32(record, "the program")
    call.vers = at.u32(record, "the program version")
    call.proc = at.u32(record, "the procedure")
    var flavor = at.u32(record, "the credential flavour")
    var cred = at.opaque(record, _MAX_AUTH_BYTES, "the credential")
    _ = at.u32(record, "the verifier flavour")
    _ = at.opaque(record, _MAX_AUTH_BYTES, "the verifier")
    if flavor == AUTH_SYS:
        var body = record[cred[0] : cred[0] + cred[1]]
        try:
            call.auth = _read_auth_sys(body)
        except:
            call.bad_credential = True
    return call^


def _try_read_call(record: Span[UInt8, _], mut at: _Cursor) -> Optional[_Call]:
    """The header of the call `record` holds, or none when it holds no whole
    call header."""
    try:
        return _read_call(record, at)
    except:
        return None


def _read_auth_sys(body: Span[UInt8, _]) raises _Garbage -> AuthSys:
    """`authsys_parms`: stamp, machine name, uid, gid and the groups, all of
    the credential's body."""
    var at = _Cursor()
    var stamp = at.u32(body, "the AUTH_SYS stamp")
    var name = at.opaque(body, _MAX_MACHINE_NAME, "the AUTH_SYS machine name")
    var machine = List[UInt8](capacity=name[1])
    for i in range(name[1]):
        machine.append(body[name[0] + i])
    var uid = at.u32(body, "the AUTH_SYS uid")
    var gid = at.u32(body, "the AUTH_SYS gid")
    var count = Int(at.u32(body, "the AUTH_SYS group count"))
    if count > _MAX_GIDS:
        raise _Garbage(
            "AUTH_SYS has " + String(count) + " groups; at most 16 are allowed"
        )
    var gids = List[UInt32](capacity=count)
    for _ in range(count):
        gids.append(at.u32(body, "an AUTH_SYS group"))
    if at.at != len(body):
        raise _Garbage("the AUTH_SYS credential has bytes after its groups")
    return AuthSys(stamp, machine^, uid, gid, gids^)


def _put_accepted(mut out: List[UInt8], xid: UInt32, status: UInt32):
    """The header of an accepted reply with accept status `status`."""
    _put_u32(out, xid)
    _put_u32(out, _REPLY)
    _put_u32(out, _MSG_ACCEPTED)
    _put_u32(out, 0)  # the verifier's flavour: AUTH_NONE
    _put_u32(out, 0)  # and its empty body
    _put_u32(out, status)


def _put_success(mut out: List[UInt8], xid: UInt32):
    """The header of a reply whose results follow."""
    _put_accepted(out, xid, _SUCCESS)


def _put_prog_unavail(mut out: List[UInt8], xid: UInt32):
    """A call of a program the server does not serve."""
    _put_accepted(out, xid, _PROG_UNAVAIL)


def _put_prog_mismatch(mut out: List[UInt8], xid: UInt32, version: UInt32):
    """A call of a version of a program other than the one it serves,
    `version`, which is the range answered."""
    _put_accepted(out, xid, _PROG_MISMATCH)
    _put_u32(out, version)
    _put_u32(out, version)


def _put_proc_unavail(mut out: List[UInt8], xid: UInt32):
    """A call of a procedure the program does not have."""
    _put_accepted(out, xid, _PROC_UNAVAIL)


def _put_garbage_args(mut out: List[UInt8], xid: UInt32):
    """A call whose arguments do not decode."""
    _put_accepted(out, xid, _GARBAGE_ARGS)


def _put_rpc_mismatch(mut out: List[UInt8], xid: UInt32):
    """A call of an RPC version other than 2: denied, with 2 as the range."""
    _put_u32(out, xid)
    _put_u32(out, _REPLY)
    _put_u32(out, _MSG_DENIED)
    _put_u32(out, _RPC_MISMATCH)
    _put_u32(out, RPC_VERSION)
    _put_u32(out, RPC_VERSION)


def _put_bad_credential(mut out: List[UInt8], xid: UInt32):
    """A call whose `AUTH_SYS` credential does not decode."""
    _put_u32(out, xid)
    _put_u32(out, _REPLY)
    _put_u32(out, _MSG_DENIED)
    _put_u32(out, _AUTH_ERROR)
    _put_u32(out, _AUTH_BADCRED)
