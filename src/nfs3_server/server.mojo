# =============================================================================
# nfs3_server/server.mojo — `NfsServer`: one call record in, its reply out.
# =============================================================================
#
# `answer(record, out)` reads the RPC header of a call, sends it to its
# program, and appends the reply (without its record mark) to `out`:
#
#   * an RPC version other than 2: `MSG_DENIED`, `RPC_MISMATCH` 2 to 2;
#   * an `AUTH_SYS` credential that does not decode: `MSG_DENIED`,
#     `AUTH_BADCRED`;
#   * NFS version 3 (nfs3.mojo), MOUNT version 3 and the portmapper's
#     GETPORT (mount.mojo); another version of one of them: PROG_MISMATCH;
#   * any other program, among them NFS_ACL, the id mapper and the
#     metadata program a macOS client asks for: PROG_UNAVAIL;
#   * arguments that do not decode: GARBAGE_ARGS, and nothing of the
#     procedure's reply.
#
# A record that does not hold a whole call header, or holds a reply, is
# answered with nothing: `answer` returns False, and the connection ends.
#
# The server holds no state between calls but its file system, so each
# reply depends on its call alone and calls are answered in the order they
# come. It does not keep the replies of calls answered before:
# `nfsserve`'s retransmission table drops a call whose xid it has seen from
# the same address, but a connection here answers each call once, in
# order, and a client that sends one again on a new connection is
# answered again (the procedures are all read-only).
# =============================================================================

from nfs3_server.config import NfsConfig
from nfs3_server.filesystem import NfsFileSystem
from nfs3_server.mount import MOUNT_PROGRAM, PORTMAP_PROGRAM, _mount, _portmap
from nfs3_server.nfs3 import NFS_PROGRAM, NFS_VERSION, _nfs3
from nfs3_server.rpc import (
    RPC_VERSION,
    _Call,
    _put_bad_credential,
    _put_garbage_args,
    _put_prog_mismatch,
    _put_prog_unavail,
    _put_rpc_mismatch,
    _try_read_call,
)
from nfs3_server.xdr import _Cursor


struct NfsServer[F: NfsFileSystem](Movable):
    """The NFSv3, MOUNT and portmapper programs over the file system `fs`,
    with the fixed answers of `config`."""

    var fs: Self.F
    var config: NfsConfig

    def __init__(out self, var fs: Self.F, var config: NfsConfig):
        """A server of `fs`. The export of `config` is taken as `nfsserve`
        takes it: one slash, then the name without its slashes at either
        end (`export/` and `/export` are both `/export`)."""
        self.fs = fs^
        config.export = _normal_export(config.export)
        self.config = config^

    def answer(mut self, record: Span[UInt8, _], mut out: List[UInt8]) -> Bool:
        """Appends to `out` the reply to the call `record` holds. False, and
        `out` as it was, when the record is not a call: it has no reply,
        and the connection that sent it ends."""
        var base = len(out)
        var at = _Cursor()
        var parsed = _try_read_call(record, at)
        if not parsed:
            return False
        var call = parsed.take()
        if call.rpcvers != RPC_VERSION:
            _put_rpc_mismatch(out, call.xid)
            return True
        if call.bad_credential:
            _put_bad_credential(out, call.xid)
            return True
        try:
            if call.prog == NFS_PROGRAM:
                if call.vers != NFS_VERSION:
                    _put_prog_mismatch(out, call.xid, NFS_VERSION)
                else:
                    _nfs3(self.fs, self.config, call, record, at, out)
            elif call.prog == MOUNT_PROGRAM:
                _mount(self.fs, self.config, call, record, at, out)
            elif call.prog == PORTMAP_PROGRAM:
                _portmap(self.config, call, record, at, out)
            else:
                _put_prog_unavail(out, call.xid)
        except:
            out.resize(base, 0)
            _put_garbage_args(out, call.xid)
        return True


def _normal_export(export: String) -> String:
    var bytes = export.as_bytes()
    var start = 0
    var end = len(bytes)
    while start < end and bytes[start] == UInt8(ord("/")):
        start += 1
    while end > start and bytes[end - 1] == UInt8(ord("/")):
        end -= 1
    return "/" + String(unsafe_from_utf8=bytes[start:end])
