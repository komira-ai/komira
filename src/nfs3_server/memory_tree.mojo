# =============================================================================
# nfs3_server/memory_tree.mojo — `MemoryTree`: a read-only tree held in
# memory, the `NfsFileSystem` of examples and tests.
# =============================================================================
#
# The tree is built before it is served: `add_dir`, `add_file` and
# `add_symlink` add an entry under a directory, and each new file's number is
# one more than the last (the root is 1). A directory lists its entries in
# the order they were added. Every file has the tree's owner, group and
# time; a directory's size is 4096, a file's its bytes, a link's its
# target's.
#
# Its handles are the eight bytes of the file's number, most significant
# first: any other length is `NFS3ERR_BADHANDLE`, and a number the tree
# does not hold `NFS3ERR_STALE`. It serves every caller, and grants of
# ACCESS only reading and looking up, as `nfsserve` grants on a read-only
# file system. A READDIR cookie that is no entry of the directory is
# `NFS3ERR_BAD_COOKIE`.
# =============================================================================

from nfs3_server.attr import FileAttr, FileId, FileType, NfsTime
from nfs3_server.error import NfsError, NfsStatus
from nfs3_server.filesystem import (
    ACCESS3_LOOKUP,
    ACCESS3_READ,
    AuthSys,
    DirEntry,
    DirPage,
    NfsFileSystem,
)

comptime _DIR_SIZE: UInt64 = 4096


struct _Node(Copyable, Movable):
    var attr: FileAttr
    var parent: FileId
    var name: List[UInt8]
    var data: List[UInt8]
    """A file's bytes, or a link's target."""
    var children: List[FileId]

    def __init__(
        out self,
        attr: FileAttr,
        parent: FileId,
        var name: List[UInt8],
        var data: List[UInt8],
    ):
        self.attr = attr
        self.parent = parent
        self.name = name^
        self.data = data^
        self.children = List[FileId]()


struct MemoryTree(NfsFileSystem):
    """A read-only tree in memory, built with `add_dir`, `add_file` and
    `add_symlink`, whose root is file 1."""

    var _nodes: List[_Node]
    var _uid: UInt32
    var _gid: UInt32
    var _time: NfsTime

    def __init__(
        out self,
        uid: UInt32 = 0,
        gid: UInt32 = 0,
        time: NfsTime = NfsTime(seconds=0, nseconds=0),
        root_mode: UInt32 = 0o755,
    ):
        """An empty root directory with mode `root_mode`; every file of the
        tree has the owner `uid`, the group `gid`, and `time` as its access,
        change and modification time."""
        self._nodes = List[_Node]()
        self._uid = uid
        self._gid = gid
        self._time = time
        var root = self._attr(FileType.DIR, root_mode, _DIR_SIZE, FileId(1))
        self._nodes.append(_Node(root, FileId(1), List[UInt8](), List[UInt8]()))

    def _attr(self, kind: FileType, mode: UInt32, size: UInt64, id: FileId) -> FileAttr:
        var nlink = UInt32(1)
        if kind == FileType.DIR:
            nlink = 2
        return FileAttr(
            kind=kind,
            mode=mode,
            nlink=nlink,
            uid=self._uid,
            gid=self._gid,
            size=size,
            used=size,
            rdev_major=0,
            rdev_minor=0,
            fsid=1,
            fileid=id,
            atime=self._time,
            mtime=self._time,
            ctime=self._time,
        )

    def _index(self, id: FileId) raises NfsError -> Int:
        if id.value == 0 or id.value > UInt64(len(self._nodes)):
            raise NfsError(NfsStatus.STALE, "no file " + String(id))
        return Int(id.value) - 1

    def _dir_index(self, id: FileId) raises NfsError -> Int:
        var at = self._index(id)
        if self._nodes[at].attr.kind != FileType.DIR:
            raise NfsError(NfsStatus.NOTDIR, "file " + String(id) + " is not a directory")
        return at

    def _child(self, dir: Int, name: Span[UInt8, _]) -> Optional[FileId]:
        for child in self._nodes[dir].children:
            if _same(Span(self._nodes[Int(child.value) - 1].name), name):
                return child
        return None

    def _add(
        mut self,
        parent: FileId,
        name: String,
        kind: FileType,
        mode: UInt32,
        var data: List[UInt8],
    ) raises NfsError -> FileId:
        var dir = self._dir_index(parent)
        var bytes = name.as_bytes()
        if len(bytes) == 0 or _has_slash(bytes):
            raise NfsError(NfsStatus.INVAL, "the name '" + name + "' is empty or holds '/'")
        if self._child(dir, bytes):
            raise NfsError(NfsStatus.EXIST, "'" + name + "' is in file " + String(parent))
        var id = FileId(UInt64(len(self._nodes) + 1))
        var size = UInt64(len(data))
        if kind == FileType.DIR:
            size = _DIR_SIZE
        var copy = List[UInt8](capacity=len(bytes))
        for i in range(len(bytes)):
            copy.append(bytes[i])
        self._nodes.append(_Node(self._attr(kind, mode, size, id), parent, copy^, data^))
        self._nodes[dir].children.append(id)
        return id

    def add_dir(mut self, parent: FileId, name: String, mode: UInt32 = 0o755) raises NfsError -> FileId:
        """Adds the directory `name` under `parent`, and returns its number.
        Raises `NFS3ERR_NOTDIR` when `parent` is not a directory,
        `NFS3ERR_EXIST` when it holds `name`, `NFS3ERR_INVAL` for an empty
        name or one with a slash, `NFS3ERR_STALE` for a `parent` the tree
        does not hold."""
        return self._add(parent, name, FileType.DIR, mode, List[UInt8]())

    def add_file(
        mut self, parent: FileId, name: String, var data: List[UInt8], mode: UInt32 = 0o644
    ) raises NfsError -> FileId:
        """Adds the regular file `name` holding `data` under `parent`, and
        returns its number; refusals as `add_dir`."""
        return self._add(parent, name, FileType.REG, mode, data^)

    def add_symlink(mut self, parent: FileId, name: String, target: String) raises NfsError -> FileId:
        """Adds the symbolic link `name` to `target` under `parent`, and
        returns its number; refusals as `add_dir`."""
        var bytes = target.as_bytes()
        var data = List[UInt8](capacity=len(bytes))
        for i in range(len(bytes)):
            data.append(bytes[i])
        return self._add(parent, name, FileType.LNK, 0o777, data^)

    def root(self) -> FileId:
        return FileId(1)

    def handle_of(self, id: FileId) -> List[UInt8]:
        var handle = List[UInt8](capacity=8)
        for i in range(8):
            handle.append(UInt8((id.value >> UInt64(56 - 8 * i)) & 0xFF))
        return handle^

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        if len(handle) != 8:
            raise NfsError(
                NfsStatus.BADHANDLE, "a handle of " + String(len(handle)) + " bytes; the tree's are 8"
            )
        var value: UInt64 = 0
        for i in range(8):
            value = (value << 8) | UInt64(handle[i])
        var id = FileId(value)
        _ = self._index(id)
        return id

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        pass

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        return self._nodes[self._index(id)].attr

    def lookup(mut self, dir: FileId, name: List[UInt8]) raises NfsError -> FileId:
        var at = self._dir_index(dir)
        if _same(Span(name), ".".as_bytes()):
            return dir
        if _same(Span(name), "..".as_bytes()):
            return self._nodes[at].parent
        var found = self._child(at, Span(name))
        if not found:
            raise NfsError(NfsStatus.NOENT, "no such entry in file " + String(dir))
        return found.value()

    def access(mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32) raises NfsError -> UInt32:
        _ = self._index(id)
        return requested & (ACCESS3_READ | ACCESS3_LOOKUP)

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        var at = self._index(id)
        if self._nodes[at].attr.kind != FileType.LNK:
            raise NfsError(NfsStatus.INVAL, "file " + String(id) + " is not a symbolic link")
        for byte in self._nodes[at].data:
            target.append(byte)

    def read(mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]) raises NfsError:
        var at = self._index(id)
        if self._nodes[at].attr.kind != FileType.REG:
            raise NfsError(NfsStatus.INVAL, "file " + String(id) + " is not a regular file")
        var size = len(self._nodes[at].data)
        if offset >= UInt64(size):
            return
        var start = Int(offset)
        var end = min(size, start + max(count, 0))
        for i in range(start, end):
            into.append(self._nodes[at].data[i])

    def readdir(mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage) raises NfsError:
        var at = self._dir_index(dir)
        var children = self._nodes[at].children.copy()
        var start = 0
        if after.value != 0:
            var found = False
            for i in range(len(children)):
                if children[i] == after:
                    start = i + 1
                    found = True
                    break
            if not found:
                raise NfsError(NfsStatus.BAD_COOKIE, "no entry " + String(after) + " in file " + String(dir))
        var end = min(len(children), start + max(max_entries, 0))
        for i in range(start, end):
            ref node = self._nodes[Int(children[i].value) - 1]
            page.push(DirEntry(children[i], node.name.copy(), node.attr))
        page.end = end == len(children)


def _has_slash(bytes: Span[UInt8, _]) -> Bool:
    for i in range(len(bytes)):
        if bytes[i] == UInt8(ord("/")):
            return True
    return False


def _same(a: Span[UInt8, _], b: Span[UInt8, _]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True
