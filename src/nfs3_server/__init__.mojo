# =============================================================================
# nfs3_server — a read-only NFSv3 server: ONC RPC over TCP with record
#   marking and AUTH_SYS, the NFS and MOUNT programs of version 3, and the
#   portmapper's GETPORT, behind a file-system trait.
# =============================================================================
#
#   * `NfsFileSystem`: what a file system answers: its root, its handles,
#     who may call, attributes, LOOKUP, ACCESS, READLINK, READ and a page of
#     a directory (filesystem.mojo). `MemoryTree` is one held in memory
#     (memory_tree.mojo).
#   * `NfsServer`: `answer(record, out)` appends the reply to one call
#     record; a record that is no call is answered with nothing
#     (server.mojo). The procedures are those `nfsserve` dispatches, each
#     answered as RFC 1813 has it (nfs3.mojo, readdir.mojo, mount.mojo).
#   * `serve_connection`: the calls of one TCP connection, joined from its
#     record fragments by a `RecordReader`, answered in order over async_rt's
#     `TcpStream` (connection.mojo, record.mojo).
#   * `NfsConfig`: the port, the export, FSINFO's limits and the bounds of a
#     connection, fixed when the server is made (config.mojo).
#   * `NfsStatus`, `NfsError`: the status a procedure answers with, and the
#     error a file system raises for it; `RecordError`: a record too long
#     (error.mojo). `FileId`, `FileType`, `NfsTime`, `FileAttr`: what a file
#     is (attr.mojo).
#
# The server changes nothing: each procedure that would change a file is
# answered `NFS3ERR_ROFS`. XDR is the package's own (xdr.mojo) and is not
# exported.
#
# Deps: async_rt (the connection's socket and reactor).
# =============================================================================

from nfs3_server.attr import FATTR3_LEN, FileAttr, FileId, FileType, NfsTime
from nfs3_server.config import (
    FSF3_CANSETTIME,
    FSF3_HOMOGENEOUS,
    FSF3_LINK,
    FSF3_SYMLINK,
    NfsConfig,
)
from nfs3_server.connection import ConnectionEnd, serve_connection
from nfs3_server.error import NfsError, NfsStatus, RecordError
from nfs3_server.filesystem import (
    ACCESS3_DELETE,
    ACCESS3_EXECUTE,
    ACCESS3_EXTEND,
    ACCESS3_LOOKUP,
    ACCESS3_MODIFY,
    ACCESS3_READ,
    FHSIZE3,
    AuthSys,
    DirEntry,
    DirPage,
    NfsFileSystem,
)
from nfs3_server.memory_tree import MemoryTree
from nfs3_server.mount import (
    IPPROTO_TCP,
    MOUNT_PROGRAM,
    MOUNT_VERSION,
    PORTMAP_PROGRAM,
    PORTMAP_VERSION,
)
from nfs3_server.nfs3 import NFS_PROGRAM, NFS_VERSION
from nfs3_server.record import RecordReader
from nfs3_server.rpc import ACCEPTED_REPLY_HEADER, AUTH_NONE, AUTH_SYS, RPC_VERSION
from nfs3_server.server import NfsServer
