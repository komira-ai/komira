# =============================================================================
# nfs3_server/filesystem.mojo — the file system the server serves: the trait
# it implements, the credential of a call, and a page of a directory.
# =============================================================================
#
# The server is read-only: every procedure that would change a file is
# answered `NFS3ERR_ROFS` without asking the file system, so the trait has
# no write methods. Each method answers one question of one procedure, or
# raises `NfsError` with the status the call is answered with.
#
# Handles are the file system's: `handle_of` makes the opaque bytes of a
# file's handle (at most `FHSIZE3`, 64), and `id_of` reads them back, or
# refuses them (`NFS3ERR_BADHANDLE` for bytes that are not a handle,
# `NFS3ERR_STALE` for one that names a file no longer there). So a file
# system decides whether a handle outlives the process.
#
# The server never asks a file system for more than a request may hold:
# `read` is asked for bytes within the file and within `rtmax`, and
# `readdir` for at most the page size the server was configured with
# (config.mojo).
# =============================================================================

from nfs3_server.attr import FileAttr, FileId
from nfs3_server.error import NfsError

comptime FHSIZE3 = 64
"""The most bytes of a file handle (`NFS3_FHSIZE`)."""

comptime ACCESS3_READ: UInt32 = 0x0001
"""ACCESS: read data from a file or read a directory."""
comptime ACCESS3_LOOKUP: UInt32 = 0x0002
"""ACCESS: look up a name in a directory."""
comptime ACCESS3_MODIFY: UInt32 = 0x0004
"""ACCESS: rewrite existing data or modify a directory."""
comptime ACCESS3_EXTEND: UInt32 = 0x0008
"""ACCESS: write new data or add a directory entry."""
comptime ACCESS3_DELETE: UInt32 = 0x0010
"""ACCESS: delete a directory entry."""
comptime ACCESS3_EXECUTE: UInt32 = 0x0020
"""ACCESS: execute a file."""


struct AuthSys(Copyable, Equatable, Movable):
    """The `AUTH_SYS` credential of a call (`authsys_parms`, RFC 5531
    appendix A): the client's stamp and machine name, the user, the group,
    and at most 16 more groups."""

    var stamp: UInt32
    var machine: List[UInt8]
    var uid: UInt32
    var gid: UInt32
    var gids: List[UInt32]

    def __init__(
        out self,
        stamp: UInt32,
        var machine: List[UInt8],
        uid: UInt32,
        gid: UInt32,
        var gids: List[UInt32],
    ):
        self.stamp = stamp
        self.machine = machine^
        self.uid = uid
        self.gid = gid
        self.gids = gids^

    def __eq__(self, other: Self) -> Bool:
        if self.stamp != other.stamp or self.uid != other.uid:
            return False
        if self.gid != other.gid or self.machine != other.machine:
            return False
        return self.gids == other.gids


struct DirEntry(Copyable, Movable):
    """One entry of a directory: its file's number, its name and its
    attributes. Its `fileid` is the cookie a READDIR resumes after it."""

    var fileid: FileId
    var name: List[UInt8]
    var attr: FileAttr

    def __init__(out self, fileid: FileId, var name: List[UInt8], attr: FileAttr):
        self.fileid = fileid
        self.name = name^
        self.attr = attr


struct DirPage(Movable):
    """The entries a file system answers one READDIR with, in the
    directory's order, and whether they reach its end. The server writes the
    entries that fit the reply; if one does not, the page is not the end."""

    var entries: List[DirEntry]
    var end: Bool

    def __init__(out self):
        self.entries = List[DirEntry]()
        self.end = False

    def push(mut self, var entry: DirEntry):
        """Adds `entry` after the ones pushed before."""
        self.entries.append(entry^)


trait NfsFileSystem(Deinitable, Movable):
    """A read-only file system, as the NFSv3 and MOUNT procedures ask it.
    Each method raises `NfsError`, whose status the call is answered with."""

    def root(self) -> FileId:
        """The number of the export's root directory."""
        ...

    def handle_of(self, id: FileId) -> List[UInt8]:
        """The handle of file `id`: at most `FHSIZE3` bytes, the same for
        the same file every time it is asked."""
        ...

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        """The file a handle names. Raises `NFS3ERR_BADHANDLE` for bytes that
        are not a handle of this file system, `NFS3ERR_STALE` for one whose
        file is gone."""
        ...

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        """Whether a call of the NFS program is served at all: `auth` is its
        `AUTH_SYS` credential, none for a call of another flavour. A raise
        answers the call with its status and runs no procedure."""
        ...

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        """The attributes of file `id`."""
        ...

    def lookup(
        mut self, dir: FileId, name: List[UInt8]
    ) raises NfsError -> FileId:
        """The file named `name` in directory `dir`."""
        ...

    def access(
        mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32
    ) raises NfsError -> UInt32:
        """Which of the `ACCESS3_*` bits of `requested` the caller `auth` has
        on file `id`."""
        ...

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        """Appends the target of the symbolic link `id` to `target`."""
        ...

    def read(
        mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]
    ) raises NfsError:
        """Appends the `count` bytes of the regular file `id` at `offset` to
        `into`. The server asks only for bytes before the end the file's
        attributes give; fewer bytes appended than asked for answer a short
        read, and any appended past `count` are not sent."""
        ...

    def readdir(
        mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage
    ) raises NfsError:
        """Pushes to `page` at most `max_entries` entries of directory `dir`,
        starting after the entry numbered `after` (from the first when
        `after` is 0), and sets `page.end` when they reach the last one."""
        ...
