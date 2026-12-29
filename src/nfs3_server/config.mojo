# =============================================================================
# nfs3_server/config.mojo — what a server answers that is not a file's: its
# port, its export, the limits of FSINFO, and the bounds of one connection.
# =============================================================================
#
# Every value is fixed when the server is made. The defaults are those of
# tierstore's NFS front (`crates/tierstore/src/server/treefs/nfs/fs.rs` of
# komira-ai/tierstore): READs of at most 1 MiB, no writes, symbolic links,
# the same `pathconf` for every file, and a page of at most 4096 directory
# entries. `max_call_bytes` bounds the one record a connection holds; a
# call longer than that ends the connection (connection.mojo).
# =============================================================================

from nfs3_server.attr import NfsTime

comptime FSF3_LINK: UInt32 = 0x0001
"""FSINFO properties: the file system supports hard links."""
comptime FSF3_SYMLINK: UInt32 = 0x0002
"""FSINFO properties: the file system supports symbolic links."""
comptime FSF3_HOMOGENEOUS: UInt32 = 0x0008
"""FSINFO properties: PATHCONF is the same for every file."""
comptime FSF3_CANSETTIME: UInt32 = 0x0010
"""FSINFO properties: SETATTR can set a file's times."""


struct NfsConfig(Copyable, Movable):
    """The fixed answers and bounds of a server.

    * `port`: the port GETPORT of the portmapper answers for the NFS and
      MOUNT programs (the server's own listening port).
    * `export`: the path MOUNT serves, `/` by default; a MNT of a path
      below it mounts the directory there.
    * `rtmax`, `rtpref`, `rtmult`, `wtmax`, `wtpref`, `wtmult`, `dtpref`,
      `maxfilesize`, `time_delta`, `properties`: FSINFO's fields. A READ is
      answered with at most `rtmax` bytes, however many it asks for.
    * `max_dir_page`: the most entries one READDIR or READDIRPLUS asks the
      file system for.
    * `max_call_bytes`: the longest call record a connection takes, 1 MiB
      and a page by default, so that a WRITE of a client's usual 1 MiB is
      read and answered `NFS3ERR_ROFS` rather than ending the connection.
    """

    var port: UInt16
    var export: String
    var rtmax: UInt32
    var rtpref: UInt32
    var rtmult: UInt32
    var wtmax: UInt32
    var wtpref: UInt32
    var wtmult: UInt32
    var dtpref: UInt32
    var maxfilesize: UInt64
    var time_delta: NfsTime
    var properties: UInt32
    var max_dir_page: Int
    var max_call_bytes: Int

    def __init__(
        out self,
        port: UInt16 = 0,
        var export: String = "/",
        rtmax: UInt32 = 1024 * 1024,
        rtpref: UInt32 = 1024 * 1024,
        rtmult: UInt32 = 4096,
        wtmax: UInt32 = 0,
        wtpref: UInt32 = 0,
        wtmult: UInt32 = 0,
        dtpref: UInt32 = 1024 * 1024,
        maxfilesize: UInt64 = UInt64.MAX >> 1,
        time_delta: NfsTime = NfsTime(seconds=1, nseconds=0),
        properties: UInt32 = FSF3_SYMLINK | FSF3_HOMOGENEOUS,
        max_dir_page: Int = 4096,
        max_call_bytes: Int = 1024 * 1024 + 4096,
    ):
        self.port = port
        self.export = export^
        self.rtmax = rtmax
        self.rtpref = rtpref
        self.rtmult = rtmult
        self.wtmax = wtmax
        self.wtpref = wtpref
        self.wtmult = wtmult
        self.dtpref = dtpref
        self.maxfilesize = maxfilesize
        self.time_delta = time_delta
        self.properties = properties
        self.max_dir_page = max_dir_page
        self.max_call_bytes = max_call_bytes
